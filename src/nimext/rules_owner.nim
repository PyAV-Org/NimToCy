# Included by rules.nim: see there. The rules of what owns what: a class's
# `=destroy` and the GC (`ownCheckGc`), `{.noGcClear.}` and `=del`, and `var`
# parameters that nimext can't pass.
#
# Most of what nimext's translator checked here Nim's checker checks now (`lent`
# and `sink` results and parameters, a `var` argument that is no variable,
# `(a, b) = t` of an undeclared `b`), or nimext does as Nim does (a call of a
# proc with a `var` parameter of a Python type anywhere, one variable
# passed to two of them, a change of one in a `finally`; a default value,
# made at each call by the def proc's wrapper, after the module's start).

type
  GcUse = object
    ## A use that `=destroy`, through a parameter, makes of the object it
    ## frees (see `ownCheckGc`).
    node: PNode
    field: PSym       ## a field holding a Python object, read
    owner: ClassInfo  ## (the class declaring it)
    callee: PSym      ## or the object passed on to a proc of the module,
    arg: int          ## as its parameter `arg`
    escapes: bool     ## or to code that can't be followed

proc ownClassOf(e: Emitter; t: PType): ClassInfo =
  ## The run's class that `t` is, or nil (without `classOfType`'s note of a
  ## class the module uses).
  if t == nil: return nil
  var s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind == tyRef: s = s.elementType.skipTypes({tyGenericInst, tyAlias})
  if s.kind != tyObject: return nil
  e.run.classByObj.getOrDefault(s.id)

proc ownFieldClass(e: Emitter; t: PType; f: PSym): ClassInfo =
  ## The class of `t`'s, or a base of it, that declares the field `f`.
  var c = e.ownClassOf(t)
  while c != nil:
    for g in c.fields:
      if g.id == f.id: return c
    c = c.base

proc gcBare(n: PNode): PNode =
  ## `n` without the conversions and dereferences Nim adds to it.
  result = n
  while true:
    case result.kind
    of nkHiddenDeref, nkDerefExpr, nkObjUpConv, nkObjDownConv, nkHiddenAddr:
      result = result[0]
    of nkHiddenSubConv, nkHiddenStdConv, nkConv:
      result = result[1]
    of nkPar, nkStmtListExpr:
      if result.len != 1: return
      result = result[0]
    else: return

proc gcIsParam(n: PNode; p: PSym): bool =
  let n = gcBare(n)
  n.kind == nkSym and n.sym == p

proc gcField(n: PNode; p: PSym): PSym =
  ## The field of `p` that `n` reads (`p.f`), or nil.
  var n = n
  if n.kind == nkCheckedFieldExpr: n = n[0]
  if n.kind == nkDotExpr and n.len == 2 and n[1].kind == nkSym and
      n[1].sym.kind == skField and gcIsParam(n[0], p):
    return n[1].sym

proc gcNilTested(n: PNode): PNode =
  ## The operand of `x == nil`, `x != nil` (and `is`, `isnot`) or
  ## `isNil(x)`, or nil.
  if n.kind notin nkCallKinds or n[0].kind != nkSym: return nil
  let name = n[0].sym.name.s
  if n.len == 2 and name == "isNil": return n[1]
  if n.len == 3 and name in ["==", "!=", "=@=", "!@=", "is", "isnot"]:
    if gcBare(n[2]).kind == nkNilLit: return n[1]
    if gcBare(n[1]).kind == nkNilLit: return n[2]

proc gcTruthTested(n: PNode): PNode =
  ## The operand of a converter to `bool` (`if x:` of a Python value), or nil.
  if n.kind in {nkHiddenCallConv, nkCall} and n.len == 2 and
      n[0].kind == nkSym and n[0].sym.kind == skConverter and n.typ != nil and
      n.typ.skipTypes(abstractRange).kind == tyBool:
    return n[1]

