# Included by rules.nim: see there. The rules of `{.raises.}`, of a
# class's procs and their names, and of the hooks' names.
#
# Nim's own checker has already enforced `{.raises.}` where Nim sees an
# exception: what a `raise` raises, what a proc or `method` declares or is
# inferred to raise, a call through a proc type. What it can't see is
# Python's: cy.nim's procs, which have no body, raise nothing to Nim, but
# what they do may raise any Python exception. A proc that lists what it
# raises, and not `Exception`, must catch those: one of `{.raises: [].}`
# would report them as unraisable (Cython's `noexcept`), and a caller,
# trusting its list, would not expect them.

type RaiseEffect = object
  ## Where a proc's body may raise a Python exception, not caught there:
  ## what it does (`why`), or a call of a proc of the run (`callee`) that
  ## may raise one in turn.
  node: PNode
  why: string
  callee: PSym

var raiseRun: Run
  ## the run that `raiseEffects` are of
var raiseEffects: Table[int, seq[RaiseEffect]]
  ## each proc's, by its symbol's id, in the order of its source

const pyHookNames = ["name", "qualname", "module", "doc", "dict", "class",
  "bases", "mro", "slots", "annotations", "file", "all", "version", "wrapped",
  "self", "func", "traceback", "cause", "context", "weakref",
  "init", "new", "init_subclass", "set_name", "class_getitem",
  "instancecheck", "subclasscheck",
  "getattr", "getattribute", "setattr", "delattr", "dir", "get", "set",
  "delete",
  "call", "enter", "exit", "iter", "next", "reversed", "len", "length_hint",
  "getitem", "setitem", "delitem", "missing", "contains",
  "await", "aiter", "anext", "aenter", "aexit",
  "eq", "ne", "lt", "le", "gt", "ge", "hash", "bool", "repr", "str", "format",
  "bytes", "fspath", "sizeof", "index", "int", "float", "complex", "round",
  "trunc", "floor", "ceil", "neg", "pos", "abs", "invert",
  "reduce", "reduce_ex", "getstate", "setstate", "getnewargs",
  "getnewargs_ex",
  "getbuffer", "releasebuffer", "buffer", "release_buffer", "dlpack",
  "dlpack_device",
  # (`=cinit`, `=destroy` and `=del` are a class's own)
  "cinit", "destroy", "del"]
  ## Python's special names, `=x` for `__x__` (with the binary operators'
  ## `=add`, `=radd`, `=iadd` and so on: see `isPyHook`)

const pyBinaryHooks = ["add", "sub", "mul", "matmul", "truediv", "floordiv",
  "mod", "divmod", "pow", "lshift", "rshift", "and", "or", "xor"]

const nimOwnHooks = ["copy", "sink", "dup", "wasmoved", "trace", "deepcopy"]
  ## Nim's own hooks (lower case, without `_`), which have no runtime here

proc isPyHook(x: string): bool =
  x in pyHookNames or x in pyBinaryHooks or
    x.len > 1 and x[0] == 'r' and x[1 .. ^1] in pyBinaryHooks or
    x.len > 1 and x[0] == 'i' and x[1 .. ^1] in pyBinaryHooks and
      x != "idivmod"

proc hookKey(x: string): string =
  ## A name as Nim compares it, past its first letter: without `_`, and
  ## in lower case.
  x.replace("_", "").toLowerAscii

proc placed(e: var Emitter; n: PNode): PNode =
  ## `n`, at the source's column, where the checker's copy of its line is
  ## not the source's (`proc f(): T = x` is `result = (...; x)` there): where
  ## the text at its column is found in the source's line, or the line's
  ## start.
  result = n
  if n == nil: return
  let path = toFullPath(e.conf, n.info.fileIndex)
  let line = n.info.line.int
  if path notin e.sources or path notin e.lines or
      line notin 1 .. min(e.sources[path].len, e.lines[path].len):
    return
  let copy = e.sources[path][line - 1]
  let (file, at) = e.lines[path][line - 1]
  if file notin e.sourceLines:
    e.sourceLines[file] = (try: readFile(file).splitLines except IOError: @[])
  if at notin 1 .. e.sourceLines[file].len: return
  let src = e.sourceLines[file][at - 1]
  if src == copy: return
  let col = n.info.col.int
  var found = -1
  if col in 0 ..< copy.len:
    let rest = copy[col .. ^1]
    var k = min(rest.len, 12)
    while k > 0 and found < 0:
      found = src.find(rest[0 ..< k])
      dec k
  if found < 0:
    found = 0
    while found < src.len and src[found] == ' ': inc found
  result = newNodeI(nkEmpty, n.info)
  result.info.col = int16(found)

