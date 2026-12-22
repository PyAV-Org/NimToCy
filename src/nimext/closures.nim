## Nim's closures, for nimext (included by emit.nim). A proc whose variables
## its nested procs (and lambdas) use keeps them in its env, a box of the
## runtime's made as it starts: the proc and its closures share them, as
## Nim's do. A nested proc is a C function that takes the env last; a
## closure as a value is a box of the function and the env
## (`__ntc_nclo_new`), an object, which a call of the value unpacks. Every
## closure may raise, as a call of a value cannot tell which it calls.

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

proc closureUses(e: var Emitter; x: PNode; inner, outer: int; vars: var seq[PSym]) =
  ## The variables of the proc `outer` that its nested proc `inner` uses.
  if x == nil: return
  if x.kind in {nkProcDef, nkFuncDef}: return   # (a proc in it: see `findClosures`)
  if x.kind == nkSym and x.sym.kind in shareable and x.sym.owner != nil and
      x.sym.owner.id != inner and x.sym.owner.kind in routineKinds:
    if x.sym.owner.id != outer: e.fail(x, "a closure of an outer proc's variable is not done yet")
    if x.sym.kind in {skForVar, skResult}:
      e.fail(x, "a closure's use of a loop's variable or of `result` is not done yet")
    if not vars.anyIt(it.id == x.sym.id): vars.add x.sym
  for i in 0 ..< x.safeLen: e.closureUses(x[i], inner, outer, vars)

proc findClosures(e: var Emitter; procs: seq[PSym]) =
  ## Each proc's nested procs, and the variables of its that they use. (One
  ## level of nesting, for now; not in a generator.)
  for p in procs:
    var defs: seq[PNode]
    routineDefs(p.ast[bodyPos], defs)
    for d in defs:
      if d.kind notin {nkProcDef, nkFuncDef, nkLambda, nkDo} or d[namePos].kind != nkSym:
        e.fail(d, "a nested " & $d.kind & " is not done yet")
      let n = d[namePos].sym
      if sfImportc in n.flags:
        e.addHeader(n)   # (C's function, declared where it is used: its header's)
        continue
      # (a proc in it, `isatty` in `readLine`'s `isatty`: one that uses
      # nothing of the procs around it is the outer proc's too, a plain
      # function; C's is declared by its header)
      proc deeper(e: var Emitter; of0, top: PSym) =
        var inner: seq[PNode]
        routineDefs(of0.ast[bodyPos], inner)
        for d2 in inner:
          if d2.kind notin {nkProcDef, nkFuncDef} or d2[namePos].kind != nkSym:
            e.fail(d2, "a closure in a closure is not done yet")
          let n2 = d2[namePos].sym
          if sfImportc in n2.flags:
            e.addHeader(n2)
            continue
          proc usesOuter(x: PNode): bool =
            if x == nil: return false
            if x.kind == nkSym and x.sym.kind in shareable and x.sym.owner != nil and
                x.sym.owner.id != n2.id and x.sym.owner.kind in routineKinds:
              return true
            for i in 0 ..< x.safeLen:
              if usesOuter(x[i]): return true
          if usesOuter(n2.ast[bodyPos]):
            e.fail(d2, "a closure in a closure is not done yet")
          e.nestedOf[n2.id] = top
          e.nested.mgetOrPut(top.id, @[]).add n2
          e.fallible.incl n2.id
          e.deeper(n2, top)
      e.deeper(n, p)
      e.nestedOf[n.id] = p
      e.nested.mgetOrPut(p.id, @[]).add n
      e.fallible.incl n.id
      var vars = e.envVars.getOrDefault(p.id)
      e.closureUses(n.ast[bodyPos], n.id, p.id, vars)
      if vars.len > 0: e.envVars[p.id] = vars
    if callsValue(p.ast[bodyPos]) and not noRaise(p): e.fallible.incl p.id
  for id, ns in e.nested:
    for n in ns:
      if callsValue(n.ast[bodyPos]): e.fallible.incl n.id

proc envStruct(e: var Emitter; p: PSym): string =
  "struct __ntc_env_" & e.procName(p)[8 .. ^1]

proc envNames(e: var Emitter; s: PSym) =
  ## Each shared variable's name in `s`: its env's field, the owner's name.
  if s.id in e.envVars:
    for v in e.envVars[s.id]:
      if v.id notin e.envField: e.envField[v.id] = e.localName(v)
      e.fn.names[v.id] = e.envField[v.id]
      e.fn.used.incl e.envField[v.id]
  elif s.id in e.nestedOf:
    for v in e.envVars.getOrDefault(e.nestedOf[s.id].id):
      e.fn.names[v.id] = e.envField[v.id]
      e.fn.used.incl e.envField[v.id]

proc envStart(e: var Emitter; s: PSym) =
  ## A proc's env, made as it starts, with its shared parameters.
  if s.id notin e.envVars: return
  let st = e.envStruct(s)
  var L = @[st & " {"]
  var objs, seqs: seq[string]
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
  ## the `#undef`s after the function).
  let owner = if s.id in e.envVars: s else: e.nestedOf.getOrDefault(s.id)
  if owner == nil or owner.id notin e.envVars: return ""
  let st = e.envStruct(owner)
  for v in e.envVars[owner.id]:
    let f = e.envField[v.id]
    result.add(if undo: "#undef " & f & "\n"
               else: "#define " & f & " (((" & st & " *)__NTC_BOX(__ntc_env)->data)->" & f & ")\n")

proc closureValue(e: var Emitter; s: PSym; n: PNode): string =
  ## A nested proc as a value: a closure of its function and the env.
  if s.id notin e.nestedOf: e.fail(n, "a closure that nimext did not find")
  let env = if e.fn.sym != nil and (e.fn.sym.id in e.envVars or e.fn.sym.id in e.nestedOf):
              "__ntc_env" else: "NULL"
  e.objTmp("__ntc_nclo_new((void *)" & e.procName(s) & ", " & env & ")", n)

proc procAsClosure(e: var Emitter; s: PSym; t: PType; n: PNode): string =
  ## A proc of no env (the module's, another's, a library's) where a closure
  ## is expected, `keep(xs, odd)`: a closure of a function of the closure's
  ## kind, which calls it (see `closureCall`: every closure may raise).
  let home = e.homeFile(s)
  let f = if home == e.ownFile or s.id in e.instanceIds: e.procName(s)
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
