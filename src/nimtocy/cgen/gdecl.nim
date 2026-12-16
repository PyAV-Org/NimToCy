## Functions, classes and the module. (Included by gen.nim.)

proc zeroOf(ty: Ty): string =
  case ty.kind
  of tObj, tPtr, tFunc, tNull: "NULL"
  of tStruct, tArray, tMemView: "{0}"
  else: "0"

proc constC(g: Gen; e: Expr): string =
  ## A constant, as `exceptval` gives one.
  case e.kind
  of ekInt: e.s
  of ekFloat: e.s
  of ekUnary: "(" & e.s & g.constC(e.a) & ")"
  of ekConst:
    if e.s == "True": "1" elif e.s == "False": "0" else: "NULL"
  else:
    if e.isCython("NULL"): return "NULL"
    let ent = g.entity(e)
    if ent != nil and ent.kind == enVar: return ent.c
    err(e, "not a constant C can return")

proc hasYield(body: seq[Stmt]): bool =
  var found = false
  let visitS1 = proc (s: Stmt) = discard
  let visitE1 = proc (e: Expr) =
    if e.kind in {ekYield, ekYieldFrom}: found = true
  walkStmts(body, visitS1, visitE1)
  found

proc newFuncInfo(g: Gen; node: Stmt; cls: ClassInfo = nil;
                 nested = false): FuncInfo =
  result = FuncInfo(node: node, name: node.name, cls: cls, nested: nested,
    kind: fkDef)
  let fi = result
  var excGiven = false
  var exc: ExcKind
  var excVal = ""
  for d in node.decorators:
    if d.isCython("cfunc"): fi.kind = fkCfunc
    elif d.isCython("ccall"): fi.kind = fkCcall
    elif d.isCython("inline"): fi.inline = true
    elif d.isCython("nogil"): fi.nogil = true
    elif d.kind == ekAttr and d.a.kind == ekName and d.a.s == "cython": discard
    elif d.kind == ekCall and d.a.kind == ekAttr and d.a.a.kind == ekName and
        d.a.a.s == "cython":
      case d.a.s
      of "exceptval":
        excGiven = true
        var check = false
        var hasCheck = false
        for i, n in d.names:
          if n == "check":
            hasCheck = true
            check = d.list2[i].kind == ekConst and d.list2[i].s == "True"
        if d.list.len == 0:
          exc = if hasCheck and not check: xNone else: xStar
        else:
          excVal = g.constC(d.list[0])
          exc = if check: xCheck else: xValue
      else: discard
    elif d.kind == ekName and d.s == "property" and cls != nil:
      fi.isProperty = true
    elif d.kind == ekAttr and d.s == "setter" and d.a.kind == ekName and
        cls != nil:
      fi.setterOf = d.a.s
    elif d.kind == ekName and d.s == "staticmethod" and cls != nil:
      fi.isStatic = true
    elif d.kind == ekName and d.s == "classmethod" and cls != nil:
      fi.isClassMethod = true
    else: fi.others.add d
  if cls != nil and fi.name == "__class_getitem__": fi.isClassMethod = true
  if cls != nil and fi.others.len > 0:
    err(node, "a decorator on a method of an extension type")
  let a = node.args
  var idx = 0
  for (list, kind) in [(a.posonly, 0), (a.args, 1), (a.kwonly, 2)]:
    for p in list:
      var ty = g.annTy(p.annotation)
      var p2 = PInfo(name: p.name, default: p.default, kind: kind,
        annotated: ty != nil)
      p2.orNone = (ty != nil and ty.orNone) or (p.default != nil and
        p.default.kind == ekConst and p.default.s == "None")
      if ty == nil: ty = objTy
      if idx == 0 and cls != nil and not fi.isStatic:
        ty = if fi.isClassMethod: objTy else: cls.ty
      p2.ty = ty
      fi.params.add p2
      inc idx
  if a.vararg != nil: fi.vararg = a.vararg.name
  if a.kwarg != nil: fi.kwarg = a.kwarg.name
  fi.isGen = hasYield(node.body)
  var ret = g.annTy(node.returns)
  if node.returns != nil and node.returns.kind == ekConst and
      node.returns.s == "None" and fi.kind != fkDef:
    ret = voidTy
  if ret == nil or fi.isGen: ret = objTy
  if fi.kind == fkDef and ret.isObj: ret = objTy
  # how C calls it: as its .pxd says, where that declares it
  var declared: Ty
  if cls != nil:
    if fi.kind != fkDef and fi.name in cls.cmethods:
      declared = cls.cmethods[fi.name].ty
  elif not nested and fi.kind != fkDef:
    let ent = g.m.ents.getOrDefault(fi.name)
    if ent != nil and ent.kind == enFunc and ent.home == g.m.name:
      declared = ent.ty
      fi.ent = ent
  if declared != nil:
    if declared.params.len != fi.params.len:
      err(node, "`" & fi.name & "` takes " & $fi.params.len &
        " parameters, but its .pxd declares " & $declared.params.len)
    fi.ty = declared
    for i in 0 ..< fi.params.len:
      if not (i == 0 and cls != nil):
        # (the .py may know more of an object than the .pxd says)
        if not (fi.params[i].ty.isObj and declared.params[i].ty.isObj and
            declared.params[i].ty.isGeneric):
          fi.params[i].ty = declared.params[i].ty
  else:
    let ty = Ty(kind: tFunc, base: ret, nogil: fi.nogil)
    for p in fi.params:
      ty.params.add FParam(name: p.name, ty: p.ty,
        hasDefault: p.default != nil and fi.kind != fkDef)
      if p.default != nil and fi.kind != fkDef: inc ty.nopt
    if excGiven and not ret.isObj: (ty.exc, ty.excVal) = (exc, excVal)
    else: (ty.exc, ty.excVal) = defaultExc(ret)
    ty.cpdef = fi.kind == fkCcall and cls != nil
    fi.ty = ty
  inc g.counter
  if cls != nil:
    fi.qual = cls.name & "." & fi.name
    let stem = cls.mang & "_" & fi.name & (if fi.setterOf.len > 0: "__set" else: "")
    fi.cbody = "__ntc_m_" & stem
    fi.cwrap = "__ntc_w_" & stem
  elif nested:
    fi.qual = fi.name
    fi.cbody = "__ntc_fn" & $g.counter & "_" & mangle(fi.name)
    fi.cwrap = "__ntc_w" & $g.counter & "_" & mangle(fi.name)
  else:
    fi.qual = fi.name
    fi.cbody = "__ntc_f_" & g.m.mang & "_" & fi.name
    fi.cwrap = "__ntc_w_" & g.m.mang & "_" & fi.name

proc dfltVar(fi: FuncInfo; i: int): string =
  "__ntc_df" & fi.cwrap[7 .. ^1] & "_" & $i

proc bodySig(g: Gen; fi: FuncInfo): string =
  ## The C declaration of a function's body.
  var ps: seq[string]
  if fi.nested and fi.captures.len > 0 and not fi.name.startsWith("<genexpr"):
    ps.add "void *__ntc_clo"
  for i, p in fi.params: ps.add cDecl(p.ty, "p_" & p.name)
  if fi.vararg.len > 0: ps.add "PyObject *p_" & fi.vararg
  if fi.kwarg.len > 0: ps.add "PyObject *p_" & fi.kwarg
  if fi.kind != fkDef and fi.ty.nopt > 0: ps.add "unsigned int __ntc_opt"
  if fi.ty.cpdef: ps.add "int __ntc_skip"
  if ps.len == 0: ps.add "void"
  "static " & cDecl(fi.ty.base, fi.cbody & "(" & ps.join(", ") & ")")

proc finish(g: Gen; fn: Fn; sig: string; pre, post: seq[string]) =
  ## Writes a function out: its variables, its body, and how it ends.
  var lines = @[sig & " {", "  int __ntc_ln = 0;"]
  if fn.ret.kind != tVoid:
    lines.add "  " & cDecl(fn.ret, "__ntc_r") & " = " & zeroOf(fn.ret) & ";"
  for d in fn.decls: lines.add "  " & d
  lines.add pre
  lines.add fn.body
  lines.add "  __ntc_Lret:;"
  if fn.ret.isObj: lines.add "  if (!__ntc_r) __ntc_r = Py_NewRef(Py_None);"
  lines.add "  goto __ntc_Lout;"
  lines.add "  __ntc_Lerr:;"
  if fn.nogilFn:
    lines.add "  { PyGILState_STATE __ntc_gs = PyGILState_Ensure();"
  if fn.exc == xNone and not fn.ret.isObj:
    lines.add "  __ntc_unraisable(" & cstr(fn.qual) & ");"
  else:
    lines.add "  __ntc_traceback(" & cstr(fn.qual) & ", __ntc_ln);"
  if fn.nogilFn: lines.add "  PyGILState_Release(__ntc_gs); }"
  if fn.ret.isObj: lines.add "  __NTC_CLEAR(__ntc_r);"
  elif fn.exc in {xValue, xCheck}: lines.add "  __ntc_r = " & fn.excVal & ";"
  lines.add "  __ntc_Lout:;"
  for t in fn.objTmps: lines.add "  Py_XDECREF(" & t & ");"
  for l in fn.order:
    if l.borrowed: discard
    elif l.ty.isObj: lines.add "  Py_XDECREF(" & l.c & ");"
    elif l.ty.kind == tMemView: lines.add "  __ntc_mv_release(&" & l.c & ");"
  lines.add post
  lines.add (if fn.ret.kind == tVoid: "  return;" else: "  return __ntc_r;")
  lines.add "}"
  g.protos.add sig & ";"
  g.top.add lines.join("\n")

proc declareLocals(g: Gen) =
  for l in g.fn.order:
    if l.c.len > 0: continue
    let cn = "v_" & l.name
    l.c = g.slot(cDecl(l.ty, cn), cn, zeroOf(l.ty))

proc boundNames(node: Stmt): HashSet[string]

proc nonlocalsOf(node: Stmt): HashSet[string] =
  ## The names that the functions nested in `node` declare `nonlocal`, and
  ## those that nested code (a lambda's too) reads and `node` binds more
  ## than once: each is a cell, which nested code sees as it is when it
  ## runs, not as it was when it was made.
  var acc, used: HashSet[string]
  var binds: CountTable[string]
  let a = node.args
  for p in a.posonly & a.args & a.kwonly: binds.inc p.name
  proc tgt(e: Expr) =
    var names: seq[string]
    targetNames(e, names)
    for n in names: binds.inc n
  let none = proc (e: Expr) = discard
  let inner = proc (t: Stmt) =
    if t.kind == skNonlocal:
      for n in t.names: acc.incl n
  let outer = proc (s: Stmt) =
    case s.kind
    of skFuncDef:
      walkStmts(s.body, inner, none)
      used.incl usedNames(s.body) - boundNames(s)
    of skAssign:
      for t in s.targets: tgt(t)
    of skAnnAssign:
      if s.value != nil: tgt(s.target)
    of skAugAssign, skFor: tgt(s.target)
    else: discard
  let exprs = proc (e: Expr) =
    if e.kind == ekLambda:
      var own: HashSet[string]
      for p in e.args.posonly & e.args.args & e.args.kwonly: own.incl p.name
      used.incl usedNames(@[], e.a) - own
    elif e.kind == ekNamedExpr: binds.inc e.a.s
  walkStmts(node.body, outer, exprs)
  for n in used:
    if binds.getOrDefault(n) > 1: acc.incl n
  acc

