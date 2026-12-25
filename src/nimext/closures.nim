## Nim's closures, for nimext (included by emit.nim). A proc whose variables
## the procs (and lambdas) inside it use keeps them in its env, a box of the
## runtime's made as it starts: the proc and its closures share them, as
## Nim's do. A closure is a C function that takes last, as `__ntc_up`, the
## env of the proc it is in; as a value it is a box of the function and
## that env (`__ntc_nclo_new`), an object, which a call of the value
## unpacks. Every closure may raise, as a call of a value cannot tell which
## it calls.
##
## A proc in a closure is a closure too, of each proc around it: a
## closure's own env, `__ntc_env`, keeps the env it was given, as its
## `__ntc_up`, and so each env leads to the one of the proc around. (A proc
## that shares nothing has no env: what it is given is what the procs in it
## are given.)
##
## A nested proc that uses nothing of the procs around it is no closure
## (Nim's calling convention, not `closure`): a C function like the
## module's own, which takes no env and is a function pointer as a value.

const shareable = {skVar, skLet, skParam, skForVar, skResult, skTemp}

proc callArgs(e: var Emitter; n: PNode): string

proc routineDefs(n: PNode; acc: var seq[PNode]) =
  ## The procs and lambdas defined in `n`, not those inside them.
  if n == nil: return
  case n.kind
  of nkProcDef, nkFuncDef, nkLambda, nkDo, nkIteratorDef, nkMethodDef,
     nkConverterDef:
    acc.add n
  of nkTemplateDef, nkMacroDef, nkTypeSection: discard
  else:
    for i in 0 ..< n.safeLen: routineDefs(n[i], acc)

proc callsValue(n: PNode): bool =
  ## Whether `n` calls a closure (a value of a proc type), not counting the
  ## procs defined in it.
  if n == nil: return false
  if n.kind in {nkProcDef, nkFuncDef, nkLambda, nkDo, nkIteratorDef}: return false
  if n.kind in nkCallKinds and n.len > 0 and (n[0].kind != nkSym or
      n[0].sym.kind in shareable) and n[0].typ != nil and
      n[0].typ.skipTypes(abstractInst).kind == tyProc and
      n[0].typ.skipTypes(abstractInst).callConv == ccClosure:
    return true   # (a C function's pointer raises nothing)
  for i in 0 ..< n.safeLen:
    if callsValue(n[i]): return true

proc ownSyms(x: PNode; acc: var seq[PNode]) =
  ## The symbols that `x` names, a proc's body: not those of the procs
  ## defined in it, but each lambda in it, a value where it stands. (A proc
  ## defined by a name is named where it is used.)
  if x == nil: return
  case x.kind
  of nkSym: acc.add x
  of nkLambda, nkDo:
    if x[namePos].kind == nkSym: acc.add x[namePos]
  of nkProcDef, nkFuncDef, nkIteratorDef, nkMethodDef, nkConverterDef, nkTemplateDef,
     nkMacroDef, nkTypeSection: discard
  else:
    for i in 0 ..< x.safeLen: ownSyms(x[i], acc)

proc findInner(e: var Emitter; outer: PSym) =
  ## The procs defined in `outer`, and those in them: `innerOf`.
  var defs: seq[PNode]
  routineDefs(outer.ast[bodyPos], defs)
  for d in defs:
    if d.kind notin {nkProcDef, nkFuncDef, nkLambda, nkDo} or d[namePos].kind != nkSym:
      e.fail(d, "a nested " & $d.kind & " is not done yet")
    let n = d[namePos].sym
    if sfImportc in n.flags:
      e.addHeader(n)   # (C's function, declared where it is used: its header's)
      continue
    if n.id in e.innerOf: continue
    e.innerOf[n.id] = outer
    e.findInner(n)

proc listInner(e: var Emitter; outer, top: PSym; live: HashSet[int]) =
  ## `top`'s nested procs that are used, of any depth: each after the proc
  ## it is in, whose env's names it reads.
  var defs: seq[PNode]
  routineDefs(outer.ast[bodyPos], defs)
  for d in defs:
    let n = d[namePos].sym
    if n.id notin live or e.innerOf[n.id].id != outer.id: continue
    e.nested.mgetOrPut(top.id, @[]).add n
    e.listInner(n, top, live)