# ---------------------------------------------------------------------------
# classes, as the rules see them (without noting another module's class as
# one the module uses, as `classOfType` does)

proc ruleClass(run: Run; t: PType): ClassInfo =
  ## The class of the run that `t` is, or nil.
  if t == nil: return nil
  var s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind == tyRef: s = s.elementType.skipTypes({tyGenericInst, tyAlias})
  if s.kind != tyObject: return nil
  run.classByObj.getOrDefault(s.id)

proc selfClass(run: Run; s: PSym): ClassInfo =
  ## The class that `s` is a method of: its first parameter is `self`.
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return nil
  if t.n[1].sym.name.s != "self": return nil
  ruleClass(run, t.n[1].sym.typ)

proc typeClass(run: Run; s: PSym): ClassInfo =
  ## The class that `s` is a static or class method of: its first
  ## parameter is the class (`typedesc[C]`).
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return nil
  let pt = t.n[1].sym.typ.skipTypes({tyAlias, tyVar})
  if isPyClassOf(pt): return ruleClass(run, pt.firstGenericParam)
  if pt.kind == tyTypeDesc and pt.len > 0: return ruleClass(run, pt.elementType)

proc isSetterName(name: string): bool =
  ## `level=`, a property's setter (not `[]=`, nor an operator).
  name.len > 1 and name[^1] == '=' and name[^2] in IdentChars and
    name[0] != '='

proc isDefLike(s: PSym): bool =
  ## Whether a class's proc is Python's too: a `def` (or `cpdef`) proc, or
  ## a property.
  s.hasPragma(["def", "py", "cpdef", "property"])

proc memberName(s: PSym): string =
  ## The name Python has for a class's proc: `__getitem__` of `[]`.
  let special = specialName(s)
  if special.len > 0: special
  elif isSetterName(s.name.s): s.name.s[0 .. ^2]
  else: s.name.s

proc shownName(s: PSym): string =
  ## A proc's name as written, and as Python sees it where that differs:
  ## `` `[]` (__getitem__) ``.
  let special = specialName(s)
  if special.len > 0: "`" & s.name.s & "` (" & special & ")"
  else: "`" & s.name.s & "`"

proc classProcs(e: Emitter): Table[int, seq[PSym]] =
  ## The run's procs that are members of a class, by the class's object's
  ## id: its methods, its Python methods and special methods, its
  ## properties.
  for s in e.run.methodProcs:
    if s.kind notin {skProc, skFunc, skMethod}: continue
    if s.kind != skMethod and not isDefLike(s) and specialName(s).len == 0:
      continue
    let c = selfClass(e.run, s)
    if c != nil: result.mgetOrPut(c.obj.id, @[]).add s

# ---------------------------------------------------------------------------
# what a proc's body may raise of Python's

proc isAnyException(t: PType): bool =
  ## Whether `except` of `t` catches every exception of Python's.
  if t == nil: return false
  let s = t.skipTypes({tyTypeDesc, tyAlias, tyGenericInst, tyRef})
  s.sym != nil and s.sym.name.s in ["Exception", "CatchableError", "BaseException"]

proc catchesAll(branch: PNode): bool =
  ## Whether an `except` branch catches every exception of Python's: a
  ## bare one, or one of `Exception`.
  if branch.len == 1: return true
  for i in 0 ..< branch.len - 1:
    var c = branch[i]
    if c.kind == nkInfix and c.len == 3: c = c[1]   # (`except E as e`)
    if c.typ != nil and isCaughtAs(c.typ):
      for k in caughtClasses(branch[^1]):
        if isAnyException(k.typ): return true
    elif isAnyException(c.typ): return true

const opStart = {'+', '-', '*', '/', '<', '>', '=', '!', '%', '&', '|', '^',
  '~', '@', '$'}

const quietCApi = ["Py_INCREF", "Py_DECREF", "Py_XINCREF", "Py_XDECREF",
  "Py_CLEAR", "Py_IsInitialized", "PyCapsule_IsValid", "PyErr_Occurred",
  "PyErr_Clear", "PyErr_Display", "PyErr_Print", "PyErr_PrintEx",
  "PyErr_Fetch", "PyGILState_Ensure", "PyGILState_Release",
  "PyBuffer_Release", "PyMem_Free", "PyObject_Free", "PyBytes_AS_STRING",
  "PyBytes_GET_SIZE", "PyTuple_GET_SIZE", "PyList_GET_SIZE",
  "PyTuple_GET_ITEM", "PyList_GET_ITEM", "PyObject_TypeCheck"]
  ## C-API functions that report no exception (as Cython declares them)