proc genFunction(g: Gen; fi: FuncInfo) =
  let outer = g.fn
  let fn = Fn(kind: scFunc, info: fi, qual: fi.qual, ret: fi.ty.base,
    exc: fi.ty.exc, excVal: fi.ty.excVal, cls: fi.cls, parent: outer,
    isGen: fi.isGen, nogilFn: fi.nogil,
    pyclassVar: fi.pyclass, errLabel: "__ntc_Lerr", ind: 1)
  g.fn = fn
  for cap in fi.captures:
    if fi.params.anyIt(it.name == cap.name): continue
    let l = g.addLocal(cap.name, cap.ty, true)
    l.nullable = cap.ty.isObj
  for i, p in fi.params:
    let l = g.addLocal(p.name, p.ty, true)
    l.isParam = true
    l.nullable = fi.name.startsWith("<genexpr") and p.ty.isObj and i > 0
  if fi.vararg.len > 0: g.addLocal(fi.vararg, tupleTy, true).isParam = true
  if fi.kwarg.len > 0: g.addLocal(fi.kwarg, dictTy, true).isParam = true
  if fi.params.len > 0 and (fi.cls != nil or fi.pyclass.len > 0) and
      not fi.isStatic and not fi.isClassMethod:
    fn.selfName = fi.params[0].name
  g.collectLocals(fi.node.body)
  # A variable that a nested function declares `nonlocal` is shared with
  # it, as Python's (and Nim's closure's) is: it is kept in a box, its cell.
  for name in nonlocalsOf(fi.node):
    if name notin fn.locals: continue
    if fi.isGen: err(fi.node, "a generator's variable that a nested function sets")
    let l = fn.locals[name]
    let st = "struct __ntc_cell_" & fi.cbody & "_" & name
    var lines = @[st & " { " & cDecl(l.ty, "v") & "; };"]
    if l.ty.isObj:
      lines.add "static int __ntc_ct_" & st[7 .. ^1] & "(void *f, visitproc visit, void *arg) { Py_VISIT(((" &
        st & " *)f)->v); return 0; }"
      lines.add "static void __ntc_cc_" & st[7 .. ^1] & "(void *f) { Py_CLEAR(((" & st & " *)f)->v); }"
    g.protos.add lines.join("\n")
    fn.cells[name] = st
    fn.decls.add "PyObject *__ntc_cl_" & name & " = NULL;"
    fn.objTmps.add "__ntc_cl_" & name
    l.c = "(((" & st & " *)__NTC_BOX(__ntc_cl_" & name & ")->data)->v)"
  for name, st in fi.cells:
    # (one of the enclosing function's, which this one gets as its box)
    let l = fn.locals[name]
    l.c = "(((" & st & " *)__NTC_BOX(((struct __ntc_clo_" & fi.cbody &
      " *)__ntc_clo)->" & name & ")->data)->v)"
  # As Cython has it: an argument is the caller's reference, unless the
  # function gives the name something else to hold. (What runs when an
  # object is freed is handed one that cannot be kept at all.)
  if not fi.isGen:
    for i, p in fi.params:
      let l = fn.locals[p.name]
      if l.isParam and l.ty.isObj and not l.rebound and
          not (fi.kind != fkDef and p.default != nil and fi.ty.nopt > 0):
        l.borrowed = true
    # A C value's parameter is the function's own copy already, which the
    # body uses as Cython's does. (A copy of it would not always compile:
    # on x86-64 a `va_list` is an array, which C cannot assign.)
    for p in fi.params:
      let l = fn.locals[p.name]
      if not l.ty.isObj and l.ty.kind != tMemView and p.name notin fn.cells:
        l.c = "p_" & p.name
  # (a cell's value is its box's to release)
  for name in fn.cells.keys: fn.locals[name].borrowed = true
  for name in fi.cells.keys: fn.locals[name].borrowed = true
  g.declareLocals()
  # A str (a local typed `str`, or not typed) that the function builds
  # with `+=` keeps the pieces in a list, joined when it is next read: a
  # str is never resized in place here, and each `+=` would copy it all.
  if not fi.isGen:
    for l in fn.order:
      if l.isParam or l.ty == nil or l.ty.kind != tObj or
          l.ty.builtin notin ["str", ""] or fi.captures.anyIt(it.name == l.name) or
          not appended(fi.node.body, l.name):
        continue
      let parts = "__ntc_sb_" & l.name
      fn.decls.add "PyObject *" & parts & " = NULL;"
      fn.objTmps.add parts
      fn.builders[l.name] = parts
  # what the function starts with
  var pre: seq[string]
  var optIndex = 0
  let body0 = fn.body.len
  for name, st in fn.cells:
    let ty = fn.locals[name].ty
    g.ln "__ntc_cl_" & name & " = __ntc_box_new(sizeof(" & st & "), " &
      (if ty.isObj: "__ntc_ct_" & st[7 .. ^1] & ", __ntc_cc_" & st[7 .. ^1] else: "NULL, NULL") & ");"
    g.chk("!__ntc_cl_" & name, fi.node.line)
  for i, p in fi.params:
    let l = fn.locals[p.name]
    let take = if l.c == "p_" & p.name: ""
               elif p.name in fn.cells:
                 l.c & " = " & (if p.ty.isObj: "Py_XNewRef(p_" & p.name & ")" else: "p_" & p.name) & ";"
               elif l.borrowed: l.c & " = p_" & p.name & ";"
               elif p.ty.isObj: l.c & " = Py_XNewRef(p_" & p.name & ");"
               elif p.ty.kind == tMemView:
                 "__ntc_mv_assign(&" & l.c & ", &p_" & p.name & ");"
               else: l.c & " = p_" & p.name & ";"
    if fi.kind != fkDef and p.default != nil and fi.ty.nopt > 0:
      if take.len > 0:
        g.open "if (__ntc_opt & " & $(1 shl optIndex) & "U) {"
        g.ln take
        g.close()
        g.open "else {"
      else: g.open "if (!(__ntc_opt & " & $(1 shl optIndex) & "U)) {"
      g.assignTo(mkName(p.name, fi.node.line), g.expr(p.default, p.ty),
        fi.node.line)
      g.flush()
      g.close()
      inc optIndex
    elif take.len > 0: g.ln take
  for extra in [fi.vararg, fi.kwarg]:
    if extra.len > 0:
      g.ln fn.locals[extra].c & " = Py_NewRef(p_" & extra & ");"
  if fi.captures.len > 0 and not fi.name.startsWith("<genexpr"):
    for cap in fi.captures:
      if cap.name in fi.cells: continue   # (the box's, the enclosing function's)
      let l = fn.locals[cap.name]
      let src = "((struct __ntc_clo_" & fi.cbody & " *)__ntc_clo)->" & cap.name
      g.ln l.c & " = " & (if cap.ty.isObj: "Py_XNewRef(" & src & ")" else: src) & ";"
  for l in fn.order:
    if l.ty.isObj and l.declared and not l.isParam and not l.nullable and
        not fi.captures.anyIt(it.name == l.name) and l.name notin fn.cells:
      g.ln l.c & " = Py_NewRef(Py_None);"
  if fi.ty.cpdef and fi.cls != nil and not fi.cls.final:
    # a Python subclass may have a method of its own by this name
    let self = fn.locals[fi.params[0].name].c
    # (an instance of the class itself, the usual one, is told at once)
    g.open "if (!__ntc_skip && __ntc_unlikely(Py_TYPE(" & self & ") != (PyTypeObject *)" &
      tyVar(fi.cls) & ")) {"
    let ov = g.newTmp(objTy)
    g.ln ov & " = __ntc_override(" & self & ", (PyObject *)" & tyVar(fi.cls) &
      ", " & g.name(fi.name) & ", (PyCFunction)(void (*)(void))" & fi.cwrap & ");"
    g.open "if (" & ov & ") {"
    var vals: seq[Val]
    for p in fi.params[1 .. ^1]:
      vals.add g.toObj(Val(c: fn.locals[p.name].c, ty: p.ty), fi.node.line)
    let res = g.newTmp(objTy)
    g.ln "{ PyObject *__ntc_a[" & $max(vals.len, 1) & "] = {" &
      (if vals.len > 0: vals.mapIt(it.c).join(", ") else: "NULL") & "}; " & res &
      " = PyObject_Vectorcall(" & ov & ", __ntc_a, " & $vals.len & ", NULL); }"
    g.ln "Py_DECREF(" & ov & "); " & ov & " = NULL;"
    g.chk("!" & res, fi.node.line)
    for i in countdown(vals.high, 0): g.release(vals[i])
    if fn.ret.kind != tVoid:
      let rv = g.coerce(Val(c: res, ty: objTy, tmp: res, owned: true), fn.ret,
        fi.node.line)
      if fn.ret.isObj: g.storeObj("__ntc_r", rv)
      else:
        g.ln "__ntc_r = " & rv.c & ";"
        g.release(rv)
    else: g.release(Val(c: res, ty: objTy, tmp: res, owned: true))
    g.ln "goto __ntc_Lret;"
    g.close()
    g.ln "else if (PyErr_Occurred()) " & g.fail(fi.node.line)
    g.freeTmp(ov, objTy)
    g.close()
  let prologue = fn.body[body0 .. ^1]
  fn.body.setLen body0
  g.stmts(fi.node.body)
  let sig = g.bodySig(fi)
  if not fi.isGen:
    fn.body = prologue & fn.body
    g.finish(fn, sig, pre, @[])
    g.fn = outer
    return
  # A generator: its variables live in a frame, which the function makes;
  # the body runs when the generator is asked for a value.
  let fr = "struct __ntc_fr_" & fi.cbody
  var lines = @[fr & " {", "  int __ntc_state;", "  PyObject *__ntc_ret;"]
  for d in fn.decls: lines.add "  " & d
  lines.add "};"
  var objs = fn.objTmps
  for l in fn.order:
    if l.ty.isObj: objs.add l.c
  lines.add "static int __ntc_tr_" & fi.cbody & "(void *__ntc_f, visitproc visit, void *arg) {"
  lines.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  for o in objs: lines.add "  Py_VISIT(" & o & ");"
  lines.add "  return 0;\n}"
  lines.add "static void __ntc_cl_" & fi.cbody & "(void *__ntc_f) {"
  lines.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  for o in objs: lines.add "  Py_CLEAR(" & o & ");"
  lines.add "  Py_CLEAR(__ntc_F->__ntc_ret);"
  for l in fn.order:
    if l.ty.kind == tMemView: lines.add "  __ntc_mv_release(&" & l.c & ");"
  lines.add "}"
  lines.add "static PyObject *__ntc_rs_" & fi.cbody & "(void *__ntc_f, PyObject *__ntc_sent) {"
  lines.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  lines.add "  int __ntc_ln = " & $fi.node.line & ";"
  lines.add "  switch (__ntc_F->__ntc_state) {"
  lines.add "    case 0: break;"
  for i in 1 .. fn.resumes:
    lines.add "    case " & $i & ": goto __ntc_R" & $i & ";"
  lines.add "    default: return NULL;"
  lines.add "  }"
  lines.add "  if (!__ntc_sent) goto __ntc_Lerr;"
  lines.add fn.body
  lines.add "  __ntc_Lret:;"
  lines.add "  __ntc_F->__ntc_state = -1;"
  lines.add "  if (__ntc_F->__ntc_ret) __ntc_stop(__ntc_F->__ntc_ret);"
  lines.add "  return NULL;"
  lines.add "  __ntc_Lerr:;"
  lines.add "  __ntc_F->__ntc_state = -1;"
  lines.add "  __ntc_gen_error();"
  lines.add "  __ntc_traceback(" & cstr(fi.qual) & ", __ntc_ln);"
  lines.add "  return NULL;"
  lines.add "}"
  lines.add sig & " {"
  lines.add "  " & fr & " *__ntc_F = (" & fr & " *)PyMem_Calloc(1, sizeof(" & fr & "));"
  lines.add "  if (!__ntc_F) return PyErr_NoMemory();"
  lines.add prologue
  lines.add "  return __ntc_gen_new(__ntc_rs_" & fi.cbody & ", __ntc_F, __ntc_tr_" &
    fi.cbody & ", __ntc_cl_" & fi.cbody & ", " & g.name(fi.name) & ", " &
    g.konst('s', fi.qual) & ");"
  lines.add "}"
  g.protos.add sig & ";"
  g.top.add lines.join("\n")
  g.fn = outer