proc gcFacts(n: PNode; p: PSym; holds: bool; facts: var seq[int]) =
  ## The fields of `p` known not to be None (nil) where `n` is `holds`.
  if n.kind in {nkPar, nkStmtListExpr} and n.len == 1:
    gcFacts(n[0], p, holds, facts)
    return
  if n.kind notin nkCallKinds or n.len == 0 or n[0].kind != nkSym: return
  let s = n[0].sym
  case s.magic
  of mNot: gcFacts(n[1], p, not holds, facts)
  of mAnd, mOr:
    if s.magic == mAnd and holds or s.magic == mOr and not holds:
      gcFacts(n[1], p, holds, facts)
      gcFacts(n[2], p, holds, facts)
  else:
    let tested = gcNilTested(n)
    if tested != nil:
      let f = gcField(gcBare(tested), p)
      let notNil = s.name.s in ["!=", "!@=", "isnot"]
      if f != nil and notNil == holds: facts.add f.id
    elif holds and gcTruthTested(n) != nil:
      let f = gcField(gcBare(gcTruthTested(n)), p)
      if f != nil: facts.add f.id

proc gcLast(n: PNode): PNode =
  ## A statement list's last statement.
  result = n
  while result.kind in {nkStmtList, nkStmtListExpr} and result.len > 0:
    result = result[^1]

proc gcCallee(e: Emitter; s: PSym): int =
  ## Whether `=destroy` may pass its object to `s`: 0, a proc of the
  ## module's, whose uses are followed; 1, another module's of the run, as
  ## the translator took them; 2, code nimext can't follow (C, Python,
  ## prelude.nim's or Nim's).
  if s.kind notin {skProc, skFunc, skMethod, skIterator} or
      s.magic != mNone or sfImportc in s.flags or s.ast == nil or
      s.ast.len <= bodyPos or s.ast[bodyPos].kind == nkEmpty:
    return 2
  let home = e.homeFile(s)
  if home == e.ownFile: 0
  elif home in e.run.modules: 1
  else: 2

proc gcWalk(e: Emitter; n: PNode; p: PSym; guards: var seq[int];
            uses: var seq[GcUse])

proc gcWalkStmts(e: Emitter; n: PNode; p: PSym; guards: seq[int];
                 uses: var seq[GcUse]) =
  ## A statement list, whose own guards (`if p.f == nil: return`) hold for
  ## the statements after them.
  var guards = guards
  if n.kind in {nkStmtList, nkStmtListExpr}:
    for it in n: e.gcWalk(it, p, guards, uses)
  else: e.gcWalk(n, p, guards, uses)

proc gcWalk(e: Emitter; n: PNode; p: PSym; guards: var seq[int];
            uses: var seq[GcUse]) =
  ## The uses of `p` in `n`, where the fields `guards` are known not to be
  ## nil. A node is seen before its operands.
  case n.kind
  of nkSym:
    if n.sym == p: uses.add GcUse(node: n, escapes: true)
  of nkDotExpr, nkCheckedFieldExpr:
    let f = gcField(n, p)
    if f == nil:
      for it in n: e.gcWalk(it, p, guards, uses)
    elif f.holds and f.id notin guards:
      let c = e.ownFieldClass(p.typ, f)
      if c == nil or not c.noGcClear:
        uses.add GcUse(node: n, field: f, owner: c)
  of nkAsgn, nkFastAsgn:
    # (a field assigned, not read)
    if gcField(n[0], p) == nil: e.gcWalk(n[0], p, guards, uses)
    e.gcWalk(n[1], p, guards, uses)
  of nkIfStmt, nkIfExpr:
    var prev: seq[PNode]
    for br in n:
      var inner = guards
      for c in prev: gcFacts(c, p, false, inner)
      if br.kind in {nkElifBranch, nkElifExpr}:
        e.gcWalk(br[0], p, inner, uses)
        gcFacts(br[0], p, true, inner)
        e.gcWalkStmts(br[1], p, inner, uses)
        prev.add br[0]
      else: e.gcWalkStmts(br[0], p, inner, uses)
    if n.len == 1 and n[0].kind == nkElifBranch and gcLast(n[0][1]).kind in
        {nkReturnStmt, nkRaiseStmt, nkBreakStmt, nkContinueStmt}:
      gcFacts(n[0][0], p, false, guards)   # (`if p.f == nil: return`)
  of nkStmtList, nkStmtListExpr:
    e.gcWalkStmts(n, p, guards, uses)
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkLambda, nkDo,
     nkTemplateDef, nkMacroDef, nkTypeSection, nkConstSection, nkCommentStmt:
    discard
  of nkCallKinds:
    let tested = gcNilTested(n)
    if tested != nil:
      let x = gcBare(tested)
      if gcField(x, p) == nil and not gcIsParam(x, p): e.gcWalk(x, p, guards, uses)
      return
    let truth = gcTruthTested(n)
    if truth != nil and gcField(gcBare(truth), p) != nil: return
    let callee = if n[0].kind == nkSym: n[0].sym else: nil
    if callee == nil: e.gcWalk(n[0], p, guards, uses)
    for i in 1 ..< n.len:
      if callee != nil and gcIsParam(n[i], p):
        case e.gcCallee(callee)
        of 0: uses.add GcUse(node: gcBare(n[i]), callee: callee, arg: i - 1)
        of 1: discard
        else: uses.add GcUse(node: gcBare(n[i]), escapes: true)
      else: e.gcWalk(n[i], p, guards, uses)
  else:
    for i in 0 ..< n.safeLen: e.gcWalk(n[i], p, guards, uses)

