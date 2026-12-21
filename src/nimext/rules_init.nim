# Included by rules.nim: a field of a class type that is not `OrNone[T]`
# is never None (rules_expr.nim keeps nil out of it), so it must be
# assigned before anything can read it: where an object is made, by
# `new(C)` (which runs `=cinit`) or by Python (`=cinit`, then `=init`).
# A flow over each such proc's statements keeps, for each object being
# made, the fields it has yet to assign; any other use of the object
# before they are, or its leaving the proc, is an error.
#
# So with a variable of such a class, and a proc's result: Nim starts it
# nil, which it may not stay; it is read only once assigned on every
# path, never assigned nil, and a proc gives its result on every path.

type
  InitFlow = object
    pending: Table[int, seq[PSym]]   ## an object's fields yet to assign, by its symbol
    made: Table[int, PNode]          ## where each was made
    quiet: bool                      ## (only what is left, nothing reported)
    used: bool                       ## (quiet: whether one was used too early)
    usedAt: PNode                    ## (and where, first)
    unset: Table[int, PSym]          ## a variable not yet assigned, still nil
    nonNil: HashSet[int]             ## the variables that are never nil

proc inRequired(e: var Emitter; c: ClassInfo): seq[PSym] =
  ## `c`'s own fields of a class type that are not `OrNone[T]`.
  for f in c.fields:
    if e.ownClassOf(f.typ) != nil and not e.orNoneField(f): result.add f

proc inUnion(a, b: InitFlow): InitFlow =
  ## Where two paths meet: each object's fields that either has yet to
  ## assign.
  result = a
  for id, fs in b.pending:
    var all = result.pending.getOrDefault(id)
    for f in fs:
      if not all.anyIt(it.id == f.id): all.add f
    result.pending[id] = all
    if id notin result.made and id in b.made: result.made[id] = b.made[id]
  for id, v in b.unset: result.unset[id] = v

proc inMade(e: var Emitter; n: PNode): ClassInfo =
  ## The class that `n` makes, `new(C)` (the checker's `new(CPyClass)`),
  ## `C(f: v)` or ``C.`=new`(C)``, or nil.
  let b = xrBare(n)
  if b.kind == nkObjConstr and b.len > 1: return e.ownClassOf(b.typ)
  if b.kind notin nkCallKinds or b.len < 1 or b[0].kind != nkSym: return nil
  let s = b[0].sym
  if s.magic == mNew or s.name.s in ["new", "=new"]: e.ownClassOf(b.typ) else: nil

proc inObj(n: PNode): PNode =
  ## The variable `n` is, past a hidden `[]` of its `ref` and conversions.
  result = xrBare(n)
  while result != nil and result.kind in {nkHiddenDeref, nkDerefExpr, nkHiddenAddr,
      nkAddr, nkObjDownConv, nkObjUpConv} and result.len > 0:
    result = xrBare(result[0])

proc inCinitDone(e: var Emitter; c: ClassInfo): seq[PSym]

proc inAllRequired(e: var Emitter; c: ClassInfo): seq[PSym] =
  ## The fields that `new(C)` leaves None: each class's of `c` and its
  ## bases, but those its `=cinit` assigns on every path.
  var b = c
  while b != nil:
    let done = e.inCinitDone(b)
    for f in e.inRequired(b):
      if not done.anyIt(it.id == f.id): result.add f
    b = b.base

proc inLeftBy(e: var Emitter; c: ClassInfo; n: PNode): seq[PSym] =
  ## The fields that `n`, which makes a `c`, leaves None: all that `new(C)`
  ## does, but those that `C(f: v)` names.
  result = e.inAllRequired(c)
  let b = xrBare(n)
  if b.kind == nkObjConstr:
    for i in 1 ..< b.len:
      if b[i].kind == nkExprColonExpr and b[i][0].kind == nkSym:
        let given = b[i][0].sym.id
        result = result.filterIt(it.id != given)