proc genWrapper(g: Gen; fi: FuncInfo) =
  ## What Python calls: takes the arguments apart, converts each to its
  ## parameter's type, and gives the result back as an object.
  let outer = g.fn
  let fn = Fn(kind: scFunc, qual: fi.qual, ret: objTy, exc: xObject,
    errLabel: "__ntc_Lerr", ind: 1)
  g.fn = fn
  let line = fi.node.line
  let skipSelf = fi.cls != nil and not fi.isStatic
  let first = if skipSelf: 1 else: 0
  var names: seq[string]
  var required = ""
  var nposonly, npos, nkwonly = 0
  for p in fi.params[first .. ^1]:
    names.add "&" & g.name(p.name)
    required.add (if p.default == nil: '1' else: '0')
    if p.kind == 0: inc nposonly
    if p.kind <= 1: inc npos else: inc nkwonly
  let n = names.len
  let namesVar = "__ntc_an" & fi.cwrap[7 .. ^1]
  g.protos.add "static PyObject **const " & namesVar & "[] = {" &
    (if n > 0: names.join(", ") else: "NULL") & "};"
  var pre = @["  PyObject *__ntc_a[" & $max(n, 1) & "];",
    "  PyObject *__ntc_va = NULL, *__ntc_vk = NULL;"]
  let parse = "__ntc_parse(" & cstr(fi.name) & ", __ntc_args, __ntc_nargs, " &
    "__ntc_kwnames, " & namesVar & ", " & $nposonly & ", " & $npos & ", " &
    $nkwonly & ", " & cstr(required) & ", __ntc_a, " &
    (if fi.vararg.len > 0: "&__ntc_va" else: "NULL") & ", " &
    (if fi.kwarg.len > 0: "&__ntc_vk" else: "NULL") & ") < 0"
  if n == 0 and fi.vararg.len == 0 and fi.kwarg.len == 0:
    # nothing to take: parsed only to say what was given too many
    g.chk("(__ntc_kwnames || __ntc_nargs != 0) && " & parse, line)
  elif n > 0 and nkwonly == 0 and fi.vararg.len == 0 and fi.kwarg.len == 0:
    # the usual call, every argument by position: no parsing
    var copies: seq[string]
    for i in 0 ..< n: copies.add "__ntc_a[" & $i & "] = __ntc_args[" & $i & "];"
    g.ln "if (__ntc_likely(!__ntc_kwnames && __ntc_nargs == " & $n & ")) { " &
      copies.join(" ") & " }"
    g.ln "else if (__ntc_unlikely(" & parse & ")) " & g.fail(line)
  else:
    g.chk(parse, line)
  var args: seq[string]
  if fi.nested and fi.captures.len > 0: args.add "__NTC_CLOSURE(__ntc_self)"
  if skipSelf: args.add "__ntc_self"
  var held: seq[Val]
  for i, p in fi.params[first .. ^1]:
    let given = "__ntc_a[" & $i & "]"
    let dflt = dfltVar(fi, i)
    if p.default != nil:
      g.protos.add "static " & cDecl(p.ty, dflt) & ";"
    if p.ty.isObj and p.ty.items.len > 0:
      # a ctuple: its items converted, as Cython converts them
      let t = g.newTmp(objTy)
      if p.default != nil: g.open "if (" & given & ") {"
      let v = g.coerce(Val(c: given, ty: objTy), p.ty, line)
      g.move(v, t)
      if p.default != nil:
        g.close()
        g.ln "else " & t & " = Py_NewRef(" & dflt & ");"
      args.add t
    elif p.ty.isObj:
      if not p.ty.isGeneric:
        g.ln "if (" & (if p.default != nil: given & " && " else: "") &
          "__ntc_unlikely(__ntc_argtest(" & given & ", " & g.typeObj(p.ty) &
          ", " & $int(p.orNone) & ", " & cstr(p.name) & ") < 0)) " & g.fail(line)
      args.add (if p.default != nil: "(" & given & " ? " & given & " : " &
        dflt & ")" else: given)
    else:
      let t = g.newTmp(p.ty)
      if p.default != nil: g.open "if (" & given & ") {"
      let v = g.coerce(Val(c: given, ty: objTy), p.ty, line)
      g.ln t & " = " & v.c & ";"
      if v.tmp.len > 0 and v.tmp != t: g.freeTmp(v.tmp, p.ty)
      if p.default != nil:
        g.close()
        g.ln "else " & t & " = " & dflt & ";"
      held.add Val(c: t, ty: p.ty, tmp: t)
      args.add t
  if fi.vararg.len > 0: args.add "__ntc_va"
  if fi.kwarg.len > 0: args.add "__ntc_vk"
  if fi.kind != fkDef and fi.ty.nopt > 0: args.add "0xffffffffU"
  if fi.ty.cpdef: args.add "1"
  let rv = g.cCallResult(fi.cbody & "(" & args.join(", ") & ")", fi.ty, @[],
    line)
  if rv.ty.kind == tVoid: g.ln "__ntc_r = Py_NewRef(Py_None);"
  else:
    let o = g.toObj(rv, line)
    g.storeObj("__ntc_r", o)
  g.flush()
  let sig = "static PyObject *" & fi.cwrap & "(PyObject *__ntc_self, " &
    "PyObject *const *__ntc_args, Py_ssize_t __ntc_nargs, PyObject *__ntc_kwnames)"
  g.finish(fn, sig, pre, @["  Py_XDECREF(__ntc_va);", "  Py_XDECREF(__ntc_vk);"])
  g.fn = outer

proc evalDefaults(g: Gen; fi: FuncInfo) =
  ## Python works a default out once, when the `def` runs.
  if fi.kind == fkCfunc: return
  let first = if fi.cls != nil and not fi.isStatic: 1 else: 0
  for i, p in fi.params[first .. ^1]:
    if p.default == nil: continue
    g.store(dfltVar(fi, i), p.ty, g.expr(p.default, p.ty), fi.node.line)
    g.flush()

proc docOf(body: seq[Stmt]): string =
  if body.len > 0 and body[0].kind == skExpr and body[0].value.kind == ekStr:
    return body[0].value.s
  ""

proc boundNames(node: Stmt): HashSet[string] =
  ## The names a function binds itself: not its enclosing function's.
  var acc: HashSet[string]
  let a = node.args
  for p in a.posonly & a.args & a.kwonly: acc.incl p.name
  if a.vararg != nil: acc.incl a.vararg.name
  if a.kwarg != nil: acc.incl a.kwarg.name
  proc tgt(e: Expr) =
    var names: seq[string]
    targetNames(e, names)
    for n in names: acc.incl n
  let visitS2 = proc (s: Stmt) =
    case s.kind
    of skAssign:
      for t in s.targets: tgt(t)
    of skAnnAssign, skAugAssign, skFor: tgt(s.target)
    of skWith:
      for it in s.items:
        if it.vars != nil: tgt(it.vars)
    of skTry:
      for h in s.handlers:
        if h.name.len > 0: acc.incl h.name
    of skImport, skImportFrom:
      for al in s.aliases:
        acc.incl (if al.asname.len > 0: al.asname else: al.name.split('.')[0])
    of skFuncDef, skClassDef: acc.incl s.name
    else: discard
  let visitE2 = proc (e: Expr) =
    if e.kind == ekNamedExpr: acc.incl e.a.s
  walkStmts(node.body, visitS2, visitE2)
  # (a `nonlocal` name is the enclosing function's)
  var shared: HashSet[string]
  let visitN = proc (s: Stmt) =
    if s.kind == skNonlocal:
      for n in s.names: shared.incl n
  let none = proc (e: Expr) = discard
  walkStmts(node.body, visitN, none)
  acc - shared


proc captured(g: Gen; used, bound: HashSet[string]): seq[Local] =
  ## The enclosing function's variables that nested code reads: it gets
  ## their values as they are when it is made.
  if g.fn.kind != scFunc: return
  for l in g.fn.order:
    if l.name in used and l.name notin bound and l.name notin g.fn.globals and
        g.fn.locals.getOrDefault(l.name) == l:
      result.add l

proc genExp(g: Gen; e: Expr): Val =
  ## `(f(x) for x in xs)`: a generator function, called on the spot with
  ## its first iterable and the variables it reads.
  var bound: HashSet[string]
  for gen in e.gens:
    var names: seq[string]
    targetNames(gen.target, names)
    for n in names: bound.incl n
  var inner = @[Stmt(kind: skExpr, line: e.line,
    value: Expr(kind: ekYield, a: e.a, line: e.line))]
  for i in countdown(e.gens.high, 0):
    let gen = e.gens[i]
    for c in countdown(gen.ifs.high, 0):
      inner = @[Stmt(kind: skIf, test: gen.ifs[c], body: inner, line: e.line)]
    inner = @[Stmt(kind: skFor, target: gen.target, line: e.line, body: inner,
      iter: (if i == 0: mkName("__ntc_it0", e.line) else: gen.iter))]
  inc g.counter
  let node = Stmt(kind: skFuncDef, name: "<genexpr>", line: e.line, body: inner,
    args: Arguments())
  var used = usedNames(inner)
  let caps = g.captured(used, bound)
  let fi = FuncInfo(node: node, name: "<genexpr>", qual: "<genexpr>",
    kind: fkDef, nested: true, isGen: true,
    cbody: "__ntc_ge" & $g.counter, cwrap: "__ntc_wge" & $g.counter)
  fi.params.add PInfo(name: "__ntc_it0", ty: objTy, kind: 1)
  for l in caps: fi.params.add PInfo(name: l.name, ty: l.ty, kind: 1)
  fi.ty = Ty(kind: tFunc, base: objTy, exc: xObject, excVal: "NULL")
  for p in fi.params: fi.ty.params.add FParam(name: p.name, ty: p.ty)
  if g.fn.kind == scFunc:
    fi.cls = g.fn.cls
    fi.pyclass = g.fn.pyclassVar
  if not g.fn.dry: g.genFunction(fi)
  let src = g.toObj(g.expr(e.gens[0].iter), e.line)
  let it = g.objTmp("PyObject_GetIter(" & src.c & ")", e.line)
  g.release(src)
  var args = @[it.c]
  for l in caps: args.add l.c
  result = g.objTmp(fi.cbody & "(" & args.join(", ") & ")", e.line)
  g.release(it)

proc makeFunction(g: Gen; node: Stmt; lambda: Expr = nil): Val =
  ## A `def` (or a lambda) where it stands: compiles it, and makes its
  ## function object. A C function has no object: "" then.
  if lambda != nil and lambda.kind == ekGenExp: return g.genExp(lambda)
  var node = node
  if lambda != nil:
    node = Stmt(kind: skFuncDef, name: "<lambda>", line: lambda.line,
      args: lambda.args,
      body: @[Stmt(kind: skReturn, value: lambda.a, line: lambda.line)])
  if g.fn.dry: return Val(c: "Py_None", ty: objTy)
  var fi: FuncInfo
  if g.fn.kind == scModule and node.name in g.funcs and
      g.funcs[node.name].node == node:
    fi = g.funcs[node.name]
  else:
    fi = g.newFuncInfo(node, nested = true)
    if g.fn.kind == scClass:
      fi.pyclass = g.fn.pyclassVar
      fi.qual = g.fn.qual & "." & fi.name
    elif g.fn.kind == scFunc:
      fi.qual = g.fn.qual & ".<locals>." & fi.name
      fi.cls = g.fn.cls
      fi.pyclass = g.fn.pyclassVar
      fi.captures = g.captured(usedNames(node.body), boundNames(node))
      for c in fi.captures:
        if c.name in g.fn.cells: fi.cells[c.name] = g.fn.cells[c.name]
    fi.cls = nil
    if fi.kind != fkDef: err(node, "a C function inside a function or class")
  g.genFunction(fi)
  if fi.kind == fkCfunc: return Val(c: "", ty: voidTy)
  g.genWrapper(fi)
  g.evalDefaults(fi)
  var clo = Val(c: "NULL", ty: objTy)
  if fi.captures.len > 0:
    let st = "struct __ntc_clo_" & fi.cbody
    var lines = @[st & " {"]
    # (a cell's is its box)
    for c in fi.captures:
      lines.add "  " & (if c.name in fi.cells: "PyObject *" & c.name else: cDecl(c.ty, c.name)) & ";"
    lines.add "};"
    lines.add "static int __ntc_ct_" & fi.cbody & "(void *__ntc_f, visitproc visit, void *arg) {"
    for c in fi.captures:
      if c.ty.isObj or c.name in fi.cells:
        lines.add "  Py_VISIT(((" & st & " *)__ntc_f)->" & c.name & ");"
    lines.add "  return 0;\n}"
    lines.add "static void __ntc_cc_" & fi.cbody & "(void *__ntc_f) {"
    for c in fi.captures:
      if c.ty.isObj or c.name in fi.cells:
        lines.add "  Py_CLEAR(((" & st & " *)__ntc_f)->" & c.name & ");"
    lines.add "}"
    g.protos.add lines.join("\n")
    clo = g.objTmp("__ntc_box_new(sizeof(" & st & "), __ntc_ct_" & fi.cbody &
      ", __ntc_cc_" & fi.cbody & ")", node.line)
    for c in fi.captures:
      let dst = "((" & st & " *)__NTC_BOX(" & clo.c & ")->data)->" & c.name
      if c.name in fi.cells:
        g.ln dst & " = Py_NewRef(__ntc_cl_" & c.name & ");"
      elif c.ty.kind == tArray:
        g.ln "memcpy(" & dst & ", " & c.c & ", sizeof(" & dst & "));"
      else:
        g.ln dst & " = " & (if c.ty.isObj: "Py_XNewRef(" & c.c & ")" else: c.c) & ";"
  let doc = docOf(node.body)
  var f = g.objTmp("__ntc_func_new(" & fi.cwrap & ", " & g.name(fi.name) & ", " &
    g.konst('s', fi.qual) & ", " & (if doc.len > 0: g.konst('s', doc) else: "NULL") &
    ", " & clo.c & ")", node.line)
  if fi.captures.anyIt(it.name == fi.name):
    # it calls itself: by the name it is about to be given
    let st = "struct __ntc_clo_" & fi.cbody
    g.ln "__NTC_SET(((" & st & " *)__NTC_BOX(" & clo.c & ")->data)->" & fi.name &
      ", Py_NewRef(" & f.c & "));"
  g.release(clo)
  var others = fi.others
  if g.fn.kind == scClass and fi.name in ["__init_subclass__", "__class_getitem__"] and
      not others.anyIt(it.kind == ekName and it.s == "classmethod"):
    # (class methods without a word, as Python makes them of a Python
    # function alone)
    others.insert(mkName("classmethod", node.line), 0)
  for i in countdown(others.high, 0):
    let d = g.toObj(g.expr(others[i]), node.line)
    let r = g.objTmp("__ntc_call1(" & d.c & ", " & f.c & ")", node.line)
    g.release(d)
    g.release(f)
    f = r
  f