proc depthIn(e: Emitter; s: PSym): int =
  ## How many procs `s` is in.
  var around = s
  while around.id in e.innerOf:
    inc result
    around = e.innerOf[around.id]

proc isAround(e: Emitter; outer, inner: PSym): bool =
  ## Whether `inner` is defined in `outer`, or in a proc in it.
  var around = inner
  while around.id in e.innerOf:
    around = e.innerOf[around.id]
    if around.id == outer.id: return true

proc findClosures(e: var Emitter; procs: seq[PSym]) =
  ## Each proc's nested procs, however deep; which of them are closures; and
  ## the variables of each proc that the procs in it use. (Not in a
  ## generator.)
  for p in procs: e.findInner(p)
  # A nested proc that nothing uses is no code, as in Nim, which neither
  # checks what it captures: `live`, those that a proc names, or a nested
  # proc that is used itself.
  var named: Table[int, seq[PNode]]
  var live: HashSet[int]
  var todo: seq[PSym]
  for p in procs:
    if p.id notin e.innerOf: todo.add p
  while todo.len > 0:
    let p = todo.pop
    var acc: seq[PNode]
    ownSyms(p.ast[bodyPos], acc)
    named[p.id] = acc
    for x in acc:
      if x.sym.id in e.innerOf and x.sym.id notin live:
        live.incl x.sym.id
        todo.add x.sym
  var all: seq[PSym]
  for p in procs:
    if p.id in e.innerOf or p.id in e.nested: continue
    e.listInner(p, p, live)
    all.add e.nested.getOrDefault(p.id)
  # A closure is a proc that uses a variable of a proc around it, or a proc
  # that is given such a proc's env: a closure defined around it or beside
  # it, or one in it that reaches past it. `reach`: how deep the outermost
  # proc is whose env a nested proc needs (none: `high(int)`). Nim's `sem`
  # marks only the first kind, and those around them; the rest are its
  # lambda lifting's, which nimext does not run.
  var reach: Table[int, int]
  for n in all:
    reach[n.id] = if n.typ.callConv == ccClosure: e.depthIn(n) - 1 else: high(int)
  proc shared(e: Emitter; s, user: PSym): bool =
    s.kind in shareable and s.owner != nil and s.owner.id != user.id and
      s.owner.kind in routineKinds
  var changed = true
  while changed:
    changed = false
    for n in all:
      let depth = e.depthIn(n)
      var r = reach[n.id]
      for x in named[n.id]:
        let s = x.sym
        if e.shared(s, n):
          if not e.isAround(s.owner, n):
            e.fail(x, "a closure of an outer proc's variable is not done yet")
          r = min(r, e.depthIn(s.owner))
        elif s.kind in {skProc, skFunc} and s.id != n.id and s.id in reach and
            reach[s.id] < depth:
          r = min(r, reach[s.id])
      if r < reach[n.id]:
        reach[n.id] = r
        changed = true
  for n in all:
    if reach[n.id] == high(int):
      # (no closure: a proc like the module's own, which may raise as they do)
      if not procs.anyIt(it.id == n.id): e.plainNested.add n
      if callsValue(n.ast[bodyPos]) and not noRaise(n): e.fallible.incl n.id
      continue
    if n.typ.callConv != ccClosure:
      if n.typ.callConv != ccNimCall or tfExplicitCallConv in n.typ.flags:
        var what = n.ast
        for x in named[n.id]:
          if e.shared(x.sym, n) or x.sym.kind in {skProc, skFunc} and x.sym.id in reach and
              x.sym.id != n.id and reach[x.sym.id] < e.depthIn(n):
            what = x
            break
        e.fail(what, "illegal capture" & (if what.kind == nkSym: " '" & what.sym.name.s & "'" else: "") &
          " because '" & n.name.s & "' has the calling convention: <" &
          $n.typ.callConv & ">")
      n.typ.callConv = ccClosure   # (as Nim's lambda lifting has it)
    e.nestedOf[n.id] = e.innerOf[n.id]
    e.fallible.incl n.id
    for x in named[n.id]:
      let s = x.sym
      if not e.shared(s, n): continue
      if s.kind == skResult or classifyViewType(s.typ) != noView:
        # (Nim's own error, of its lambda lifting: `result`, and what is
        # lent, a loop's variable over a seq's items)
        e.fail(x, "'" & s.name.s & "' is of type <" & typeToString(s.typ.skipTypes({tyVar})) &
          "> which cannot be captured as it would violate memory safety, declared here: " &
          e.where(newSymNode(s, s.info)).strip & "; using '-d:nimNoLentIterators' helps " &
          "in some cases. Consider using a <ref T> which can be captured.")
      if not e.envVars.getOrDefault(s.owner.id).anyIt(it.id == s.id):
        e.envVars.mgetOrPut(s.owner.id, @[]).add s
  for p in procs:
    if callsValue(p.ast[bodyPos]) and not noRaise(p): e.fallible.incl p.id