proc inUse(e: var Emitter; fl: var InitFlow; s: PSym; n: PNode) =
  ## `s`, an object being made, used where its fields may still be None.
  let fs = fl.pending.getOrDefault(s.id)
  if fs.len == 0: return
  if fl.quiet:
    if not fl.used: fl.usedAt = n
    fl.used = true
  else:
    e.report(n, "`" & s.name.s & "` is used before its field" &
      (if fs.len > 1: "s " else: " ") & fs.mapIt("`" & it.name.s & "`").join(", ") &
      " " & (if fs.len > 1: "are" else: "is") & " assigned, which " &
      (if fs.len > 1: "are" else: "is") & " None until then; assign " &
      (if fs.len > 1: "them" else: "it") & " first, or declare " &
      (if fs.len > 1: "them" else: "it") & " `OrNone[...]`")
  fl.pending[s.id] = @[]   # (told once)

proc inLeft(e: var Emitter; fl: var InitFlow; s: PSym; n: PNode; what: string) =
  ## `s` leaves the proc (`what` says how) with fields not assigned.
  let fs = fl.pending.getOrDefault(s.id)
  if fs.len == 0: return
  if not fl.quiet:
    e.report(n, what & " leaves " & fs.mapIt("`" & s.name.s & "." & it.name.s & "`").join(", ") &
      " unassigned on some path, which " & (if fs.len > 1: "are" else: "is") &
      " never None otherwise; assign " & (if fs.len > 1: "them" else: "it") &
      ", or declare " & (if fs.len > 1: "them" else: "it") & " `OrNone[...]`")
  fl.pending[s.id] = @[]

proc inNeverNil(e: var Emitter; v: PSym): bool =
  ## Whether `v`, a variable, is of a class and not declared `OrNone[T]`.
  v.kind in {skVar, skLet, skResult} and sfGenSym notin v.flags and
    v.typ != nil and e.ownClassOf(v.typ) != nil and
    (if v.kind == skResult: not e.orNoneParam(v.owner, "result")
     else: not e.orNoneField(v))

proc inUnsetRead(e: var Emitter; fl: var InitFlow; v: PSym; n: PNode) =
  ## `v` read where it may not be assigned yet, and so nil.
  fl.unset.del v.id
  if fl.quiet:
    if not fl.used: fl.usedAt = n
    fl.used = true
  else:
    e.report(n, "`" & v.name.s & "` may be read before it is assigned, when it " &
      "is still nil, which it may not be (a class not declared `OrNone[...]`); " &
      "assign it on every path first, or declare it `OrNone[...]`")

proc inNilStore(e: var Emitter; fl: var InitFlow; v: PSym; value: PNode) =
  ## `v`, never nil, assigned `value`: an error if that is `nil`.
  if v.id notin fl.nonNil or fl.quiet: return
  let b = xrBare(value)
  if b != nil and b.kind == nkNilLit:
    e.report(value, (if v.kind == skResult: "the result" else: "`" & v.name.s & "`") &
      " (of class `" & e.ownClassOf(v.typ).name & "`) can't be nil; declare " &
      (if v.kind == skResult: "the result" else: "it") & " `OrNone[" &
      e.ownClassOf(v.typ).name & "]` if it may be")

proc inUnsetLeft(e: var Emitter; fl: var InitFlow; r: PSym; n: PNode; what: string) =
  ## `r`, the result, given back by `what` where it may not be assigned.
  if r == nil or r.id notin fl.unset: return
  fl.unset.del r.id
  if not fl.quiet:
    e.report(n, what & " may give back nil, as nothing assigned the result " &
      "on some path; its class `" & e.ownClassOf(r.typ).name & "` is not " &
      "declared `OrNone[...]`: assign it, or declare the result `OrNone[...]`")

var inVisiting: seq[int]   ## (the helpers being followed, which may call themselves)

proc inWalk(e: var Emitter; fl: var InitFlow; n: PNode; resultSym: PSym): bool