proc pyArg(n: PNode): bool =
  ## Whether `n` is a Python value (not nil, nor a closure, nor a
  ## literal, which is a constant).
  var n = n
  while n != nil and n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and
      n.len == 2:
    n = n[1]
  if n == nil or n.typ == nil or n.kind == nkNilLit or
      n.kind in {nkStrLit .. nkTripleStrLit, nkCallStrLit}:
    return false
  let t = n.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent})
  isPy(n.typ) and t.kind notin {tyProc, tyNil}

proc pyWhy(n: PNode; c: PSym): string =
  ## What a call of cy.nim's proc `c` does that may raise, or "".
  # (`x of T`, a type test, raises nothing, as the translator had it)
  if noRaise(c) or c.name.s in quietCApi or c.name.s == "pyIsInstance":
    return ""
  var anyPy = false
  for i in 1 ..< n.len:
    if n[i].kind == nkNilLit: return ""   # (`x == nil`, `x != nil`)
    if pyArg(n[i]): anyPy = true
  case c.kind
  of skConverter:
    if not anyPy or n.typ == nil: return ""   # (making an object of a C value)
    let t = n.typ.skipTypes({tyGenericInst, tyAlias, tyRange})
    if t.kind == tyBool: "the truth of a Python value"
    elif t.kind == tyTuple: "unpacking a Python value"
    else: "taking a Python value as " & typeToString(n.typ)
  of skIterator:
    if anyPy: "iterating a Python object" else: ""
  else:
    if not anyPy: return ""   # (of C values: making an object of them)
    let name = c.name.s
    if name == "pyUnpack": "unpacking a Python value"
    elif name == "pyMadeBy": "constructing a Python object"
    elif name in ["[]", "[]="]: "indexing a Python object"
    elif name in ["pyGetAttr", "pySetAttr"]: "an attribute of a Python object"
    elif name in ["div", "mod", "shl", "shr", "and", "or", "xor", "not",
        "in", "notin"] or name.len > 0 and name[0] in opStart and
        not (name.len > 1 and name[0] == '=' and name[1] in Letters):
      "`" & name & "` on a Python value"
    else: "a call into Python"

proc raiseWalk(e: Emitter; n: PNode; caught: bool; acc: var seq[RaiseEffect]) =
  ## The places of `n` that may raise a Python exception, unless `caught`.
  if n == nil: return
  case n.kind
  of nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkMethodDef,
      nkConverterDef, nkTemplateDef, nkMacroDef, nkTypeSection,
      nkConstSection, nkPragma, nkType, nkCommentStmt:
    return
  of nkTryStmt:
    var all = false
    for i in 1 ..< n.len:
      if n[i].kind == nkExceptBranch and catchesAll(n[i]): all = true
    e.raiseWalk(n[0], caught or all, acc)
    for i in 1 ..< n.len:
      if n[i].len > 0: e.raiseWalk(n[i][^1], caught, acc)
    return
  of nkIdentDefs:
    # (`let (a, b) = x` of an object, which the checker unpacks: at the
    # `let`, where its copy of the line has the source's column)
    if not caught and n.len == 3 and n[2].kind in nkCallKinds and
        cyName(n[2]) == "pyUnpack":
      acc.add RaiseEffect(node: n[0], why: "unpacking a Python value")
      for i in 1 ..< n[2].len: e.raiseWalk(n[2][i], caught, acc)
      return
  of nkPragmaBlock:
    # (`{.cast(raises: [...]).}:`, whose code Nim does not check either)
    for p in n[0]:
      if p.kind == nkCast or p.kind == nkExprColonExpr and p[0].kind == nkCast:
        return
  of nkCallKinds:
    if not caught and n[0].kind == nkSym:
      let c = n[0].sym
      if fromCy(c):
        let why = pyWhy(n, c)
        if why.len > 0: acc.add RaiseEffect(node: n, why: why)
      elif pragmaArg(c, "raises") != nil or c.kind == skMethod:
        discard   # (Nim's checker knows what it raises)
      elif sfImportc in c.flags:
        # (a C function's object: NULL when it raised)
        if isPy(c.typ.returnType):
          acc.add RaiseEffect(node: n, why: "a call of " & c.name.s &
            ", which may raise Exception")
      elif specialName(c).len > 0 and selfClass(e.run, c) != nil and
          not selfClass(e.run, c).final or e.pyMethodClass(c) != nil:
        # (Python's call, which finds a subclass's method)
        acc.add RaiseEffect(node: n, why: "a call of " & c.name.s &
          ", which may raise Exception")
      elif c.ast != nil and c.ast.len > bodyPos and
          c.ast[bodyPos].kind != nkEmpty and e.homeFile(c) in e.run.modules:
        acc.add RaiseEffect(node: n, callee: c)
  else: discard
  for i in 0 ..< n.safeLen: e.raiseWalk(n[i], caught, acc)