proc gcUses(e: Emitter; q: PSym; idx: int): seq[GcUse] =
  ## The uses that the proc `q` makes of its parameter `idx`, the object a
  ## `=destroy` frees: a field holding a Python object read where no test
  ## has shown it is not nil, and the object passed on.
  let t = q.typ
  if t == nil or t.n == nil or idx + 1 >= t.n.len or
      t.n[idx + 1].kind != nkSym or q.ast == nil or q.ast.len <= bodyPos:
    return
  e.gcWalkStmts(q.ast[bodyPos], t.n[idx + 1].sym, @[], result)

var gcReached: HashSet[int]
  ## the procs that a `=destroy` runs, or passes its object to (see
  ## `ownCheckGc`), whose test of a field for nil is no mistake

proc ownCheckGc(e: var Emitter) =
  ## When a class instance in a reference cycle is collected, the GC first
  ## clears its fields that hold Python objects, setting them to None
  ## (`tp_clear`); then `=destroy` runs. Reading such a field there gets
  ## None, where the field's declared class does not hold: through it, a C
  ## field or a method reads None's memory. And an object being freed must
  ## not be handed to code that could keep it. So `=destroy`, and what it
  ## passes the object to, may not do either, unless the class declaring
  ## the field is `{.noGcClear.}`.
  proc targets(e: Emitter; s: PSym): seq[PSym] =
    ## The procs a call of `s` may run: a method's overrides too.
    result.add s
    if s.kind != skMethod: return
    let base = e.ownClassOf(s.typ.n[1].sym.typ)
    for q in e.procs:
      if q == s or q.kind != skMethod or q.name.s != s.name.s: continue
      var c = e.ownClassOf(q.typ.n[1].sym.typ)
      while c != nil and c != base: c = c.base
      if c != nil: result.add q
  var reported: seq[PNode]
  var cache: Table[(int, int), seq[GcUse]]
  gcReached.clear()
  for c in e.classes:
    let d = c.destroy
    if d == nil or d.typ == nil or d.typ.n == nil or d.typ.n.len < 2: continue
    var stack = @[(d, 0, "")]
    var seen: seq[(int, int)]
    while stack.len > 0:
      let (q, idx, via) = stack.pop()
      if (q.id, idx) in seen: continue
      seen.add (q.id, idx)
      gcReached.incl q.id
      if (q.id, idx) notin cache: cache[(q.id, idx)] = e.gcUses(q, idx)
      for u in cache[(q.id, idx)]:
        if reported.anyIt(it == u.node): continue
        let at = "`=destroy` of " & c.name &
          (if via.len > 0: " (through " & via & ")" else: "")
        if u.field != nil:
          reported.add u.node
          let owner = if u.owner != nil: u.owner.name else: c.name
          let p = q.typ.n[idx + 1].sym
          e.report(u.node, "`" & p.name.s & "." & u.field.name.s &
            "` is a Python object, which " & at & " may find cleared to " &
            "None: when the object is in a reference cycle, the GC clears " &
            "such fields first. Test it for nil first, or mark " & owner &
            " {.noGcClear.}")
        elif u.escapes:
          reported.add u.node
          e.report(u.node, at & " hands the object it frees to code " &
            "nimext can't follow, which could keep it or use its fields")
        elif u.callee != nil:
          for target in e.targets(u.callee):
            stack.add (target, u.arg,
              (if via.len > 0: via & ", " else: "") & e.sourceName(target.name.s))