proc inHelper(e: var Emitter; q: PSym; idx: int; fields: seq[PSym]): (bool, seq[PSym], PNode) =
  ## Whether the proc `q` uses its parameter `idx`, an object whose
  ## `fields` are yet to assign, before it assigns them; and which of them
  ## it leaves unassigned on some path.
  if q.id in inVisiting or q.typ == nil or q.typ.n == nil or idx + 1 >= q.typ.n.len or
      q.typ.n[idx + 1].kind != nkSym or q.ast == nil or q.ast.len <= bodyPos:
    return (true, fields, nil)
  inVisiting.add q.id
  var fl = InitFlow(quiet: true)
  let p = q.typ.n[idx + 1].sym
  fl.pending[p.id] = fields
  discard e.inWalk(fl, q.ast[bodyPos], nil)
  discard inVisiting.pop()
  (fl.used, (if fl.used: fields else: fl.pending.getOrDefault(p.id)), fl.usedAt)

proc inWalk(e: var Emitter; fl: var InitFlow; n: PNode; resultSym: PSym): bool =
  ## Follows `n`, a statement or expression: false where it doesn't go on
  ## (a `return`, a `raise`).
  if n == nil: return true
  case n.kind
  of nkSym:
    if n.sym.id in fl.unset: e.inUnsetRead(fl, n.sym, n)
    elif n.sym.id in fl.pending: e.inUse(fl, n.sym, n)
    true
  of nkDotExpr, nkCheckedFieldExpr:
    var d = if n.kind == nkCheckedFieldExpr: n[0] else: n
    let x = if d.kind == nkDotExpr: inObj(d[0]) else: nil
    if x != nil and x.kind == nkSym and x.sym.id in fl.pending and d[1].kind == nkSym:
      # (another field of it is there to read; one yet to assign is None)
      if fl.pending[x.sym.id].anyIt(it.id == d[1].sym.id): e.inUse(fl, x.sym, n)
      true
    else:
      for i in 0 ..< n.len:
        if not e.inWalk(fl, n[i], resultSym): return false
      true
  of nkAsgn, nkFastAsgn:
    if not e.inWalk(fl, n[1], resultSym): return false
    var t = n[0]
    if t.kind == nkCheckedFieldExpr: t = t[0]
    if t.kind == nkDotExpr and inObj(t[0]).kind == nkSym and t[1].kind == nkSym and
        inObj(t[0]).sym.id in fl.pending:
      let id = inObj(t[0]).sym.id
      fl.pending[id] = fl.pending[id].filterIt(it.id != t[1].sym.id)
      return true
    let made = e.inMade(n[1])
    let tb = xrBare(t)
    if tb.kind == nkSym:
      # (the variable, assigned: no use of it, nor of what it held)
      e.inNilStore(fl, tb.sym, n[1])
      fl.unset.del tb.sym.id
      fl.pending.del tb.sym.id
      if made != nil:
        fl.pending[tb.sym.id] = e.inLeftBy(made, n[1])
        fl.made[tb.sym.id] = n[1]
      return true
    e.inWalk(fl, t, resultSym)
  of nkIdentDefs, nkVarTuple:
    if not e.inWalk(fl, n[^1], resultSym): return false
    if n.kind == nkIdentDefs:
      for k in 0 ..< n.len - 2:
        if n[k].kind == nkSym and e.inNeverNil(n[k].sym):
          let v = n[k].sym
          fl.nonNil.incl v.id
          if n[^1].kind == nkEmpty: fl.unset[v.id] = v
          else: e.inNilStore(fl, v, n[^1])
    let made = e.inMade(n[^1])
    if made != nil and n.len == 3 and n[0].kind == nkSym:
      fl.pending[n[0].sym.id] = e.inLeftBy(made, n[^1])
      fl.made[n[0].sym.id] = n[^1]
    true
  of nkCallKinds:
    # (`x of T` reads no field: the object's type)
    if n.len == 3 and n[0].kind == nkSym and (n[0].sym.magic == mOf or
        n[0].sym.name.s == "pyIsInstance") and inObj(n[1]).kind == nkSym and
        inObj(n[1]).sym.id in fl.pending:
      return true
    # (`new(result)`: of the class of its variable)
    if n.len == 2 and n[0].kind == nkSym and n[0].sym.magic == mNew and
        xrBare(n[1]).kind == nkSym:
      let c = e.ownClassOf(xrBare(n[1]).typ)
      fl.unset.del xrBare(n[1]).sym.id
      if c != nil:
        fl.pending[xrBare(n[1]).sym.id] = e.inAllRequired(c)
        fl.made[xrBare(n[1]).sym.id] = n
        return true
    # (an object being made, handed to a proc of the run's, not a method:
    # what that proc does with it, followed)
    let q = if n[0].kind == nkSym: n[0].sym else: nil
    let follow = q != nil and q.kind in {skProc, skFunc, skMethod} and q.magic == mNone and
      sfImportc notin q.flags and e.run.procs.anyIt(it.id == q.id)
    # (one handed by address, to a `var` parameter, is assigned there)
    for i in 1 ..< n.len:
      if n[i].kind in {nkHiddenAddr, nkAddr} and inObj(n[i]).kind == nkSym:
        fl.unset.del inObj(n[i]).sym.id
    # (nor does a proc that never returns go on)
    if q != nil and sfNoReturn in q.flags:
      for i in 1 ..< n.len: discard e.inWalk(fl, n[i], resultSym)
      return false
    var handed: seq[(int, PSym)]
    for i in 1 ..< n.len:
      let a = inObj(n[i])
      if follow and a.kind == nkSym and fl.pending.getOrDefault(a.sym.id).len > 0:
        handed.add (i - 1, a.sym)
      elif not e.inWalk(fl, n[i], resultSym): return false
    if n[0].kind != nkSym and not e.inWalk(fl, n[0], resultSym): return false
    for (idx, x) in handed:
      let fs = fl.pending.getOrDefault(x.id)
      if fs.len == 0: continue
      # (a method: each implementation the call may run, its overrides too)
      var used = false
      var at: PNode = nil
      var left: seq[PSym]
      var targets = @[q]
      if q.kind == skMethod and q.typ.n.len > 1 and q.typ.n[1].kind == nkSym:
        let base = e.ownClassOf(q.typ.n[1].sym.typ)
        for o in e.run.procs:
          if o.id == q.id or o.kind != skMethod or o.name.s != q.name.s or
              o.typ == nil or o.typ.n.len < 2 or o.typ.n[1].kind != nkSym:
            continue
          var c = e.ownClassOf(o.typ.n[1].sym.typ)
          while c != nil and c != base: c = c.base
          if c != nil: targets.add o
      for t in targets:
        let (u, l, w) = e.inHelper(t, idx, fs)
        if u and at == nil: at = w
        used = used or u
        for f in l:
          if not left.anyIt(it.id == f.id): left.add f
      if used:
        if fl.quiet:
          if not fl.used: fl.usedAt = n
          fl.used = true
        else:
          let where = if at == nil: "" else:
            " (line " & $e.srcLine(at.info) & " of " &
              extractFilename(e.origin(at.info)[0]) & ")"
          e.report(n, "`" & e.sourceName(q.name.s) & "` is handed `" & x.name.s &
            "` before its field" & (if fs.len > 1: "s " else: " ") &
            fs.mapIt("`" & it.name.s & "`").join(", ") & " " &
            (if fs.len > 1: "are" else: "is") & " assigned, and uses it" & where & " before " &
            "assigning " & (if fs.len > 1: "them" else: "it") & "; assign " &
            (if fs.len > 1: "them" else: "it") & " first, or declare " &
            (if fs.len > 1: "them" else: "it") & " `OrNone[...]`")
        fl.pending[x.id] = @[]
      else:
        fl.pending[x.id] = left
    true
  of nkIfStmt, nkIfExpr, nkCaseStmt, nkTryStmt:
    # (each branch from what is so before it; where they meet, what any
    # that goes on leaves)
    var start = 0
    if n.kind == nkCaseStmt:
      if not e.inWalk(fl, n[0], resultSym): return false
      start = 1
    var outs: seq[InitFlow]
    var cur = fl
    var exhaustive = n.kind == nkCaseStmt   # (Nim's case covers every value)
    for i in start ..< n.len:
      let br = n[i]
      var b = cur
      case br.kind
      of nkElifBranch, nkElifExpr:
        if not e.inWalk(cur, br[0], resultSym): break
        b = cur
        if e.inWalk(b, br[1], resultSym): outs.add b
      of nkElse, nkElseExpr:
        exhaustive = true
        if e.inWalk(b, br[0], resultSym): outs.add b
      of nkOfBranch:
        if e.inWalk(b, br[^1], resultSym): outs.add b
      of nkExceptBranch:
        # (from anywhere in the `try`: what was so before it, too)
        b = inUnion(fl, cur)
        if e.inWalk(b, br[^1], resultSym): outs.add b
      of nkFinally:
        # (on the way out of the others, no way out of its own: its uses
        # only, after the body)
        if not e.inWalk(b, br[^1], resultSym): outs.setLen 0
      else:
        # (a `try`'s body)
        if e.inWalk(b, br, resultSym):
          cur = b
          if n.kind == nkTryStmt: outs.add b
        elif n.kind == nkTryStmt: cur = b
    if n.kind in {nkIfStmt, nkIfExpr} and not exhaustive: outs.add cur
    if outs.len == 0: return false
    fl = outs[0]
    for o in outs[1 .. ^1]: fl = inUnion(fl, o)
    true
  of nkWhileStmt, nkForStmt:
    # (its body may run or not: what is so before it, or after it once)
    for i in 0 ..< n.len - 1:
      if not e.inWalk(fl, n[i], resultSym): return false
    var b = fl
    discard e.inWalk(b, n[^1], resultSym)
    fl = inUnion(fl, b)
    true
  of nkReturnStmt:
    if n.len > 0 and not e.inWalk(fl, n[0], resultSym): return false
    if resultSym != nil:
      e.inLeft(fl, resultSym, n, "this `return`")
      e.inUnsetLeft(fl, resultSym, n, "this `return`")
    false
  of nkRaiseStmt:
    if n.len > 0: discard e.inWalk(fl, n[0], resultSym)
    false
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef, nkLambda,
      nkDo, nkTemplateDef, nkMacroDef, nkTypeSection, nkConstSection,
      nkCommentStmt, nkEmpty, nkNilLit, nkCharLit .. nkTripleStrLit, nkType:
    true
  else:
    for i in 0 ..< n.safeLen:
      if not e.inWalk(fl, n[i], resultSym): return false
    true