# ---------------------------------------------------------------------------
# plain classes

proc classDef(g: Gen; s: Stmt) =
  if s.decorators.anyIt(it.isCython("cclass")):
    if g.fn.kind != scModule: err(s, "an extension type inside a function")
    # (the type is made when the module starts; what is left to do where
    # the class stands is what Python does there: its methods' defaults)
    let cls = g.m.ents[s.name].cls
    for name in cls.pyNames:
      let fi = g.methods[cls.name & "." & name]
      g.evalDefaults(fi)
    return
  let at = s.line
  inc g.counter
  let clsVar = "__ntc_pc" & $g.counter & "_" & mangle(s.name)
  g.protos.add "static PyObject *" & clsVar & ";"
  let bases = g.display(Expr(kind: ekTuple, list: s.bases, line: at))
  var kw = Val(c: "NULL", ty: objTy)
  if s.keywords.len > 0:
    kw = g.objTmp("PyDict_New()", at)
    for i, k in s.keywords:
      let v = g.toObj(g.expr(s.kwvalues[i]), at)
      g.chk("PyDict_SetItem(" & kw.c & ", " & g.name(k) & ", " & v.c & ") < 0", at)
      g.release(v)
  let qual = if g.fn.kind == scModule: s.name else: g.fn.qual & "." & s.name
  var parts: seq[string]
  for stem in ["meta", "ns", "res", "kw"]:
    let t = g.newTmp(objTy)
    parts.add t
  g.chk("__ntc_class_prepare(" & g.name(s.name) & ", " & g.konst('s', qual) &
    ", " & bases.c & ", " & kw.c & ", &" & parts[0] & ", &" & parts[1] & ", &" &
    parts[2] & ", &" & parts[3] & ") < 0", at)
  g.release(kw)
  g.release(bases)
  let doc = docOf(s.body)
  if doc.len > 0:
    g.chk("PyObject_SetItem(" & parts[1] & ", " & g.name("__doc__") & ", " &
      g.konst('s', doc) & ") < 0", at)
  let saved = (g.fn.kind, g.fn.ns, g.fn.qual, g.fn.pyclassVar)
  g.fn.kind = scClass
  g.fn.ns = parts[1]
  g.fn.qual = qual
  g.fn.pyclassVar = clsVar
  g.stmts(s.body)
  (g.fn.kind, g.fn.ns, g.fn.qual, g.fn.pyclassVar) = saved
  var cls = g.objTmp("__ntc_class_finish(" & g.name(s.name) & ", " & parts[0] &
    ", " & parts[1] & ", " & parts[2] & ", " & parts[3] & ")", at)
  for p in parts: g.release(Val(c: p, ty: objTy, tmp: p, owned: true))
  g.ln "__NTC_SET(" & clsVar & ", Py_NewRef(" & cls.c & "));"
  for i in countdown(s.decorators.high, 0):
    let d = g.toObj(g.expr(s.decorators[i]), at)
    let r = g.objTmp("__ntc_call1(" & d.c & ", " & cls.c & ")", at)
    g.release(d)
    g.release(cls)
    cls = r
    g.ln "__NTC_SET(" & clsVar & ", Py_NewRef(" & cls.c & "));"
  g.assignTo(mkName(s.name, at), cls, at)

# ---------------------------------------------------------------------------
# structs as dicts

proc structToPy(g: Gen; ty: Ty): string =
  result = "__ntc_s2p_" & mangle(ty.c)
  if result in g.structConv: return
  g.structConv.incl result
  let outer = g.fn
  let fn = Fn(kind: scFunc, qual: ty.st.name, ret: objTy, exc: xObject,
    errLabel: "__ntc_Lerr", ind: 1)
  g.fn = fn
  g.ln "__ntc_r = PyDict_New();"
  g.chk("!__ntc_r", 0)
  for f in ty.st.fields.values:
    if f.ty.kind in {tPtr, tFunc, tVoid, tArray, tMemView} and not f.ty.isCStr:
      continue
    if f.ty.kind == tStruct and not f.ty.st.complete: continue
    let v = g.toObj(Val(c: "__ntc_s->" & f.c, ty: f.ty), 0)
    g.chk("PyDict_SetItem(__ntc_r, " & g.name(f.name) & ", " & v.c & ") < 0", 0)
    g.release(v)
  g.finish(fn, "static PyObject *" & result & "(const " & cDecl(ty) &
    " *__ntc_s)", @[], @[])
  g.fn = outer

proc structFromPy(g: Gen; ty: Ty): string =
  result = "__ntc_p2s_" & mangle(ty.c)
  if result in g.structConv: return
  g.structConv.incl result
  let outer = g.fn
  let fn = Fn(kind: scFunc, qual: ty.st.name, ret: intT, exc: xValue,
    excVal: "-1", errLabel: "__ntc_Lerr", ind: 1)
  g.fn = fn
  for f in ty.st.fields.values:
    if f.ty.kind in {tPtr, tFunc, tVoid, tArray, tMemView, tStruct}: continue
    let item = g.objTmp("PyObject_GetItem(__ntc_o, " & g.name(f.name) & ")", 0)
    let v = g.coerce(item, f.ty, 0)
    g.ln "__ntc_s->" & f.c & " = " & v.c & ";"
    g.release(v)
  g.finish(fn, "static int " & result & "(PyObject *__ntc_o, " & cDecl(ty) &
    " *__ntc_s)", @[], @[])
  g.fn = outer

# ---------------------------------------------------------------------------
# extension types

const
  unarySlots = {"__repr__": "Py_tp_repr", "__str__": "Py_tp_str",
    "__iter__": "Py_tp_iter", "__next__": "Py_tp_iternext",
    "__int__": "Py_nb_int", "__float__": "Py_nb_float",
    "__index__": "Py_nb_index", "__neg__": "Py_nb_negative",
    "__pos__": "Py_nb_positive", "__abs__": "Py_nb_absolute",
    "__invert__": "Py_nb_invert"}.toTable
  binarySlots = {"add": "Py_nb_add", "sub": "Py_nb_subtract",
    "mul": "Py_nb_multiply", "truediv": "Py_nb_true_divide",
    "floordiv": "Py_nb_floor_divide", "mod": "Py_nb_remainder",
    "lshift": "Py_nb_lshift", "rshift": "Py_nb_rshift", "and": "Py_nb_and",
    "or": "Py_nb_or", "xor": "Py_nb_xor",
    "matmul": "Py_nb_matrix_multiply"}.toTable
  richOps = {"__lt__": "Py_LT", "__le__": "Py_LE", "__eq__": "Py_EQ",
    "__ne__": "Py_NE", "__gt__": "Py_GT", "__ge__": "Py_GE"}.toTable

proc classStructs(g: Gen; cls: ClassInfo): string =
  ## The C layout of a class: its own fields, and its vtable.
  var lines = @["struct __ntc_o_" & cls.mang & " {"]
  if cls.base == nil: lines.add "  void *__ntc_vtab;"
  for f in cls.fields.values: lines.add "  " & cDecl(f.ty, f.c) & ";"
  if cls.base != nil and cls.fields.len == 0: lines.add "  char __ntc_empty;"
  lines.add "};"
  lines.add "static PyObject *" & tyVar(cls) & ";"
  lines.add "static Py_ssize_t " & offVar(cls) & ";"
  lines.add "#define __ntc_D_" & cls.mang & "(o) ((struct __ntc_o_" & cls.mang &
    " *)((char *)(o) + " & offVar(cls) & "))"
  lines.add "struct __ntc_vt_" & cls.mang & " {"
  if cls.base != nil:
    lines.add "  struct __ntc_vt_" & cls.base.mang & " __ntc_base;"
  var own = 0
  for name, m in cls.cmethods:
    if m.intro == cls:
      lines.add "  " & cDecl(ptrTo(m.ty), name) & ";"
      inc own
  if cls.base == nil and own == 0: lines.add "  char __ntc_empty;"
  lines.add "};"
  lines.join("\n")

proc needsGc(cls: ClassInfo): bool =
  ## Whether the class, or a base, holds Python objects (a memoryview holds
  ## one too): only such a class is the garbage collector's, as in Cython.
  var c = cls
  while c != nil:
    for f in c.fields.values:
      if (f.ty.isObj and f.name != "__weakref__") or f.ty.kind == tMemView:
        return true
    c = c.base