proc envStruct(e: var Emitter; p: PSym): string =
  "struct __ntc_env_" & e.procName(p)[8 .. ^1]

proc envOf(e: var Emitter; cur, target: PSym; n: PNode): string =
  ## In `cur`'s function, the env that the procs in `target` are given:
  ## `target` is `cur`, or a proc around it. (Its own env, where it has
  ## one; else the one it was given itself.)
  if cur == nil: return "NULL"
  if cur.id == target.id:
    return (if cur.id in e.envVars: "__ntc_env"
            elif cur.id in e.nestedOf: "__ntc_up" else: "NULL")
  if cur.id notin e.nestedOf:
    e.fail(n, "the env of `" & target.name.s & "` in `" & cur.name.s &
      "`, no closure (nimext's own mistake, in `findClosures`)")
  # (what `cur` was given is its proc's; each proc around that has an env
  # of its own keeps the one it was given)
  result = "__ntc_up"
  var around = e.nestedOf[cur.id]
  while around.id != target.id:
    if around.id notin e.nestedOf:
      e.fail(n, "the env of `" & target.name.s & "` in `" & cur.name.s &
        "`, which is in no closure of it (nimext's own mistake, in `findClosures`)")
    if around.id in e.envVars:
      result = "((" & e.envStruct(around) & " *)__NTC_BOX(" & result & ")->data)->__ntc_up"
    around = e.nestedOf[around.id]

proc envNames(e: var Emitter; s: PSym) =
  ## Each shared variable's name in `s`: its env's field, named as its own
  ## proc names it. (Those of the procs around first: its own names are
  ## none of theirs.)
  var around = s
  while around.id in e.nestedOf:
    around = e.nestedOf[around.id]
    for v in e.envVars.getOrDefault(around.id):
      e.fn.names[v.id] = e.envField[v.id]
      e.fn.used.incl e.envField[v.id]
  for v in e.envVars.getOrDefault(s.id):
    if v.id notin e.envField: e.envField[v.id] = e.localName(v)
    e.fn.names[v.id] = e.envField[v.id]
    e.fn.used.incl e.envField[v.id]

proc envStart(e: var Emitter; s: PSym) =
  ## A proc's env, made as it starts, with its shared parameters (and, a
  ## nested proc's, the env it was given).
  if s.id notin e.envVars: return
  let st = e.envStruct(s)
  var L = @[st & " {"]
  var objs, seqs: seq[string]
  if s.id in e.nestedOf:
    L.add "  PyObject *__ntc_up;"
    objs.add "__ntc_up"
  for v in e.envVars[s.id]:
    L.add "  " & e.decl(v.typ, e.envField[v.id], v.ast) & ";"
    if isPy(v.typ): objs.add e.envField[v.id]
    elif isCSeq(v.typ): seqs.add e.envField[v.id]   # (its own, freed with it)
  if L.len == 1: L.add "  char __ntc_empty;"
  L.add "};"
  let stem = st[7 .. ^1]
  L.add "static int __ntc_tr_" & stem & "(void *d, visitproc visit, void *arg) {"
  for o in objs: L.add "  Py_VISIT(((" & st & " *)d)->" & o & ");"
  L.add "  return 0;\n}"
  L.add "static void __ntc_cl_" & stem & "(void *d) {"
  for o in objs: L.add "  Py_CLEAR(((" & st & " *)d)->" & o & ");"
  for q in seqs: L.add "  __ntc_seq_free(&((" & st & " *)d)->" & q & ");"
  L.add "}"
  e.typeDefs.add L.join("\n")
  e.fn.decls.add "PyObject *__ntc_env = NULL;"
  e.fn.objVars.add "__ntc_env"
  e.ln "__ntc_env = __ntc_box_new(sizeof(" & st & "), __ntc_tr_" & stem & ", __ntc_cl_" & stem & ");"
  e.chk("!__ntc_env", s.ast)
  if s.id in e.nestedOf:
    e.ln "((" & st & " *)__NTC_BOX(__ntc_env)->data)->__ntc_up = Py_XNewRef(__ntc_up);"
  for v in e.envVars[s.id]:
    if v.kind == skParam:
      let f = e.envField[v.id]
      if isCSeq(v.typ):
        # (a copy of the caller's)
        e.chk("__ntc_seq_assign(&" & f & ", __ntc_p_" & f & ", " & e.itemSize(v.typ, s.ast) &
          ") < 0", s.ast)
      else:
        e.ln f & " = " & (if isPy(v.typ): "Py_XNewRef(__ntc_p_" & f & ")" else: "__ntc_p_" & f) & ";"