proc inResultSym(s: PSym): PSym =
  if s.ast != nil and s.ast.len > resultPos and s.ast[resultPos].kind == nkSym:
    s.ast[resultPos].sym
  else: nil

proc inSelfFlow(e: var Emitter; p: PSym; fields: seq[PSym]; quiet: bool): InitFlow =
  ## The flow of `=cinit` or `=init`, `p`, whose `self` starts with
  ## `fields` to assign; what any path leaves.
  result.quiet = quiet
  if p == nil or p.typ == nil or p.typ.n == nil or p.typ.n.len < 2 or
      p.typ.n[1].kind != nkSym or p.ast == nil or p.ast.len <= bodyPos:
    return
  let self = p.typ.n[1].sym
  result.pending[self.id] = fields
  result.made[self.id] = p.ast
  discard e.inWalk(result, p.ast[bodyPos], nil)

var inCinitCache: Table[int, seq[PSym]]

proc inCinitDone(e: var Emitter; c: ClassInfo): seq[PSym] =
  ## The fields of `c`'s own that its `=cinit` assigns on every path.
  if c.obj.id in inCinitCache: return inCinitCache[c.obj.id]
  inCinitCache[c.obj.id] = @[]   # (no loop through itself)
  let req = e.inRequired(c)
  if c.cinit != nil and req.len > 0:
    let fl = e.inSelfFlow(c.cinit, req, quiet = true)
    let self = c.cinit.typ.n[1].sym
    let left = fl.pending.getOrDefault(self.id, req)
    for f in req:
      if not left.anyIt(it.id == f.id): result.add f
  inCinitCache[c.obj.id] = result