proc ownCheckNoGcClear(e: var Emitter) =
  ## `{.noGcClear.}` keeps a class's fields from the GC: it is for a class
  ## (a `ref object`), not an `object` or a `{.pyclass.}`.
  for s in e.symbols:
    if s.kind != skType or s.ast == nil or s.ast.kind != nkTypeDef or
        s.ast[0].kind != nkPragmaExpr:
      continue
    var marked = false
    for it in s.ast[0][1]:
      let head = if it.kind in {nkExprColonExpr, nkCall}: it[0] else: it
      if head.kind == nkSym and head.sym.name.s == "noGcClear" or
          head.kind == nkIdent and head.ident.s == "noGcClear":
        marked = true
    if marked and (e.ownClassOf(s.typ) == nil or s.typ.skipTypes(
        {tyGenericInst, tyAlias}).kind != tyRef):
      e.report(newSymNode(s, s.info), "{.noGcClear.} is for a class")

proc ownCheckDel(e: var Emitter) =
  ## `=del` of a class without a key would be Python's `__del__`.
  for s in e.procs:
    if s.name.s != "=del" or s.typ == nil or s.typ.n == nil or
        s.typ.n.len != 2 or s.typ.n[1].kind != nkSym:
      continue
    if e.ownClassOf(s.typ.n[1].sym.typ) == nil: continue   # (a `{.pyclass.}`'s)
    e.report(s.ast, "`=del` without a key would be `__del__`, which Cython " &
      "drops from limited-API builds for Python before 3.15, silently; " &
      "free a resource in `=destroy` (see the README's \"Destructors " &
      "and the GC\"), or give it an object of its own that does")

proc ownCheckVarParams(e: var Emitter) =
  ## A `var` parameter is the caller's variable, by reference: of a Python
  ## type, a `PyObject **`. Python can't pass a variable, so a def proc's
  ## is an error; nor are a method's (through its vtable) and an iterator's
  ## of a Python type done, nor an array's of objects. A C array's is its
  ## first item's pointer, as C passes one.
  var procs = e.procs
  for s in e.symbols:
    if s.kind == skIterator and s.ast != nil and s.ast.len > bodyPos and
        s.ast[bodyPos].kind != nkEmpty and not fromPrelude(s):
      procs.add s
  for s in procs:
    let t = s.typ
    if t == nil or t.n == nil: continue
    let fromPython = s.hasPragma(["def", "py", "cpdef"]) or e.run.isCpdef(s)
    for i in 1 ..< t.n.len:
      if t.n[i].kind != nkSym: continue
      let p = t.n[i].sym
      if p.typ == nil or p.typ.kind != tyVar: continue
      let at = newSymNode(p, p.info)
      let et = p.typ.elementType
      if isPy(et):
        if fromPython:
          e.report(at, "`var " & typeToString(et) & "`: a `var` parameter " &
            "of a Python type needs a cdef proc: Python callers cannot " &
            "pass a variable")
        elif s.kind in {skMethod, skIterator}:
          e.report(at, "a `var` parameter of a Python type is a module's " &
            "proc's (not a method's or an iterator's)")
      elif fromPython:
        e.report(at, "a `var` parameter needs a cdef proc: Python callers " &
          "cannot pass a variable by reference")
      elif et.skipTypes({tyGenericInst, tyAlias}).kind == tyArray and e.ownsItems(et):
        e.report(at, "`var " & typeToString(et) & "`: an array of Python " &
          "objects or seqs passed by reference is not done yet")

proc checkOwnerRules(e: var Emitter) =
  e.ownCheckGc()
  e.ownCheckNoGcClear()
  e.ownCheckDel()
  e.ownCheckVarParams()