proc genClass(g: Gen; cls: ClassInfo; node: Stmt) =
  let mang = cls.mang
  let T = tyVar(cls)
  var lines: seq[string]
  var slots: seq[string]
  proc meth(name: string): FuncInfo = g.methods.getOrDefault(cls.name & "." & name)
  proc has(name: string): bool = meth(name) != nil
  let p = "__ntc_p"
  let pdecl = "  struct __ntc_o_" & mang & " *" & p & " = " & data(cls, "o") & ";"
  # how the base does each of these
  proc baseCall(slotName, fnStem, castTo, args: string): string =
    if cls.base == nil: ""
    elif cls.base.defined: fnStem & cls.base.mang & "(" & args & ")"
    else: "((" & castTo & ")PyType_GetSlot((PyTypeObject *)" & tyVar(cls.base) &
      ", " & slotName & "))(" & args & ")"
  # tp_new (which `C()` may call before it is defined)
  g.protos.add "static PyObject *__ntc_new_" & mang & "(PyTypeObject *t, PyObject *a, PyObject *k);"
  lines.add "static PyObject *__ntc_new_" & mang & "(PyTypeObject *t, PyObject *a, PyObject *k) {"
  if cls.base == nil:
    lines.add "  PyObject *o = __ntc_base_new(&PyBaseObject_Type, t, a, k);"
  else:
    lines.add "  PyObject *o = " & baseCall("Py_tp_new", "__ntc_new_", "newfunc", "t, a, k") & ";"
  lines.add "  if (!o) return NULL;"
  lines.add "  { struct __ntc_o_" & mang & " *" & p & " = " & data(cls, "o") & "; (void)" & p & ";"
  lines.add "  " & vtab(cls, "o") & " = &__ntc_V_" & mang & ";"
  for f in cls.fields.values:
    if f.ty.isObj and f.name != "__weakref__":
      lines.add "  " & p & "->" & f.c & " = Py_NewRef(Py_None);"
  lines.add "  }"
  if has("__cinit__"):
    let fi = meth("__cinit__")
    let takes = fi.params.len > 1 or fi.vararg.len > 0 or fi.kwarg.len > 0
    if fi.params.len == 1 and fi.vararg.len > 0 and fi.kwarg.len > 0:
      # `__cinit__(self, *args, **kwargs)`, as a base class has one to take
      # what its subclasses' take: the tuple given is its `args`, and a dict
      # is made for `kwargs` only if the body reads it
      var reads: HashSet[string]
      # (a nested function, lambda or comprehension may read either)
      let both = [fi.vararg, fi.kwarg].toHashSet
      proc onStmt(s: Stmt) =
        if s.kind in {skFuncDef, skClassDef}: reads.incl both
      proc onExpr(e: Expr) =
        if e.kind == ekName: reads.incl e.s
        elif e.kind in {ekLambda, ekGenExp, ekListComp, ekSetComp, ekDictComp}:
          reads.incl both
      walkStmts(fi.node.body, onStmt, onExpr)
      let va = if fi.vararg in reads: "a ? a : __ntc_empty_tuple"
               else: "__ntc_empty_tuple"
      lines.add "  { PyObject *vk = " & (if fi.kwarg in reads:
        "k ? PyDict_Copy(k) : PyDict_New()" else: "Py_NewRef(Py_None)") & ";"
      lines.add "    PyObject *r = vk ? " & fi.cbody & "(o, " & va & ", vk) : NULL;"
      lines.add "    Py_XDECREF(vk);"
    else:
      lines.add "  { PyObject *r = " & (if takes: "__ntc_call_td(" & fi.cwrap & ", o, a, k)"
        else: fi.cwrap & "(o, NULL, 0, NULL)") & ";"
    lines.add "    if (!r) { Py_DECREF(o); return NULL; }"
    lines.add "    Py_DECREF(r); }"
  lines.add "  return o;"
  lines.add "}"
  slots.add "{Py_tp_new, __ntc_new_" & mang & "}"
  # tp_traverse, tp_clear, tp_dealloc (the first two for a class that
  # holds objects)
  let gc = needsGc(cls)
  lines.add "static int __ntc_trav_" & mang & "(PyObject *o, visitproc visit, void *arg) {"
  lines.add pdecl & " (void)" & p & ";"
  if cls.base == nil: lines.add "  Py_VISIT(Py_TYPE(o));"
  else:
    if cls.base.defined:
      lines.add "  { int e = __ntc_trav_" & cls.base.mang & "(o, visit, arg); if (e) return e; }"
    else:
      # (a base that holds no objects has none)
      lines.add "  { traverseproc tr = (traverseproc)PyType_GetSlot((PyTypeObject *)" &
        tyVar(cls.base) & ", Py_tp_traverse); if (tr) { int e = tr(o, visit, arg); if (e) return e; } else Py_VISIT(Py_TYPE(o)); }"
  for f in cls.fields.values:
    if f.ty.isObj and f.name != "__weakref__": lines.add "  Py_VISIT(" & p & "->" & f.c & ");"
  lines.add "  return 0;"
  lines.add "}"
  if gc: slots.add "{Py_tp_traverse, __ntc_trav_" & mang & "}"
  lines.add "static int __ntc_clear_" & mang & "(PyObject *o) {"
  lines.add pdecl & " (void)" & p & ";"
  if not cls.noGcClear:
    for f in cls.fields.values:
      if f.ty.isObj and f.name != "__weakref__":
        lines.add "  __NTC_SET(" & p & "->" & f.c & ", Py_NewRef(Py_None));"
  if cls.base != nil:
    if cls.base.defined: lines.add "  __ntc_clear_" & cls.base.mang & "(o);"
    else:
      lines.add "  { inquiry c = (inquiry)PyType_GetSlot((PyTypeObject *)" &
        tyVar(cls.base) & ", Py_tp_clear); if (c) c(o); }"
  lines.add "  return 0;"
  lines.add "}"
  if gc: slots.add "{Py_tp_clear, __ntc_clear_" & mang & "}"
  lines.add "static void __ntc_dealloc_" & mang & "(PyObject *o) {"
  lines.add pdecl & " (void)" & p & ";"
  if gc: lines.add "  PyObject_GC_UnTrack(o);"
  if "__weakref__" in cls.fields:
    lines.add "  if (" & p & "->f___weakref__) PyObject_ClearWeakRefs(o);"
  if has("__dealloc__"):
    lines.add "  { PyObject *exc = PyErr_GetRaisedException(), *r;"
    lines.add "    Py_SET_REFCNT(o, Py_REFCNT(o) + 1);"
    lines.add "    r = " & meth("__dealloc__").cwrap & "(o, NULL, 0, NULL);"
    lines.add "    if (!r) PyErr_WriteUnraisable(o); else Py_DECREF(r);"
    lines.add "    Py_SET_REFCNT(o, Py_REFCNT(o) - 1);"
    lines.add "    PyErr_SetRaisedException(exc); }"
  for f in cls.fields.values:
    if f.ty.isObj and f.name != "__weakref__": lines.add "  Py_CLEAR(" & p & "->" & f.c & ");"
    elif f.ty.kind == tMemView: lines.add "  __ntc_mv_release(&" & p & "->" & f.c & ");"
  if cls.base == nil: lines.add "  __ntc_base_dealloc(&PyBaseObject_Type, o);"
  else: lines.add "  " & baseCall("Py_tp_dealloc", "__ntc_dealloc_", "destructor", "o") & ";"
  lines.add "}"
  slots.add "{Py_tp_dealloc, __ntc_dealloc_" & mang & "}"
  # special methods
  proc w(name: string): string = meth(name).cwrap
  for name, slot in unarySlots:
    if has(name):
      lines.add "static PyObject *__ntc_sl_" & mang & name & "(PyObject *o) { return " &
        w(name) & "(o, NULL, 0, NULL); }"
      slots.add "{" & slot & ", __ntc_sl_" & mang & name & "}"
  if has("__init__"):
    lines.add "static int __ntc_sl_" & mang & "__init__(PyObject *o, PyObject *a, PyObject *k) {"
    lines.add "  PyObject *r = __ntc_call_td(" & w("__init__") & ", o, a, k);"
    lines.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_tp_init, __ntc_sl_" & mang & "__init__}"
  if has("__call__"):
    lines.add "static PyObject *__ntc_sl_" & mang & "__call__(PyObject *o, PyObject *a, PyObject *k) {"
    lines.add "  return __ntc_call_td(" & w("__call__") & ", o, a, k);\n}"
    slots.add "{Py_tp_call, __ntc_sl_" & mang & "__call__}"
  if has("__hash__"):
    lines.add "static Py_hash_t __ntc_sl_" & mang & "__hash__(PyObject *o) {"
    lines.add "  PyObject *r = " & w("__hash__") & "(o, NULL, 0, NULL);\n  Py_hash_t h;"
    lines.add "  if (!r) return -1;"
    lines.add "  h = PyLong_AsSsize_t(r);"
    lines.add "  if (h == -1 && PyErr_Occurred()) { PyErr_Clear(); h = PyObject_Hash(r); }"
    lines.add "  Py_DECREF(r);\n  return h == -1 && !PyErr_Occurred() ? -2 : h;\n}"
    slots.add "{Py_tp_hash, __ntc_sl_" & mang & "__hash__}"
  elif has("__eq__"):
    slots.add "{Py_tp_hash, PyObject_HashNotImplemented}"
  if has("__len__"):
    lines.add "static Py_ssize_t __ntc_sl_" & mang & "__len__(PyObject *o) {"
    lines.add "  PyObject *r = " & w("__len__") & "(o, NULL, 0, NULL);\n  Py_ssize_t n;"
    lines.add "  if (!r) return -1;\n  n = PyLong_AsSsize_t(r);\n  Py_DECREF(r);\n  return n;\n}"
    slots.add "{Py_sq_length, __ntc_sl_" & mang & "__len__}"
    slots.add "{Py_mp_length, __ntc_sl_" & mang & "__len__}"
  if has("__bool__"):
    lines.add "static int __ntc_sl_" & mang & "__bool__(PyObject *o) {"
    lines.add "  PyObject *r = " & w("__bool__") & "(o, NULL, 0, NULL);\n  int t;"
    lines.add "  if (!r) return -1;\n  t = PyObject_IsTrue(r);\n  Py_DECREF(r);\n  return t;\n}"
    slots.add "{Py_nb_bool, __ntc_sl_" & mang & "__bool__}"
  if has("__getitem__"):
    lines.add "static PyObject *__ntc_sl_" & mang & "__getitem__(PyObject *o, PyObject *k) { return " &
      w("__getitem__") & "(o, &k, 1, NULL); }"
    lines.add "static PyObject *__ntc_sl_" & mang & "__sq_item(PyObject *o, Py_ssize_t i) {"
    lines.add "  PyObject *k = PyLong_FromSsize_t(i), *r;\n  if (!k) return NULL;"
    lines.add "  r = " & w("__getitem__") & "(o, &k, 1, NULL);\n  Py_DECREF(k);\n  return r;\n}"
    slots.add "{Py_mp_subscript, __ntc_sl_" & mang & "__getitem__}"
    slots.add "{Py_sq_item, __ntc_sl_" & mang & "__sq_item}"
  if has("__setitem__") or has("__delitem__"):
    lines.add "static int __ntc_sl_" & mang & "__setitem__(PyObject *o, PyObject *k, PyObject *v) {"
    lines.add "  PyObject *r;"
    if has("__setitem__"):
      lines.add "  if (v) { PyObject *a[2] = {k, v}; r = " & w("__setitem__") & "(o, a, 2, NULL); }"
    else:
      lines.add "  if (v) { PyErr_Format(PyExc_TypeError, \"%T object does not support item assignment\", o); return -1; }"
    if has("__delitem__"):
      lines.add "  else r = " & w("__delitem__") & "(o, &k, 1, NULL);"
    else:
      lines.add "  else { PyErr_Format(PyExc_TypeError, \"%T object does not support item deletion\", o); return -1; }"
    lines.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_mp_ass_subscript, __ntc_sl_" & mang & "__setitem__}"
  if has("__contains__"):
    lines.add "static int __ntc_sl_" & mang & "__contains__(PyObject *o, PyObject *k) {"
    lines.add "  PyObject *r = " & w("__contains__") & "(o, &k, 1, NULL);\n  int t;"
    lines.add "  if (!r) return -1;\n  t = PyObject_IsTrue(r);\n  Py_DECREF(r);\n  return t;\n}"
    slots.add "{Py_sq_contains, __ntc_sl_" & mang & "__contains__}"
  if has("__getattr__"):
    lines.add "static PyObject *__ntc_sl_" & mang & "__getattr__(PyObject *o, PyObject *n) {"
    lines.add "  PyObject *r = PyObject_GenericGetAttr(o, n);"
    lines.add "  if (!r && PyErr_ExceptionMatches(PyExc_AttributeError)) {"
    lines.add "    PyErr_Clear();\n    r = " & w("__getattr__") & "(o, &n, 1, NULL);\n  }"
    lines.add "  return r;\n}"
    slots.add "{Py_tp_getattro, __ntc_sl_" & mang & "__getattr__}"
  if has("__setattr__") or has("__delattr__"):
    lines.add "static int __ntc_sl_" & mang & "__setattr__(PyObject *o, PyObject *n, PyObject *v) {"
    lines.add "  PyObject *r;"
    if has("__setattr__"):
      lines.add "  if (v) { PyObject *a[2] = {n, v}; r = " & w("__setattr__") & "(o, a, 2, NULL); }"
    else: lines.add "  if (v) return PyObject_GenericSetAttr(o, n, v);"
    if has("__delattr__"): lines.add "  else r = " & w("__delattr__") & "(o, &n, 1, NULL);"
    else: lines.add "  else return PyObject_GenericSetAttr(o, n, NULL);"
    lines.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_tp_setattro, __ntc_sl_" & mang & "__setattr__}"
  for stem, slot in binarySlots:
    let (l, r, i) = ("__" & stem & "__", "__r" & stem & "__", "__i" & stem & "__")
    if has(l) or has(r):
      lines.add "static PyObject *__ntc_sl_" & mang & l & "(PyObject *a, PyObject *b) {"
      if has(l):
        lines.add "  if (PyObject_TypeCheck(a, (PyTypeObject *)" & T & ")) {"
        lines.add "    PyObject *r = " & w(l) & "(a, &b, 1, NULL);"
        lines.add "    if (r != Py_NotImplemented) return r;\n    Py_DECREF(r);\n  }"
      if has(r):
        lines.add "  if (PyObject_TypeCheck(b, (PyTypeObject *)" & T & ")) return " &
          w(r) & "(b, &a, 1, NULL);"
      lines.add "  Py_RETURN_NOTIMPLEMENTED;\n}"
      slots.add "{" & slot & ", __ntc_sl_" & mang & l & "}"
    if has(i):
      lines.add "static PyObject *__ntc_sl_" & mang & i & "(PyObject *a, PyObject *b) { return " &
        w(i) & "(a, &b, 1, NULL); }"
      slots.add "{" & slot.replace("Py_nb_", "Py_nb_inplace_") & ", __ntc_sl_" & mang & i & "}"
  if has("__pow__") or has("__rpow__"):
    lines.add "static PyObject *__ntc_sl_" & mang & "__pow__(PyObject *a, PyObject *b, PyObject *m) {"
    if has("__pow__"):
      lines.add "  if (PyObject_TypeCheck(a, (PyTypeObject *)" & T & ")) {"
      lines.add "    PyObject *r = " & w("__pow__") & "(a, &b, 1, NULL);"
      lines.add "    if (r != Py_NotImplemented) return r;\n    Py_DECREF(r);\n  }"
    if has("__rpow__"):
      lines.add "  if (PyObject_TypeCheck(b, (PyTypeObject *)" & T & ")) return " &
        w("__rpow__") & "(b, &a, 1, NULL);"
    lines.add "  Py_RETURN_NOTIMPLEMENTED;\n}"
    slots.add "{Py_nb_power, __ntc_sl_" & mang & "__pow__}"
  if toSeq(richOps.keys).anyIt(has(it)):
    lines.add "static PyObject *__ntc_sl_" & mang & "__rich(PyObject *o, PyObject *x, int op) {"
    lines.add "  switch (op) {"
    for name, op in richOps:
      if has(name):
        lines.add "    case " & op & ": return " & w(name) & "(o, &x, 1, NULL);"
    if has("__eq__") and not has("__ne__"):
      lines.add "    case Py_NE: {"
      lines.add "      PyObject *r = " & w("__eq__") & "(o, &x, 1, NULL);\n      int t;"
      lines.add "      if (!r || r == Py_NotImplemented) return r;"
      lines.add "      t = PyObject_IsTrue(r);\n      Py_DECREF(r);"
      lines.add "      if (t < 0) return NULL;\n      return PyBool_FromLong(!t);\n    }"
    if cls.base != nil:
      # (the others are the base's, as Cython has it)
      lines.add "    default: {"
      lines.add "      richcmpfunc f = (richcmpfunc)PyType_GetSlot((PyTypeObject *)" &
        tyVar(cls.base) & ", Py_tp_richcompare);"
      lines.add "      if (f) return f(o, x, op);"
      lines.add "      Py_RETURN_NOTIMPLEMENTED;\n    }\n  }\n}"
    else: lines.add "    default: Py_RETURN_NOTIMPLEMENTED;\n  }\n}"
    slots.add "{Py_tp_richcompare, __ntc_sl_" & mang & "__rich}"
  if has("__getbuffer__"):
    lines.add "static int __ntc_sl_" & mang & "__getbuffer__(PyObject *o, Py_buffer *view, int flags) {"
    lines.add "  PyObject *r;\n  if (view) view->obj = NULL;"
    lines.add "  r = " & meth("__getbuffer__").cbody & "(o, view, flags);"
    lines.add "  if (!r) { if (view) Py_CLEAR(view->obj); return -1; }"
    lines.add "  Py_DECREF(r);"
    lines.add "  if (view && !view->obj) view->obj = Py_NewRef(o);"
    lines.add "  return 0;\n}"
    slots.add "{Py_bf_getbuffer, __ntc_sl_" & mang & "__getbuffer__}"
  if has("__releasebuffer__"):
    lines.add "static void __ntc_sl_" & mang & "__releasebuffer__(PyObject *o, Py_buffer *view) {"
    lines.add "  PyObject *exc = PyErr_GetRaisedException();"
    lines.add "  PyObject *r = " & meth("__releasebuffer__").cbody & "(o, view);"
    lines.add "  if (!r) PyErr_WriteUnraisable(o); else Py_DECREF(r);"
    lines.add "  PyErr_SetRaisedException(exc);\n}"
    slots.add "{Py_bf_releasebuffer, __ntc_sl_" & mang & "__releasebuffer__}"
  if has("__get__"):
    lines.add "static PyObject *__ntc_sl_" & mang & "__get__(PyObject *o, PyObject *i, PyObject *t) {"
    lines.add "  PyObject *a[2] = {i ? i : Py_None, t ? t : Py_None};"
    lines.add "  return " & w("__get__") & "(o, a, 2, NULL);\n}"
    slots.add "{Py_tp_descr_get, __ntc_sl_" & mang & "__get__}"
  if has("__set__") or has("__delete__"):
    lines.add "static int __ntc_sl_" & mang & "__set__(PyObject *o, PyObject *i, PyObject *v) {"
    lines.add "  PyObject *r;"
    if has("__set__"):
      lines.add "  if (v) { PyObject *a[2] = {i, v}; r = " & w("__set__") & "(o, a, 2, NULL); }"
    else: lines.add "  if (v) { PyErr_SetString(PyExc_AttributeError, \"__set__\"); return -1; }"
    if has("__delete__"): lines.add "  else r = " & w("__delete__") & "(o, &i, 1, NULL);"
    else: lines.add "  else { PyErr_SetString(PyExc_AttributeError, \"__delete__\"); return -1; }"
    lines.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_tp_descr_set, __ntc_sl_" & mang & "__set__}"
  # methods
  const slotNames = ["__init__", "__cinit__", "__dealloc__", "__call__",
    "__hash__", "__len__", "__bool__", "__getitem__", "__setitem__",
    "__delitem__", "__contains__", "__getattr__", "__setattr__",
    "__delattr__", "__pow__", "__rpow__", "__getbuffer__",
    "__releasebuffer__", "__get__", "__set__", "__delete__"]
  var mdefs, gdefs, members: seq[string]
  var props: OrderedTable[string, (string, string, string)]
  for name in cls.pyNames:
    let fi = g.methods[cls.name & "." & name]
    let doc = docOf(fi.node.body)
    if fi.isProperty:
      props[fi.name] = (fi.cwrap, props.getOrDefault(fi.name)[1], doc)
      continue
    if fi.setterOf.len > 0:
      let cur = props.getOrDefault(fi.setterOf)
      props[fi.setterOf] = (cur[0], fi.cwrap, cur[2])
      continue
    if fi.name in slotNames or fi.name in unarySlots or fi.name in richOps:
      continue
    if fi.isStatic:
      # set when the type is made (see `classInit`)
      g.statics.mgetOrPut(cls.name, @[]).add fi
      continue
    var isBin = false
    for stem in binarySlots.keys:
      if fi.name in ["__" & stem & "__", "__r" & stem & "__", "__i" & stem & "__"]:
        isBin = true
    if isBin: continue
    var flags = "METH_FASTCALL | METH_KEYWORDS"
    if fi.isStatic: flags.add " | METH_STATIC"
    if fi.isClassMethod: flags.add " | METH_CLASS"
    mdefs.add "  {" & cstr(fi.name) & ", (PyCFunction)(void (*)(void))" & fi.cwrap &
      ", " & flags & ", " & (if doc.len > 0: cstr(doc) else: "NULL") & "},"
  for name, (getter, setter, doc) in props:
    if getter.len > 0:
      lines.add "static PyObject *__ntc_pg_" & mang & "_" & name &
        "(PyObject *o, void *c) { return " & getter & "(o, NULL, 0, NULL); }"
    if setter.len > 0:
      lines.add "static int __ntc_ps_" & mang & "_" & name & "(PyObject *o, PyObject *v, void *c) {"
      lines.add "  PyObject *r;"
      lines.add "  if (!v) { PyErr_SetString(PyExc_AttributeError, \"cannot delete attribute\"); return -1; }"
      lines.add "  r = " & setter & "(o, &v, 1, NULL);"
      lines.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    gdefs.add "  {" & cstr(name) & ", " &
      (if getter.len > 0: "__ntc_pg_" & mang & "_" & name else: "NULL") & ", " &
      (if setter.len > 0: "__ntc_ps_" & mang & "_" & name else: "NULL") & ", " &
      (if doc.len > 0: cstr(doc) else: "NULL") & ", NULL},"
  g.top.add lines.join("\n")
  lines.setLen 0
  # fields that Python sees
  for f in cls.fields.values:
    if f.vis.len == 0: continue
    let outer = g.fn
    var fn = Fn(kind: scFunc, qual: cls.name & "." & f.name, ret: objTy,
      exc: xObject, errLabel: "__ntc_Lerr", ind: 1)
    g.fn = fn
    let src = data(cls, "o") & "->" & f.c
    let v = g.toObj(Val(c: src, ty: f.ty), node.line)
    g.ln "__ntc_r = " & (if v.owned: v.c & "; " & v.tmp & " = NULL"
                         else: "Py_NewRef(" & v.c & ")") & ";"
    g.finish(fn, "static PyObject *__ntc_fg_" & mang & "_" & f.name &
      "(PyObject *o, void *c)", @[], @[])
    var setter = "NULL"
    if f.vis == "public":
      fn = Fn(kind: scFunc, qual: cls.name & "." & f.name, ret: intT,
        exc: xValue, excVal: "-1", errLabel: "__ntc_Lerr", ind: 1)
      g.fn = fn
      if f.ty.isObj:
        g.ln "if (!v) v = Py_None;"
      else:
        g.ln "if (!v) { PyErr_SetString(PyExc_TypeError, \"cannot delete attribute\"); " &
          g.fail(node.line)[2 .. ^1]
      g.store(src, f.ty, Val(c: "v", ty: objTy), node.line)
      setter = "__ntc_fs_" & mang & "_" & f.name
      g.finish(fn, "static int " & setter & "(PyObject *o, PyObject *v, void *c)",
        @[], @[])
    g.fn = outer
    gdefs.add "  {" & cstr(f.name) & ", __ntc_fg_" & mang & "_" & f.name & ", " &
      setter & ", " & (if f.doc.len > 0: cstr(f.doc) else: "NULL") & ", NULL},"
  if "__weakref__" in cls.fields:
    members.add "  {\"__weaklistoffset__\", Py_T_PYSSIZET, offsetof(struct __ntc_o_" &
      mang & ", f___weakref__), Py_READONLY | Py_RELATIVE_OFFSET, NULL},"
  if mdefs.len > 0:
    lines.add "static PyMethodDef __ntc_md_" & mang & "[] = {"
    lines.add mdefs
    lines.add "  {NULL, NULL, 0, NULL}\n};"
    slots.add "{Py_tp_methods, __ntc_md_" & mang & "}"
  if gdefs.len > 0:
    lines.add "static PyGetSetDef __ntc_gs_" & mang & "[] = {"
    lines.add gdefs
    lines.add "  {NULL, NULL, NULL, NULL, NULL}\n};"
    slots.add "{Py_tp_getset, __ntc_gs_" & mang & "}"
  if members.len > 0:
    lines.add "static PyMemberDef __ntc_mb_" & mang & "[] = {"
    lines.add members
    lines.add "  {NULL, 0, 0, 0, NULL}\n};"
    slots.add "{Py_tp_members, __ntc_mb_" & mang & "}"
  let doc = docOf(node.body)
  if doc.len > 0: slots.add "{Py_tp_doc, (void *)" & cstr(doc) & "}"
  lines.add "static PyType_Slot __ntc_slots_" & mang & "[] = {"
  for s in slots: lines.add "  " & s & ","
  lines.add "  {0, NULL}\n};"
  lines.add "static PyType_Spec __ntc_spec_" & mang & " = {" &
    cstr(g.modName & "." & cls.name) & ", -(int)sizeof(struct __ntc_o_" & mang &
    "), 0, Py_TPFLAGS_DEFAULT" & (if needsGc(cls): " | Py_TPFLAGS_HAVE_GC" else: "") &
    (if cls.final: "" else: " | Py_TPFLAGS_BASETYPE") & ", __ntc_slots_" & mang & "};"
  g.top.add lines.join("\n")