proc effectsOf(e: Emitter; s: PSym): seq[RaiseEffect] =
  if s.id notin raiseEffects:
    var acc: seq[RaiseEffect]
    if s.ast != nil and s.ast.len > bodyPos: e.raiseWalk(s.ast[bodyPos], false, acc)
    raiseEffects[s.id] = acc
  raiseEffects[s.id]

proc raisesNames(s: PSym): seq[string] =
  ## The names `{.raises: [...].}` lists.
  for x in pragmaArg(s, "raises"):
    var x = x
    if x.kind == nkDotExpr: x = x[1]
    result.add(case x.kind
      of nkSym: x.sym.name.s
      of nkIdent: x.ident.s
      else: renderTree(x))

proc checkPyRaises(e: var Emitter) =
  ## Each proc that lists what it raises, and not `Exception`, must not let
  ## a Python exception out (see above). As the translator did, the first
  ## place of each is told.
  if raiseRun != e.run:
    raiseRun = e.run
    raiseEffects.clear()
  var checked: seq[PSym]
  for s in e.procs:
    checked.add s
    checked.add e.nested.getOrDefault(s.id)
  var todo: seq[PSym]
  for s in checked:
    let r = pragmaArg(s, "raises")
    if r == nil or r.kind != nkBracket: continue
    if raisesNames(s).anyIt(it in ["Exception", "CatchableError", "BaseException"]):
      continue
    todo.add s
  if todo.len == 0: return
  # The procs they call, however indirectly: those that may raise one.
  var reach: seq[PSym]
  var seen: HashSet[int]
  var stack = todo
  while stack.len > 0:
    let s = stack.pop
    if s.id in seen: continue
    seen.incl s.id
    reach.add s
    for ef in e.effectsOf(s):
      if ef.callee != nil: stack.add ef.callee
  var raising: HashSet[int]
  var changed = true
  while changed:
    changed = false
    for s in reach:
      if s.id in raising: continue
      for ef in e.effectsOf(s):
        if ef.why.len > 0 or ef.callee.id in raising:
          raising.incl s.id
          changed = true
          break
  for s in todo:
    for ef in e.effectsOf(s):
      if ef.why.len == 0 and ef.callee.id notin raising: continue
      var why = ef.why
      if why.len == 0:
        let name = ef.callee.name.s
        why = (if isSetterName(name): "property setter " & name[0 .. ^2]
               else: "a call of " & name) & ", which may raise Exception"
      e.report(e.placed(ef.node), "`" & s.name.s & "` may raise Exception here (" & why &
        "), which its {.raises: [" & raisesNames(s).join(", ") &
        "].} does not allow; catch it with try/except, or list it")
      break

proc checkImportedRaises(e: var Emitter) =
  ## An imported C function raises only by an error value, which it says.
  for s in e.symbols:
    if s.kind != skProc or sfImportc notin s.flags or s.ast == nil: continue
    let r = pragmaArg(s, "raises")
    if r == nil or r.kind != nkBracket or r.len == 0: continue
    if s.hasPragma(["exceptval", "exceptvalCheck"]): continue
    e.report(s.ast, "an imported C function can report an exception only " &
      "through an error value: add {.exceptval: v.} (or exceptvalCheck), " &
      "or declare {.raises: [].}")

# ---------------------------------------------------------------------------
# a class's procs