proc checkInitRules(e: var Emitter) =
  inCinitCache.clear()
  inVisiting.setLen 0
  # Where the module makes an object: each proc's `new(C)`.
  for s in e.symbols:
    if s.kind notin {skProc, skFunc, skMethod, skIterator, skConverter} or
        s.ast == nil or s.ast.len <= bodyPos or sfImportc in s.flags or
        s.magic != mNone or s.isGenericRoutine:
      continue
    if s.name.s in ["=cinit", "=init"]: continue   # (below, of its class)
    var fl = InitFlow()
    let r = inResultSym(s)
    # (not nimext's own, as the converters a dynamic access gives through)
    if r != nil and s.kind != skIterator and not s.name.s.startsWith("nimext") and
        e.inNeverNil(r):
      fl.unset[r.id] = r
      fl.nonNil.incl r.id
    let body = s.ast[bodyPos]
    var goes = e.inWalk(fl, body, r)
    if goes and r != nil and (body.kind == nkNilLit or
        body.typ != nil and body.typ.kind notin {tyVoid, tyTyped}):
      # (a body that is an expression: the result it gives)
      var last = body
      while last.kind in {nkStmtListExpr, nkStmtList} and last.len > 0: last = last[^1]
      e.inNilStore(fl, r, last)
      fl.unset.del r.id
    if goes and r != nil:
      e.inLeft(fl, r, s.ast[bodyPos], "the end of `" & e.sourceName(s.name.s) & "`")
      e.inUnsetLeft(fl, r, s.ast[bodyPos], "the end of `" & e.sourceName(s.name.s) & "`")
  # What Python makes: `=cinit`, then `=init`, of each class it can make.
  for c in e.classes:
    let req = e.inRequired(c)
    if req.len == 0: continue
    if c.cinit != nil:
      # (its uses of `self` before it assigns them; what it leaves, `=init`
      # may assign)
      var fl = e.inSelfFlow(c.cinit, req, quiet = false)
      if c.init == nil:
        e.inLeft(fl, c.cinit.typ.n[1].sym, c.cinit.ast, "`=cinit` of " & c.name)
    if c.init != nil:
      let done = e.inCinitDone(c)
      var rest: seq[PSym]
      for f in req:
        if not done.anyIt(it.id == f.id): rest.add f
      if rest.len > 0 and not c.final and not pythonCannotMake(c):
        # (`__init__`, which a Python subclass may override and not call)
        e.report(c.init.ast, "a Python subclass of " & c.name & " may override " &
          "`__init__` and not call this `=init`, leaving " &
          rest.mapIt("`self." & it.name.s & "`").join(", ") & " None: assign " &
          (if rest.len > 1: "them" else: "it") & " in `=cinit`, declare " &
          (if rest.len > 1: "them" else: "it") & " `OrNone[...]`, or mark " &
          c.name & " {.final.}")
      else:
        var fl = e.inSelfFlow(c.init, rest, quiet = false)
        e.inLeft(fl, c.init.typ.n[1].sym, c.init.ast, "`=init` of " & c.name)
    elif c.cinit == nil and not pythonCannotMake(c):
      e.report(newSymNode(c.t.sym, c.t.sym.info), c.name & " can be made by Python, which " &
        "leaves " & req.mapIt("`" & it.name.s & "`").join(", ") & " None: assign " &
        (if req.len > 1: "them" else: "it") & " in `=cinit` or `=init`, declare " &
        (if req.len > 1: "them" else: "it") & " `OrNone[...]`, or mark " & c.name &
        " {.noPythonNew.}")