proc classInit(g: Gen; cls: ClassInfo): seq[string] =
  ## Makes the type when the module starts, and fills its vtable.
  let mang = cls.mang
  let T = tyVar(cls)
  result.add "  " & T & " = PyType_FromModuleAndSpec(__ntc_m, &__ntc_spec_" & mang &
    ", " & (if cls.base != nil: tyVar(cls.base) else: "NULL") & ");"
  result.add "  if (!" & T & ") return -1;"
  result.add "  " & offVar(cls) & " = __ntc_data_offset(" & T & ");"
  result.add "  if (" & offVar(cls) & " < 0) return -1;"
  for fi in g.statics.getOrDefault(cls.name):
    let doc = docOf(fi.node.body)
    result.add "  if (__ntc_add_static(" & T & ", __ntc_func_new(" & fi.cwrap &
      ", " & g.name(fi.name) & ", " & g.konst('s', fi.qual) & ", " &
      (if doc.len > 0: g.konst('s', doc) else: "NULL") & ", NULL)) < 0) return -1;"
  if cls.base != nil:
    result.add "  memcpy(&__ntc_V_" & mang & ", " &
      (if cls.base.defined: "&__ntc_V_" & cls.base.mang
       else: "__ntc_VP_" & cls.base.mang) &
      ", sizeof(struct __ntc_vt_" & cls.base.mang & "));"
  for name, m in cls.cmethods:
    if g.methods.getOrDefault(cls.name & "." & name) == nil:
      fail "`" & cls.name & "." & name & "` is declared in the .pxd, but not defined"
    result.add "  ((struct __ntc_vt_" & m.intro.mang & " *)&__ntc_V_" & mang &
      ")->" & name & " = " & g.methods[cls.name & "." & name].cbody & ";"
  result.add "  __ntc_ti_" & mang & ".size = sizeof(struct __ntc_o_" & mang & ");"
  result.add "  __ntc_ti_" & mang & ".vtable = &__ntc_V_" & mang & ";"
  result.add "  if (__ntc_export(" & cstr("type " & cls.name) & ", &__ntc_ti_" & mang &
    ", \"type\") < 0) return -1;"
  result.add "  if (PyDict_SetItem(__ntc_d, " & g.name(cls.name) & ", " & T &
    ") < 0) return -1;"