proc envDefines(e: var Emitter; s: PSym; undo: bool): string =
  ## The `#define`s that make a shared variable's name its env's field (or
  ## the `#undef`s after the function): `s`'s own, and those of the procs
  ## around it.
  var owner = s
  while true:
    if owner.id in e.envVars:
      let st = e.envStruct(owner)
      let env = e.envOf(s, owner, s.ast)
      for v in e.envVars[owner.id]:
        let f = e.envField[v.id]
        result.add(if undo: "#undef " & f & "\n"
                   else: "#define " & f & " (((" & st & " *)__NTC_BOX(" & env & ")->data)->" & f & ")\n")
    if owner.id notin e.nestedOf: break
    owner = e.nestedOf[owner.id]

proc closureValue(e: var Emitter; s: PSym; n: PNode): string =
  ## A nested proc as a value: a closure of its function and the env of the
  ## proc it is in; or, one that is no closure, its function.
  if s.id notin e.innerOf: e.fail(n, "a closure that nimext did not find")
  if s.id notin e.nestedOf: return e.procName(s)
  e.objTmp("__ntc_nclo_new((void *)" & e.procName(s) & ", " &
    e.envOf(e.fn.sym, e.nestedOf[s.id], n) & ")", n)

proc procAsClosure(e: var Emitter; s: PSym; t: PType; n: PNode): string =
  ## A proc of no env (the module's, another's, a library's) where a closure
  ## is expected, `keep(xs, odd)`: a closure of a function of the closure's
  ## kind, which calls it (see `closureCall`: every closure may raise).
  let home = e.homeFile(s)
  let f = if home == e.ownFile or s.id in e.instanceIds or s.id in e.innerOf: e.procName(s)
          elif fromSystem(s) and s.name.s == "cmp" and s.typ.n.len == 3 and
              isNStr(s.typ.n[1].typ): "__ntc_nstr_cmp"   # (system's, of strings)
          else: e.importedProc(s, home)
  let key = "thunk " & f
  let name = "__ntc_th_" & mangle(f)
  if key notin e.helpers:
    e.helpers.incl key
    var params, args: seq[string]
    for i in 1 ..< t.n.len:
      if isMarker(t.n[i].typ): continue
      let a = "__a" & $i
      params.add e.decl(t.n[i].typ, a, n).strip
      args.add a
    params.add "PyObject *__env"
    let ret = t.returnType
    let call = f & "(" & args.join(", ") & ")"
    var body: string
    if ret.isVoid:
      body = (if s.id in e.fallible: "  return " & call & ";"
              else: "  " & call & ";\n  return 0;")
    else: body = "  return " & call & ";"
    let rt = if ret.isVoid: "int" else: e.cType(ret, n)
    e.bodies.add "static " & rt & (if rt.endsWith("*"): "" else: " ") & name & "(" &
      params.join(", ") & ") {\n  (void)__env;\n" & body & "\n}"
    e.protos.add "static " & rt & (if rt.endsWith("*"): "" else: " ") & name & "(" &
      params.join(", ") & ");"
  e.objTmp("__ntc_nclo_new((void *)" & name & ", NULL)", n)