proc checkMembers(e: var Emitter) =
  ## Python has one attribute of a name in a class, where Nim has
  ## overloads; and Python finds a name as it is spelled.
  let members = e.classProcs()
  for c in e.classes:
    var own: seq[PSym]
    for s in members.getOrDefault(c.obj.id):
      if e.homeFile(s) == e.ownFile and s.id notin e.twinOf: own.add s
    var at: Table[int, int]
    for s in own: at[s.id] = e.srcLine(s.info)
    own.sort(proc (a, b: PSym): int = cmp(at[a.id], at[b.id]))
    for i, s in own:
      let name = memberName(s)
      let special = name.len > 4 and name.startsWith("__") and name.endsWith("__")
      var clash = false
      for m in own[0 ..< i]:
        if isSetterName(m.name.s) != isSetterName(s.name.s): continue
        let mName = memberName(m)
        let mSpecial = mName.len > 4 and mName.startsWith("__") and mName.endsWith("__")
        let sameOut = mName == name
        let sameNim = not special and not mSpecial and
          cmpIgnoreStyle(m.name.s, s.name.s) == 0
        if not (sameOut or sameNim): continue
        let at = "class " & c.name & " already has " & shownName(m) &
          ", at line " & $e.srcLine(m.info)
        if special and sameOut:
          e.report(s.ast, at & "; Python has one " & name & " per class, so " &
            "merge them into one proc")
        elif m.name.s != s.name.s:
          e.report(s.ast, at & " (to Nim, `" & m.name.s & "` and `" & s.name.s &
            "` are one name); Python has no overloads, so rename one")
        else:
          e.report(s.ast, at & "; Python has no overloads, so rename one")
        clash = true
        break
      if clash: continue
      if not isSetterName(s.name.s):
        var field = false
        for f in c.fields:
          if cmpIgnoreStyle(f.name.s, name) == 0: field = true
        if field:
          e.report(s.ast, "class " & c.name & " has a field " & name &
            "; a method of that name would hide it, so rename one")
          continue
      # A subclass's proc must be spelled as its base's: Python sees two
      # names where Nim sees one.
      if special: continue
      var b = c.base
      block spelled:
        while b != nil:
          for m in members.getOrDefault(b.obj.id):
            let mName = memberName(m)
            if isSetterName(m.name.s) == isSetterName(s.name.s) and
                not (mName.len > 4 and mName.startsWith("__") and mName.endsWith("__")) and
                cmpIgnoreStyle(m.name.s, s.name.s) == 0 and m.name.s != s.name.s:
              e.report(s.ast, shownName(s) & " overrides " & shownName(m) &
                " of " & b.name & "; spell it as the base does, the name " &
                "Python sees")
              break spelled
          b = b.base

proc checkStaticOverrides(e: var Emitter) =
  ## Nim calls a class's proc by the type its caller declares: a subclass's
  ## proc (or property) of the name of a base class's would never be reached
  ## through the base, though Python's calls reach it.
  let members = e.classProcs()
  for s in e.procs:
    if s.kind != skProc or not isDefLike(s) or specialName(s).len > 0 or
        s.name.s.startsWith("=") or isSetterName(s.name.s) or s.id in e.twinOf:
      continue
    let c = selfClass(e.run, s)
    if c == nil or c.base == nil: continue
    var b = c.base
    var found: PSym = nil
    while b != nil and found == nil:
      for m in members.getOrDefault(b.obj.id):
        if m.kind == skProc and isDefLike(m) and specialName(m).len == 0 and
            not isSetterName(m.name.s) and cmpIgnoreStyle(m.name.s, s.name.s) == 0:
          found = m
          break
      b = b.base
    if found == nil: continue
    let base = c.base.name
    if s.hasPragma(["property"]):
      e.report(s.ast, "property " & s.name.s & " of class " & c.name &
        " has the name of a property of a base class, " & base &
        ", which Nim's reads through the base would run instead; have " &
        base & "'s call a `method` that " & c.name & " overrides, or rename one")
    else:
      e.report(s.ast, "proc " & s.name.s & " of class " & c.name &
        " has the name of a proc of a base class, " & base &
        ", which Nim's calls through the base would run instead; declare " &
        "both with `method` to override it, or rename one")

proc checkHooks(e: var Emitter) =
  ## `=x` is Python's `__x__` for its special names; an extension type has
  ## no `__new__`.
  for s in e.symbols:
    if s.kind notin {skProc, skFunc, skMethod, skIterator, skConverter}: continue
    let name = s.name.s
    if name == "=new" and typeClass(e.run, s) != nil:
      e.report(s.ast, "`=new` is a Python class's (`{.pyclass.}`): Cython " &
        "has no `__new__` for an extension type; use `=cinit`")
      continue
    if name.len < 2 or name[0] != '=' or name[1] notin Letters: continue
    let x = name[1 .. ^1]
    if isPyHook(x): continue
    if hookKey(x) in nimOwnHooks:
      e.report(newNodeI(nkEmpty, s.info), "`" & name & "` is Nim's own hook, which has no " &
        "runtime here")
      continue
    for h in pyHookNames:
      if hookKey(h) == hookKey(x):
        e.report(newNodeI(nkEmpty, s.info), "`" & name & "` is not one of Python's special " &
          "names; write `=" & h & "`, as Python spells it")
        break

proc checkRaisesRules(e: var Emitter) =
  e.checkPyRaises()
  e.checkImportedRaises()
  e.checkMembers()
  e.checkStaticOverrides()
  e.checkHooks()