# ---------------------------------------------------------------------------
# the module

proc testDict(g: Gen; module: Module): string =
  ## Cython's `__test__` (its autotestdict directive): of each function and
  ## method whose docstring has examples (`>>>`), "path (line n)": the
  ## docstring. doctest finds there what it would not otherwise, such as
  ## the examples of an extension type's property. "" when the module
  ## binds `__test__` itself.
  const excluded = ["__cinit__", "__dealloc__", "__richcmp__", "__nonzero__",
    "__bool__", "__len__", "__contains__"]
  if g.prog.noTestDict: return ""
  var kv: seq[string]
  var own = false
  proc binds(e: Expr): bool =
    e != nil and ((e.kind == ekName and e.s == "__test__") or
      e.list.anyIt(binds(it)))
  proc walk(body: seq[Stmt]; cls: Stmt) =
    for s in body:
      case s.kind
      of skFuncDef:
        if s.name == "__test__" and cls == nil: own = true
        if s.body.anyIt(it.kind == skGlobal and "__test__" in it.names):
          own = true
        let doc = docOf(s.body)
        if doc.len == 0 or not (g.prog.testDictAll or ">>>" in doc): continue
        var fi: FuncInfo
        var path = s.name
        if cls == nil:
          fi = g.funcs.getOrDefault(s.name)
        elif g.classNodes.getOrDefault(cls.name) == cls:
          for key in [cls.name & "." & s.name, cls.name & "." & s.name & "="]:
            let m = g.methods.getOrDefault(key)
            if m != nil and m.node == s: fi = m
          if fi != nil and fi.isProperty:
            path = cls.name & "." & s.name & ".__get__"
          elif fi != nil and fi.setterOf.len > 0:
            path = cls.name & "." & fi.setterOf & ".__set__"
          elif s.name in excluded: continue
          else: path = cls.name & "." & s.name
        else: path = cls.name & "." & s.name
        if fi != nil and fi.node == s and fi.kind == fkCfunc and
            not (g.prog.testDictCdef or g.prog.testDictAll):
          continue
        # (the line of its first decorator, as Cython's position of it)
        let line = if s.decorators.len > 0: s.decorators[0].line else: s.line
        kv.add g.konst('s', path & " (line " & $line & ")")
        kv.add g.konst('s', doc)
      of skClassDef:
        if s.name == "__test__" and cls == nil: own = true
        walk(s.body, s)
      of skAssign:
        if cls == nil and s.targets.anyIt(binds(it)): own = true
      of skAnnAssign, skAugAssign, skFor:
        if cls == nil and binds(s.target): own = true
        walk(s.body, cls); walk(s.orelse, cls)
      of skImport, skImportFrom:
        if cls == nil and s.aliases.anyIt((if it.asname.len > 0: it.asname
                                           else: it.name) == "__test__"):
          own = true
      of skIf, skWhile:
        walk(s.body, cls); walk(s.orelse, cls)
      of skTry:
        walk(s.body, cls)
        for h in s.handlers: walk(h.body, cls)
        walk(s.orelse, cls); walk(s.finalbody, cls)
      of skWith:
        if cls == nil and s.items.anyIt(binds(it.vars)): own = true
        walk(s.body, cls)
      else: discard
  walk(module.body, nil)
  if own: return ""
  if kv.len == 0: return "  if (__ntc_set_tests(NULL, 0) < 0) return -1;"
  "  {\n    PyObject *__ntc_kv[] = {" & kv.join(", ") & "};\n" &
    "    if (__ntc_set_tests(__ntc_kv, " & $kv.len & ") < 0) return -1;\n  }"

proc collect(g: Gen; module: Module) =
  ## What the module declares for C, before any of it is compiled.
  let m = g.m
  # what it cimports
  for s in module.body:
    if s.kind == skImportFrom and s.module.startsWith("cython.cimports"):
      if s.module == "cython.cimports":
        for a in s.aliases:
          g.prog.cimport(m, PxdDecl(kind: pdCimport, module: a.name,
            asname: a.asname))
      else:
        g.prog.cimport(m, PxdDecl(kind: pdFromCimport,
          module: s.module["cython.cimports.".len .. ^1], aliases: s.aliases))
  # its extension types
  for s in module.body:
    if s.kind == skClassDef and s.decorators.anyIt(it.isCython("cclass")):
      var cls: ClassInfo
      if s.name in m.ents and m.ents[s.name].kind == enClass and
          m.ents[s.name].cls.module == m.name:
        cls = m.ents[s.name].cls
      else:
        cls = ClassInfo(name: s.name, module: m.name, mang: m.mang & "_" & s.name)
        cls.ty = Ty(kind: tObj, cls: cls)
        m.classes.add cls
        m.ents[s.name] = Entity(kind: enClass, name: s.name, cls: cls,
          ty: cls.ty, home: m.name)
      cls.defined = true
      cls.final = s.decorators.anyIt(it.isCython("final"))
      cls.noGcClear = s.decorators.anyIt(it.isCython("no_gc_clear"))
      g.classes.add cls
      g.classNodes[s.name] = s
  # C types made in the .py
  for s in module.body:
    if s.kind == skAssign and s.targets.len == 1 and s.targets[0].kind == ekName and
        s.value.kind == ekCall:
      let name = s.targets[0].s
      if s.value.a.isCython("struct"):
        let ty = Ty(kind: tStruct, c: "struct __ntc_s_" & m.mang & "_" & name,
          st: StructInfo(name: name, complete: true))
        for i, n in s.value.names:
          let fty = g.annTy(s.value.list2[i])
          if fty == nil: err(s, "an unknown type in cython.struct")
          ty.st.fields[n] = Field(name: n, ty: fty,
            c: (if n.endsWith("_") and n.len > 1: n else: n))
        m.ents[name] = Entity(kind: enType, name: name, ty: ty, home: m.name)
        var lines = @[ty.c & " {"]
        for f in ty.st.fields.values: lines.add "  " & cDecl(f.ty, f.c) & ";"
        lines.add "};"
        m.cdecls.add lines.join("\n")
      elif s.value.a.isCython("typedef") and s.value.list.len == 1 and
          s.value.list[0].kind == ekStr:
        let pxd = parsePxd("ctypedef " & s.value.list[0].s & "\n", g.pyFile)
        if pxd.decls.len != 1 or pxd.decls[0].kind != pdCtypedef:
          err(s, "cython.typedef of what is no C declaration")
        g.prog.declare(m, pxd.decls, pass = 2)
  # base classes, and fields the .pxd does not give
  for cls in g.classes:
    let s = g.classNodes[cls.name]
    if s.bases.len > 0 and cls.base == nil:
      if s.bases.len > 1: err(s, "an extension type with several bases")
      let b = g.entity(s.bases[0])
      if b == nil or b.kind != enClass:
        if not (s.bases[0].kind == ekName and s.bases[0].s == "object"):
          err(s, "the base of an extension type must be one")
      else: cls.base = b.cls
    for st in s.body:
      if st.kind == skAnnAssign and st.target.kind == ekName and
          st.target.s notin cls.fields:
        var ty = g.annTy(st.annotation)
        if ty == nil: ty = objTy
        cls.fields[st.target.s] = Field(name: st.target.s, ty: ty,
          c: "f_" & st.target.s)
      elif st.kind == skAssign and st.value.declareCall and
          st.targets[0].kind == ekName and st.targets[0].s notin cls.fields:
        var ty = g.annTy(st.value.list[0])
        if ty == nil: ty = objTy
        var vis = ""
        for i, n in st.value.names:
          if n == "visibility": vis = st.value.list2[i].s
        cls.fields[st.targets[0].s] = Field(name: st.targets[0].s, ty: ty,
          c: "f_" & st.targets[0].s, vis: vis)
  # functions and methods
  for s in module.body:
    if s.kind == skFuncDef:
      let fi = g.newFuncInfo(s)
      g.funcs[s.name] = fi
      if fi.kind != fkDef and fi.ent == nil:
        fi.ent = Entity(kind: enFunc, name: s.name, c: fi.cbody, ty: fi.ty,
          home: m.name)
        m.ents[s.name] = fi.ent
      if fi.kind != fkCfunc: g.pyGlobals.incl s.name
  for cls in g.classes:
    for st in g.classNodes[cls.name].body:
      if st.kind != skFuncDef: continue
      let fi = g.newFuncInfo(st, cls)
      let key = cls.name & "." & st.name & (if fi.setterOf.len > 0: "=" else: "")
      g.methods[key] = fi
      if fi.kind != fkDef and st.name notin cls.cmethods:
        cls.cmethods[st.name] = CMethod(name: st.name, ty: fi.ty, owner: cls)
      if fi.kind != fkCfunc:
        cls.pyNames.add st.name & (if fi.setterOf.len > 0: "=" else: "")
  m.settle()
  # C variables
  proc cVar(name: string; ty: Ty) =
    if name in m.ents and m.ents[name].kind == enVar and m.ents[name].home == m.name:
      return
    m.ents[name] = Entity(kind: enVar, name: name, ty: ty, home: m.name,
      c: "__ntc_g_" & m.mang & "_" & name, writable: true)
    g.modVars.add m.ents[name]
  for s in module.body:
    if s.kind == skAssign and s.targets.len == 1 and s.targets[0].kind == ekName and
        s.value.declareCall:
      var ty = g.annTy(s.value.list[0])
      if ty == nil: ty = objTy
      cVar(s.targets[0].s, ty)
    elif s.kind == skAnnAssign and s.target.kind == ekName:
      let ty = g.annTy(s.annotation)
      if ty != nil and not ty.isObj: cVar(s.target.s, ty)
  # the names that are Python's
  proc bindPy(n: string) =
    if n notin m.ents: g.pyGlobals.incl n
  let visitS3 = proc (s: Stmt) =
    case s.kind
    of skAssign:
      for t in s.targets:
        var names: seq[string]
        targetNames(t, names)
        for n in names: bindPy(n)
    of skAnnAssign, skAugAssign, skFor:
      var names: seq[string]
      targetNames(s.target, names)
      for n in names: bindPy(n)
    of skWith:
      for it in s.items:
        if it.vars != nil:
          var names: seq[string]
          targetNames(it.vars, names)
          for n in names: bindPy(n)
    of skImport:
      for a in s.aliases:
        bindPy(if a.asname.len > 0: a.asname else: a.name.split('.')[0])
    of skImportFrom:
      if not s.module.startsWith("cython"):
        for a in s.aliases: bindPy(if a.asname.len > 0: a.asname else: a.name)
    of skClassDef: bindPy(s.name)
    of skTry:
      for h in s.handlers:
        if h.name.len > 0: bindPy(h.name)
    else: discard
  let visitE3 = proc (e: Expr) =
    if e.kind == ekNamedExpr: bindPy(e.a.s)
  walkStmts(module.body, visitS3, visitE3)