proc pointerAsClosure(e: var Emitter; value: PNode; t: PType; n: PNode): string =
  ## A function pointer that is a value (a variable's, of a proc that is no
  ## closure) where a closure is expected: a closure of a function of the
  ## closure's kind, which calls the pointer that its env, a box, holds.
  let ft = value.typ.skipTypes(abstractInst)
  let fp = e.cType(ft, n)
  let key = "thunk of " & fp
  let name = "__ntc_thp_" & mangle(fp)
  if key notin e.helpers:
    e.helpers.incl key
    var params, args: seq[string]
    for i in 1 ..< t.n.len:
      if isMarker(t.n[i].typ): continue
      let a = "__a" & $i
      params.add e.decl(t.n[i].typ, a, n).strip
      args.add a
    params.add "PyObject *__env"
    let ret = t.returnType
    let call = "(*(" & fp & " *)__NTC_BOX(__env)->data)(" & args.join(", ") & ")"
    # (a closure of no result says whether it raised; so does a pointer of
    # Nim's own convention: see `fnRaises`)
    let body = if ret.isVoid and not fnRaises(ft): "  " & call & ";\n  return 0;"
               else: "  return " & call & ";"
    let rt = if ret.isVoid: "int" else: e.cType(ret, n)
    let head = "static " & rt & (if rt.endsWith("*"): "" else: " ") & name & "(" &
      params.join(", ") & ")"
    e.bodies.add head & " {\n" & body & "\n}"
    e.protos.add head & ";"
  let held = e.expr(value)
  let box = e.objTmp("__ntc_box_new(sizeof(" & fp & "), NULL, NULL)", n)
  e.ln "*(" & fp & " *)__NTC_BOX(" & box & ")->data = " & held & ";"
  e.objTmp("__ntc_nclo_new((void *)" & name & ", " & box & ")", n)

proc closureCall(e: var Emitter; n: PNode): string =
  ## A call of a closure, a value: its function, given its env last. (It
  ## may raise, as every closure may.)
  let t = n[0].typ.skipTypes(abstractInst)
  if t.kind != tyProc: e.fail(n, "a call of a value is not done yet")
  if t.callConv != ccClosure and not fnRaises(t):
    # (a C function's pointer: C's call, which raises nothing)
    return "(" & e.expr(n[0]) & ")(" & e.callArgs(n) & ")"
  if t.callConv != ccClosure:
    # (one of Nim's own convention, a stream's `readDataImpl`: it may
    # raise, and says so as a proc of the module does)
    let fp = e.cVar(e.cType(t, n))
    e.ln fp & " = " & e.expr(n[0]) & ";"
    let call = fp & "(" & e.callArgs(n) & ")"
    let ret = t.returnType
    if isPy(ret): return e.objTmp(call, n)
    if ret.isVoid:
      e.chk(call & " < 0", n)
      return ""
    if isCSeq(ret):
      let v = e.seqVar
      e.ln "{ __ntc_seq __r = " & call & "; __ntc_seq_move(&" & v & ", &__r); }"
      e.chk("PyErr_Occurred()", n)
      return v
    let v = e.cVar(e.cType(ret, n))
    e.ln v & " = " & call & ";"
    case ret.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
    of tyInt .. tyUInt64, tyChar, tyEnum:
      e.chk(v & " == " & e.castTo(ret, "-1", n) & " && PyErr_Occurred()", n)
    else: e.chk("PyErr_Occurred()", n)
    return v
  let c = e.expr(n[0])
  var params: seq[string]
  for i in 1 ..< t.n.len:
    if not isMarker(t.n[i].typ): params.add e.decl(t.n[i].typ, "", n).strip
  params.add "PyObject *"
  let ret = t.returnType
  let r = if ret.isVoid: "int" else: e.cType(ret, n)
  var args = e.callArgs(n)
  args = (if args.len > 0: args & ", " else: "") & "__NTC_NCLO(" & c & ")->env"
  let call = "((" & r & " (*)(" & params.join(", ") & "))__NTC_NCLO(" & c & ")->fn)(" &
    args & ")"
  if isPy(ret): e.objTmp(call, n)
  elif ret.isVoid:
    e.chk(call & " < 0", n)
    ""
  elif isCSeq(ret):
    # (a seq or string it makes: the caller's, to free or to take over)
    let v = e.seqVar
    e.ln "{ __ntc_seq __r = " & call & "; __ntc_seq_move(&" & v & ", &__r); }"
    e.chk("PyErr_Occurred()", n)
    v
  else:
    let v = e.cVar(r)
    e.ln v & " = " & call & ";"
    case ret.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
    of tyInt .. tyUInt64, tyChar, tyEnum:
      e.chk(v & " == " & e.castTo(ret, "-1", n) & " && PyErr_Occurred()", n)
    else: e.chk("PyErr_Occurred()", n)
    v