proc usedIn(text, ident: string): bool =
  var at = text.find(ident)
  while at >= 0:
    let after = at + ident.len
    if after >= text.len or text[after] notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
      return true
    at = text.find(ident, after)
  false

proc compileModule*(prog: Program; modName, pySrc, pyFile: string): string =
  ## The C of one module. `modName` is its dotted name; its `.pxd`, and
  ## those of what it cimports, come from the program's loader.
  let g = Gen(prog: prog, modName: modName, pyFile: pyFile)
  let module = parsePython(pySrc, pyFile)
  g.srcLines = pySrc.splitLines()
  g.m = prog.load(modName)
  prog.settleAll()
  g.fn = Fn(kind: scModule, qual: "<module>", ret: intT, exc: xValue,
    excVal: "-1", errLabel: "__ntc_Lerr", ind: 1)
  let modFn = g.fn
  try:
    g.collect(module)
    prog.settleAll()
    # methods first: a class is whole before the module's own code runs
    for cls in g.classes:
      for name in cls.cmethods.keys:
        if name notin cls.pyNames and g.methods.getOrDefault(cls.name & "." & name) == nil:
          continue
      for key, fi in g.methods:
        if fi.cls != cls: continue
        g.genFunction(fi)
        if fi.kind != fkCfunc and fi.name notin ["__getbuffer__", "__releasebuffer__"]:
          g.genWrapper(fi)
      g.genClass(cls, g.classNodes[cls.name])
    g.fn = modFn
    g.stmts(module.body)
  except CgenError as e:
    if e.msg.startsWith("("):
      raise newException(CgenError, pyFile & e.msg)
    raise
  let doc = docOf(module.body)
  let docConst = if doc.len > 0: g.konst('s', doc) else: ""
  # put the file together
  var body = g.top.join("\n\n")
  let execBody = modFn.body.join("\n")
  let everything = body & "\n" & execBody & "\n" & g.protos.join("\n")
  var o: seq[string]
  o.add "/* Generated by nimtocy from " & pyFile & "; do not edit. */"
  o.add runtimeH
  # what the modules it knows declare for C
  var foreign: seq[ClassInfo]
  for m in prog.order:
    if m != g.m:
      for d in m.cdecls: o.add d
  for d in g.m.cdecls: o.add d
  # classes: a base before what derives from it
  var ordered: seq[ClassInfo]
  proc place(c: ClassInfo) =
    if c in ordered: return
    if c.base != nil: place(c.base)
    ordered.add c
  for m in prog.order:
    for c in m.classes: place(c)
  # As Cython does: every class of every module this one cimports, however
  # indirectly, is imported when it starts, what a module cimports before
  # the module itself. (Packages whose modules import each other in a ring
  # come to rely on that order.)
  var reach, seen: seq[ModuleInfo]
  proc walk(m: ModuleInfo) =
    if m in seen: return
    seen.add m
    for d in m.deps: walk(d)
    if m != g.m: reach.add m
  walk(g.m)
  var needed: HashSet[string]
  for c in ordered:
    if c.defined: needed.incl c.mang
  for m in reach:
    for c in m.classes:
      var b = c
      while b != nil:
        needed.incl b.mang
        b = b.base
  for c in g.classes:
    var b = c.base
    while b != nil:
      needed.incl b.mang
      b = b.base
  for c in ordered:
    if c.mang notin needed: continue
    o.add g.classStructs(c)
    if c.defined:
      o.add "static struct __ntc_vt_" & c.mang & " __ntc_V_" & c.mang & ";"
      o.add "static __ntc_typeinfo __ntc_ti_" & c.mang & ";"
    else:
      o.add "static void *__ntc_VP_" & c.mang & ";"
  for c in g.classes:   # bases first, as the classes are made
    var chain: seq[ClassInfo]
    var b = c.base
    while b != nil:
      if not b.defined and b notin foreign: chain.add b
      b = b.base
    for i in countdown(chain.high, 0): foreign.add chain[i]
  let nBases = foreign.len
  for m in reach:
    for c in m.classes:
      if not c.defined and c notin foreign: foreign.add c
  # other modules' C functions and variables
  var imports: seq[string]
  var importedMods: OrderedTable[string, string]
  proc modVar(name: string): string =
    if name notin importedMods:
      importedMods[name] = "__ntc_im" & $importedMods.len
    importedMods[name]
  for m in prog.order:
    if m == g.m or m.builtin: continue
    for e in m.funcs:
      let pv = "__ntc_pf_" & e.c[8 .. ^1]
      if not usedIn(everything, pv): continue
      o.add "static " & cDecl(ptrTo(e.ty), pv) & ";"
      imports.add "  " & pv & " = (" & cDecl(ptrTo(e.ty)) & ")__ntc_import_c(" &
        modVar(m.name) & ", " & cstr(e.name) & ", " & cstr(cDecl(e.ty)) & ");"
      imports.add "  if (!" & pv & ") return -1;"
    for e in m.vars:
      let pv = "__ntc_pg_" & e.c[8 .. ^1]
      if not usedIn(everything, pv): continue
      o.add "static " & cDecl(ptrTo(e.ty), pv) & ";"
      imports.add "  " & pv & " = (" & cDecl(ptrTo(e.ty)) & ")__ntc_import_c(" &
        modVar(m.name) & ", " & cstr(e.name) & ", " & cstr(cDecl(e.ty)) & ");"
      imports.add "  if (!" & pv & ") return -1;"
  for e in g.modVars:
    o.add "static " & cDecl(e.ty, e.c) & ";"
  for e in g.m.vars:
    if e.home == g.m.name and e notin g.modVars:
      o.add "static " & cDecl(e.ty, e.c) & ";"
  o.add "/*__ntc_constants__*/"
  o.add g.protos
  o.add body
  # types
  o.add "static int __ntc_get_types(int bases) {"
  var typeLines: seq[string]
  for ci, c in foreign:
    let isBase = ci < nBases
    typeLines.add "  if (" & (if isBase: "bases" else: "!bases") & " && !" & tyVar(c) & ") {"
    typeLines.add "    PyObject *m = PyImport_ImportModule(" & cstr(c.module) & ");"
    typeLines.add "    if (!m) return -1;"
    typeLines.add "    " & tyVar(c) & " = __ntc_import_type(m, " & cstr(c.name) &
      ", sizeof(struct __ntc_o_" & c.mang & "), &" & offVar(c) & ", &__ntc_VP_" &
      c.mang & ");"
    typeLines.add "    Py_DECREF(m);"
    typeLines.add "    if (!" & tyVar(c) & ") return -1;"
    typeLines.add "  }"
  o.add typeLines
  o.add "  return 0;\n}"
  o.add "static int __ntc_init_types(void) {"
  var placed: seq[ClassInfo]
  proc initClass(c: ClassInfo) =
    if c in placed or not c.defined: return
    if c.base != nil: initClass(c.base)
    placed.add c
    o.add g.classInit(c)
  for c in g.classes: initClass(c)
  for e in g.m.funcs:
    if e.home != g.m.name: continue
    if e.name notin g.funcs:
      fail pyFile & ": `" & e.name & "` is declared in the .pxd, but not defined"
    o.add "  if (__ntc_export(" & cstr(e.name) & ", (void *)" & e.c & ", " &
      cstr(cDecl(e.ty)) & ") < 0) return -1;"
  for e in g.m.vars:
    if e.home != g.m.name: continue
    o.add "  if (__ntc_export(" & cstr(e.name) & ", (void *)&" & e.c & ", " &
      cstr(cDecl(e.ty)) & ") < 0) return -1;"
  o.add "  return 0;\n}"
  o.add "static int __ntc_import_others(void) {"
  if importedMods.len > 0:
    o.add "  PyObject *" & toSeq(importedMods.values).mapIt(it & " = NULL").join(", *") & ";"
  for name, v in importedMods:
    o.add "  " & v & " = PyImport_ImportModule(" & cstr(name) & ");"
    o.add "  if (!" & v & ") return -1;"
  o.add imports
  for v in importedMods.values: o.add "  Py_DECREF(" & v & ");"
  o.add "  return 0;\n}"
  # the module's own code
  o.add "static int __ntc_exec(PyObject *__ntc_module) {"
  o.add "  int __ntc_ln = 0;"
  o.add "  int __ntc_r = 0;"
  for d in modFn.decls: o.add "  " & d
  o.add "  if (__ntc_start(__ntc_module, " & cstr(pyFile) & ") < 0) return -1;"
  o.add "  if (__ntc_make_consts(__ntc_consts) < 0) return -1;"
  o.add "/*__ntc_setup__*/"
  o.add "  if (__ntc_get_types(1) < 0) return -1;"
  o.add "  if (__ntc_init_types() < 0) return -1;"
  o.add "  if (__ntc_get_types(0) < 0) return -1;"
  o.add "  if (__ntc_import_others() < 0) return -1;"
  if doc.len > 0:
    o.add "  if (PyDict_SetItemString(__ntc_d, \"__doc__\", " & docConst &
      ") < 0) return -1;"
  o.add execBody
  let tests = g.testDict(module)
  if tests.len > 0: o.add tests
  o.add "  return 0;"
  o.add "  __ntc_Lret:;"
  o.add "  return 0;"
  o.add "  __ntc_Lerr:;"
  for t in modFn.objTmps: o.add "  Py_XDECREF(" & t & ");"
  o.add "  __ntc_traceback(\"<module>\", __ntc_ln);"
  o.add "  return -1;\n}"
  let short = modName.split('.')[^1]
  o.add "PyABIInfo_VAR(__ntc_abi);"
  o.add "static PySlot __ntc_module_slots[] = {"
  o.add "  PySlot_STATIC_DATA(Py_mod_name, " & cstr(modName) & "),"
  o.add "  PySlot_DATA(Py_mod_abi, &__ntc_abi),"
  o.add "  PySlot_FUNC(Py_mod_exec, __ntc_exec),"
  o.add "  PySlot_DATA(Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED),"
  o.add "  PySlot_DATA(Py_mod_gil, Py_MOD_GIL_NOT_USED),"
  o.add "  PySlot_END\n};"
  o.add "PyMODEXPORT_FUNC PyModExport_" & short & "(void) { return __ntc_module_slots; }"
  var k: seq[string]
  if g.consts.len > 0:
    k.add "static PyObject *" & toSeq(g.consts.values).join(", *") & ";"
  k.add "static __ntc_const __ntc_consts[] = {"
  for d in g.constDefs: k.add "  " & d
  k.add "  {NULL, 0, NULL, 0}\n};"
  result = o.join("\n").replace("/*__ntc_constants__*/", k.join("\n")).replace(
    "/*__ntc_setup__*/", g.setup.mapIt("  " & it).join("\n")) & "\n"
  # (constants named while the file was put together)
  if "__ntc_consts[] = {" in result and g.consts.len > 0: discard
