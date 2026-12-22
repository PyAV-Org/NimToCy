# Included by emit.nim: extension types, a module's `ref object`s, as
# Cython's `cdef class`es.
#
# Each type is a heap type made from a spec when the module starts. Its
# layout is opaque, as abi3t has it: a class's own fields are a struct at
# an offset that is known once the type is made (`__ntc_D_<class>(o)`),
# after its base's. A field that holds an object holds a reference (None
# to start with), which the garbage collector is shown.

proc classOfType(e: Emitter; t: PType): ClassInfo =
  ## The class of the run's that `t` is (its `ref`, or its object), or nil.
  ## Another module's, with its bases, is one this module uses (`foreign`).
  if t == nil: return nil
  var s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind == tyRef: s = s.elementType.skipTypes({tyGenericInst, tyAlias})
  if s.kind != tyObject: return nil
  result = e.run.classByObj.getOrDefault(s.id)
  var c = result
  while c != nil and e.foreign != nil:
    # (each of its bases another module's: one this module uses too)
    if c.home != e.modName: e.foreign[c.obj.id] = c
    c = c.base

proc classValue(e: Emitter; t: PType): ClassInfo =
  ## The class that a `PyClassOf[C]` is, the checker's name for `C` as a
  ## value (`CPyClass`), if `C` is one of the module's; else nil.
  if t == nil: return nil
  let s = t.skipTypes({tyAlias})
  if s.kind != tyGenericInst or s.genericHead.sym == nil or
      s.genericHead.sym.name.s != "PyClassOf":
    return nil
  e.classOfType(s.firstGenericParam)

proc fieldClass(e: Emitter; t: PType; f: PSym): ClassInfo =
  ## The class that declares the field `f` of `t`'s class, or nil.
  var c = e.classOfType(t)
  while c != nil:
    for g in c.fields:
      if g.id == f.id: return c
    c = c.base

proc fieldAccess(e: Emitter; cls: ClassInfo; o: string; f: PSym): string =
  "__ntc_D_" & cls.mang & "(" & o & ")->" & fieldName(f)

proc pyClassOf(e: Emitter; t: PType): PyClassInfo

proc classObj(e: var Emitter; t: PType; n: PNode): string =
  ## A class as a C value: one of the module's, Python's builtin or one of
  ## its exceptions.
  var a = t.skipTypes({tyTypeDesc})
  while a != nil:
    if a.sym != nil and e.sourceName(a.sym.name.s) in e.literals:
      return "__ntc_lit_" & mangle(e.sourceName(a.sym.name.s))   # (see `literals`)
    if a.kind notin {tyAlias, tyGenericInst}: break
    a = a.skipModifier
  let t = t.skipTypes({tyTypeDesc, tyGenericInst, tyAlias})
  let c = e.classOfType(t)
  if c != nil: return c.tyVar
  let pc = e.pyClassOf(t)
  if pc != nil: return pc.tyVar
  let b = builtinOf(t)
  if b.len > 0: return typeObj(b)
  let tn = typeToString(t.skipTypes({tyAlias}))
  if tn in classValues: return "(PyObject *)&" & classValues[tn]
  if t.sym != nil and t.sym.name.s in e.pyImports:
    return "__ntc_py_" & mangle(t.sym.name.s)   # (a Python module's)
  e.excClass(t, n)

proc typeTest(e: Emitter; t: PType): (string, bool) =
  ## What an object of `t` is checked as, and whether exactly (a builtin,
  ## as Cython checks one): ("", false) for any object.
  let c = e.classOfType(t)
  if c != nil: return (c.tyVar, false)
  let b = builtinOf(t)
  if b.len > 0: return (typeObj(b), true)
  ("", false)

proc checked(e: var Emitter; o: string; t: PType; n: PNode) =
  ## `o`, taken for a `t`, checked as Cython checks it (None passes).
  let (tp, exact) = e.typeTest(t)
  if tp.len > 0:
    e.chk((if exact: "__ntc_exacttest(" else: "__ntc_typetest(") & o & ", " &
      tp & ") < 0", n)

proc pyClassOf(e: Emitter; t: PType): PyClassInfo =
  ## The Python class of the module's that `t` is, or nil.
  if t == nil: return nil
  var s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind == tyRef: s = s.elementType.skipTypes({tyGenericInst, tyAlias})
  if s.kind != tyObject: return nil
  e.pyClassByObj.getOrDefault(s.id)

proc pyMethodClass(e: Emitter; s: PSym): PyClassInfo =
  ## The Python class `s` is a method of (its first parameter is `self`).
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return nil
  if t.n[1].sym.name.s != "self": return nil
  e.pyClassOf(t.n[1].sym.typ)

proc findDeclared(e: var Emitter; source: PNode) =
  ## The names the module's source declares at its top: its types,
  ## variables, constants and procs (see `sourceName`).
  proc identOf(n: PNode): string =
    var n = n
    while n.kind in {nkPostfix, nkPragmaExpr} and n.len > 0:
      n = if n.kind == nkPostfix: n[1] else: n[0]
    if n.kind == nkAccQuoted:   # (`` `=getattr` ``: its parts, joined)
      for part in n:
        if part.kind == nkIdent: result.add part.ident.s
    elif n.kind == nkIdent: result = n.ident.s
  proc walk(e: var Emitter; n: PNode) =
    case n.kind
    of nkStmtList, nkStmtListExpr, nkWhenStmt, nkElifBranch, nkElse:
      for c in n: e.walk(c)
    of nkTypeSection:
      for d in n:
        if d.kind == nkTypeDef: e.declared.incl identOf(d[0])
    of nkLetSection, nkVarSection, nkConstSection:
      for d in n:
        if d.kind in {nkIdentDefs, nkConstDef}:
          for k in 0 ..< d.len - 2: e.declared.incl identOf(d[k])
    of nkProcDef, nkFuncDef: e.declared.incl identOf(n[namePos])
    else: discard
  e.walk(source)

proc sourceName(e: Emitter; name: string): string =
  ## The name the source gives what the checker renamed, `FlagsIn14`, as
  ## the modules of an import cycle, which it reads as one, declare it
  ## alike: Python's name for it.
  result = name
  if name in e.declared: return
  var i = name.len
  while i > 0 and name[i - 1] in Digits: dec i
  if i < name.len and i >= 2 and name[i - 2 ..< i] == "In" and name[0 ..< i - 2] in e.declared:
    return name[0 ..< i - 2]

const typingValues = ["get_args", "get_origin", "get_type_hints", "cast",
  "overload", "final", "NamedTuple", "TypedDict", "NewType", "TypeVar"]
  ## (typing's names that a module uses as values: the rest are its types)

proc findPyImports(e: var Emitter; source: PNode) =
  ## `from py/m import x` (and `x as y`): Python's, which the checker reads
  ## as `PyObject`s, so they are the source's to tell.
  proc path(n: PNode): string =
    case n.kind
    of nkIdent: n.ident.s
    of nkAccQuoted: (if n.len > 0: path(n[0]) else: "")
    of nkInfix: path(n[1]) & "/" & path(n[2])
    of nkPrefix: path(n[1])
    else: ""
  var procLine = 0
  proc walk(e: var Emitter; n: PNode; local = false) =
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef} and
        n.len > bodyPos:
      let outer = procLine
      procLine = n[namePos].info.line.int
      e.walk(n[bodyPos], true)   # (an import in a proc: made as it runs)
      procLine = outer
      return
    if n.kind in {nkImportStmt, nkFromStmt, nkImportExceptStmt} and not local:
      # (a module of the run that this one imports, as Cython's cimport)
      for i in 0 ..< (if n.kind == nkImportStmt: n.len else: 1):
        var it = n[i]
        if it.kind == nkInfix and it.len == 3 and path(it[0]) == "as": it = it[1]
        let full = path(it)
        if full.len > 0 and not full.startsWith("py/"):
          let dotted = full.replace("/", ".")
          for m in e.run.modules.values:
            if m == dotted and m != e.modName and m notin e.run.deps.getOrDefault(e.modName):
              e.run.deps.mgetOrPut(e.modName, @[]).add m
    if n.kind == nkFromStmt and n.len > 1:
      let full = path(n[0])
      if not full.startsWith("py/"): return
      let module = full[3 .. ^1].replace("/", ".")
      if module.startsWith("cython"): return
      for i in 1 ..< n.len:
        var name, localName = ""
        if n[i].kind == nkInfix and n[i].len == 3 and path(n[i][0]) == "as":
          (name, localName) = (path(n[i][1]), path(n[i][2]))
        else:
          name = path(n[i])
          localName = name
        if name.len > 0 and (module != "typing" or name in typingValues):
          if local:
            e.localPyImports[localName] = (module, name)
            e.importedIn.incl (procLine, localName)
          else: e.pyImports[localName] = (module, name)
    elif local:
      for i in 0 ..< n.safeLen: e.walk(n[i], true)
    elif n.kind in {nkStmtList, nkStmtListExpr}:
      for c in n: e.walk(c)
  e.walk(source)

proc findLiterals(e: var Emitter; source: PNode) =
  ## `let T = Literal["a", "b"]` of the module's: a Python global, which
  ## the checker makes a type (see `literals`).
  if source.kind != nkStmtList: return
  for n in source:
    if n.kind notin {nkLetSection, nkVarSection, nkConstSection}: continue
    for d in n:
      if d.kind != nkIdentDefs or d.len != 3: continue
      let v = d[2]
      if v.kind != nkBracketExpr or v.len < 2 or v[0].kind != nkIdent or
          v[0].ident.s != "Literal":
        continue
      var items: seq[string]
      for i in 1 ..< v.len:
        if v[i].kind notin {nkStrLit .. nkTripleStrLit}: items.setLen 0; break
        items.add v[i].strVal
      var name = d[0]
      while name.kind in {nkPostfix, nkPragmaExpr} and name.len > 0:
        name = if name.kind == nkPostfix: name[1] else: name[0]
      if items.len > 0 and name.kind == nkIdent:
        e.literals[name.ident.s] = items
        e.globals.add "static PyObject *__ntc_lit_" & mangle(name.ident.s) & ";"

proc findDocs(e: var Emitter; source: PNode) =
  ## The doc comments, as the translator reads them: the module's first
  ## statement, a proc's body's first, the comment of a class's fields and
  ## of each field.
  if source.kind == nkStmtList and source.len > 0 and source[0].kind == nkCommentStmt:
    e.moduleDoc = source[0].comment.strip
  proc ident(n: PNode): string =
    var n = n
    while n.kind in {nkPostfix, nkPragmaExpr, nkAccQuoted} and n.len > 0:
      n = if n.kind == nkPostfix: n[1] else: n[0]
    if n.kind == nkIdent: n.ident.s else: ""
  proc walk(e: var Emitter; n: PNode) =
    case n.kind
    of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef:
      let body = n[bodyPos]
      if body.kind == nkStmtList and body.len > 0 and body[0].kind == nkCommentStmt:
        e.docs[n[namePos].info.line.int] = body[0].comment.strip
    of nkTypeDef:
      let name = ident(n[0])
      var obj = n[^1]
      if obj.kind == nkRefTy and obj.len > 0: obj = obj[0]
      if obj.kind == nkObjectTy and obj.len > 2 and obj[2].kind == nkRecList:
        if obj[2].comment.len > 0: e.classDocs[name] = obj[2].comment.strip
        for f in obj[2]:
          if f.kind == nkIdentDefs and f.comment.len > 0:
            for i in 0 ..< f.len - 2:
              e.classDocs[name & "." & ident(f[i])] = f.comment.strip
    else:
      for c in n: e.walk(c)
  e.walk(source)

proc docOf(e: Emitter; s: PSym): string =
  ## `s`'s doc comment; a property's says what it is, as the translator's
  ## does (`:type:`).
  result = e.docs.getOrDefault(e.srcLine(s.info))
  if result.len > 0 and s.hasPragma(["property"]) and not s.name.s.endsWith("=") and
      ":type:" notin result:
    let ret = s.typ.returnType
    let ty = if ret.skipTypes({tyAlias, tyGenericInst}).kind == tyBool: "bool"
             elif isPy(ret): builtinOf(ret)
             else: (case kindOf(ret)
                    of kInt: "int"
                    of kFloat: "float"
                    else: "")
    if ty.len > 0 and ty != "object": result.add "\n\n:type: " & ty

proc docC(d: string): string = (if d.len == 0: "NULL" else: cstr(d))
  ## (as C's `const char *`)

proc docK(e: var Emitter; d: string): string =
  ## (as the runtime's functions take it: a `str`, or NULL)
  if d.len == 0: "NULL" else: e.konst('s', d)

proc pyStaticOf(e: Emitter; s: PSym): (PyClassInfo, bool) =
  ## As `staticOf`, of a Python class.
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return
  let pt = t.n[1].sym.typ
  if not isPyClassOf(pt): return
  let c = e.pyClassOf(pt.skipTypes({tyAlias, tyVar}).firstGenericParam)
  if c == nil: return
  (c, s.hasPragma(["classmethod"]) or
    s.name.s in ["=class_getitem", "=init_subclass", "=new"])

proc pyClassDefs(source: PNode): Table[string, PNode] =
  ## The type definitions of the module's `{.pyclass.}`es, by name.
  proc walk(n: PNode; acc: var Table[string, PNode]) =
    if n.kind == nkTypeDef and n[0].kind == nkPragmaExpr:
      var name = n[0][0]
      if name.kind == nkPostfix: name = name[1]
      if name.kind == nkIdent: acc[name.ident.s] = n
      return
    for i in 0 ..< n.safeLen: walk(n[i], acc)
  walk(source, result)

proc pyClassNames(source: PNode; valued: var Table[string, seq[PNode]]): HashSet[string] =
  ## The names of the module's `{.pyclass.}`es; `valued`, each one's
  ## attributes with values (class attributes, which the checker takes out
  ## of Nim's type), by its name.
  proc walk(n: PNode; acc: var HashSet[string]; valued: var Table[string, seq[PNode]]) =
    if n.kind == nkTypeDef and n[0].kind == nkPragmaExpr:
      var py = false
      for p in n[0][1]:
        let k = if p.kind in {nkExprColonExpr, nkCall}: p[0] else: p
        if k.kind == nkIdent and k.ident.s == "pyclass": py = true
      if py:
        var name = n[0][0]
        if name.kind == nkPostfix: name = name[1]
        if name.kind == nkIdent: acc.incl name.ident.s
        proc defs(n: PNode; into: var seq[PNode]) =
          if n.kind == nkIdentDefs:
            if n[^1].kind != nkEmpty: into.add n
          else:
            for i in 0 ..< n.safeLen: defs(n[i], into)
        if name.kind == nkIdent:
          defs(n[^1], valued.mgetOrPut(name.ident.s, @[]))
      return
    for i in 0 ..< n.safeLen: walk(n[i], acc, valued)
  walk(source, result, valued)

proc fieldPragmas(source: PNode): Table[string, seq[string]] =
  ## The pragmas of each field of the module's types (`Type.field`), as the
  ## source writes them: a typed field keeps none.
  proc identOf(n: PNode): string =
    var n = n
    while n.kind in {nkPostfix, nkPragmaExpr, nkAccQuoted} and n.len > 0:
      n = if n.kind == nkPostfix: n[1] else: n[0]
    if n.kind == nkIdent: n.ident.s else: ""
  proc fields(n: PNode; owner: string; acc: var Table[string, seq[string]]) =
    case n.kind
    of nkIdentDefs:
      for i in 0 ..< n.len - 2:
        var names: seq[string]
        if n[i].kind == nkPragmaExpr:
          for p in n[i][1]:
            let k = if p.kind in {nkExprColonExpr, nkCall}: p[0] else: p
            if k.kind == nkIdent: names.add k.ident.s
        acc[owner & "." & identOf(n[i])] = names
    else:
      for i in 0 ..< n.safeLen: fields(n[i], owner, acc)
  proc walk(n: PNode; acc: var Table[string, seq[string]]) =
    if n.kind == nkTypeDef:
      # (and the type's own, as `Type`)
      var head = n[0]
      if head.kind == nkPostfix: head = head[1]
      if head.kind == nkPragmaExpr:
        var names: seq[string]
        for p in head[1]:
          let k = if p.kind in {nkExprColonExpr, nkCall}: p[0] else: p
          if k.kind == nkIdent: names.add k.ident.s
        acc[identOf(n[0])] = names
      fields(n[^1], identOf(n[0]), acc)
    else:
      for i in 0 ..< n.safeLen: walk(n[i], acc)
  walk(source, result)

proc findClasses(e: var Emitter; symbols: seq[PSym]; source: PNode) =
  ## The module's classes, each after its base, with their fields.
  let pragmas = fieldPragmas(source)
  var valued: Table[string, seq[PNode]]
  let pyNames = pyClassNames(source, valued)
  e.pyValued = valued
  var found: seq[ClassInfo]
  var pyFound: seq[PyClassInfo]
  for s in symbols:
    if s.kind != skType or s.typ == nil or s.typ.kind != tyRef: continue
    let obj = s.typ.elementType.skipTypes({tyGenericInst, tyAlias})
    if obj.kind != tyObject or (obj.sym != nil and sfImportc in obj.sym.flags):
      continue
    if obj.sym != nil and obj.sym.name.s in ["PyObject", "PyObject:ObjectType"]:
      continue   # (`type X = PyObject`: a Python import's, as the checker has it)
    if e.sourceName(s.name.s) in e.pyImports and e.sourceName(s.name.s) notin pyNames:
      continue   # (`from py/decimal import Decimal`, which the checker gives a type)
    if e.sourceName(s.name.s) in pyNames:
      let c = PyClassInfo(obj: obj, name: e.sourceName(s.name.s),
        tyVar: "__ntc_pc_" & mangle(e.modName) & "_" & mangle(s.name.s))
      if obj.n != nil:
        for f in obj.n:
          if f.kind == nkSym: c.fields.add f.sym
      e.pyClassByObj[obj.id] = c
      pyFound.add c
      continue
    var base = obj.baseClass
    if base != nil:
      base = base.skipTypes({tyGenericInst, tyAlias, tyRef, tyPtr})
    if base != nil and base.sym != nil and base.sym.name.s in ["PyObject", "PyObject:ObjectType"]:
      continue   # (a Python class, `{.pyclass.}`: not done yet)
    let c = ClassInfo(t: s.typ, obj: obj, name: e.sourceName(s.name.s), home: e.modName,
      mang: mangle(e.modName) & "_" & mangle(s.name.s))
    c.tyVar = "__ntc_T_" & c.mang
    c.final = "final" in pragmas.getOrDefault(s.name.s)
    c.noGcClear = "noGcClear" in pragmas.getOrDefault(s.name.s)
    c.noPythonNew = "noPythonNew" in pragmas.getOrDefault(s.name.s)
    if obj.n != nil:
      for f in obj.n:
        if f.kind == nkSym:
          c.fields.add f.sym
          c.vis.add pragmas.getOrDefault(s.name.s & "." & f.sym.name.s)
    e.run.classByObj[obj.id] = c
    e.run.classes.add c
    found.add c
  for c in pyFound:
    let b = c.obj.baseClass
    if b == nil: continue
    let bs = b.skipTypes({tyGenericInst, tyAlias, tyRef, tyPtr})
    if bs.sym != nil and bs.sym.name.s in ["PyObject", "PyObject:ObjectType"]: continue
    c.base = e.pyClassOf(b)
    if c.base == nil:
      let cc = e.classOfType(b)
      # (a cdef class's: its type, made before the module's Python classes)
      if cc != nil: c.firstBase = cc.tyVar
      else: c.baseExc = e.excClass(b, nil)
  # What only the source tells: a base of a Python module's, the other
  # bases, and the decorators.
  let defs = pyClassDefs(source)
  var byName: Table[string, PyClassInfo]
  for c in pyFound: byName[c.name] = c
  proc resolve(e: var Emitter; n: PNode; c: PyClassInfo): string =
    var name = if n.kind == nkIdent: n.ident.s else: ""
    if n.kind == nkAccQuoted:
      for part in n:
        if part.kind == nkIdent: name.add part.ident.s
    for cc in e.run.classes:
      if cc.name == name and cc.home == e.modName:
        return cc.tyVar   # (a cdef class of the module's)
    # (a class named as a builtin, `PermissionError`, has the builtin as
    # its base by that name)
    if name in byName and byName[name] != c:
      c.deps.add byName[name]
      byName[name].tyVar
    elif name in e.pyImports: "__ntc_py_" & mangle(name)
    elif name in pyExceptions: "((PyObject *)PyExc_" & name & ")"
    else:
      e.fail(n, "a Python class's base or decorator `" & renderTree(n) &
        "` is not done yet")
  for c in pyFound:
    let td = defs.getOrDefault(c.name)
    if td == nil: continue
    var obj = td[^1]
    if obj.kind == nkRefTy and obj.len > 0: obj = obj[0]
    if c.base == nil and c.baseExc.len == 0 and obj.kind == nkObjectTy and
        obj.len > 1 and obj[1].kind == nkOfInherit:
      c.firstBase = e.resolve(obj[1][0], c)
    for p in td[0][1]:
      if p.kind != nkExprColonExpr or p[0].kind != nkIdent: continue
      case p[0].ident.s
      of "bases":
        for b in p[1]:
          let r = e.resolve(b, c)
          # (the first, which the checker makes the class's base, once)
          if c.base != nil and r == c.base.tyVar or r == c.firstBase or
              r.len > 0 and r == "((PyObject *)" & c.baseExc & ")":
            continue
          c.more.add r
      of "decorator":
        # (each an owned reference: `d`, or `d(args)` of literals, made)
        if p[1].kind in {nkCall, nkCallStrLit} and p[1].len >= 1:
          let f = e.resolve(p[1][0], c)
          var fmt, args: seq[string]
          var kfmt, kargs: seq[string]
          for a in p[1].sons[1 .. ^1]:
            let v = if a.kind == nkExprEqExpr: a[1] else: a
            let item =
              case v.kind
              of nkIdent:
                if v.ident.s == "true": "Py_True"
                elif v.ident.s == "false": "Py_False"
                else: e.resolve(v, c)
              of nkIntLit .. nkInt64Lit: "PyLong_FromLongLong(" & $v.intVal & "LL)"
              of nkStrLit .. nkTripleStrLit: "PyUnicode_FromString(" & cstr(v.strVal) & ")"
              else:
                e.fail(v, "a decorator's argument `" & renderTree(v) & "` is not done yet")
            let code = if v.kind in {nkIntLit .. nkInt64Lit, nkStrLit .. nkTripleStrLit}: "N" else: "O"
            if a.kind == nkExprEqExpr:
              kfmt.add "s:" & code
              kargs.add cstr(a[0].ident.s) & ", " & item
            else:
              fmt.add code
              args.add item
          c.decorators.add "__ntc_call_kw(" & f & ", Py_BuildValue(" &
            cstr("(" & fmt.join("") & ")") & (if args.len > 0: ", " & args.join(", ") else: "") &
            "), Py_BuildValue(" & cstr("{" & kfmt.join(",") & "}") &
            (if kargs.len > 0: ", " & kargs.join(", ") else: "") & "))"
        else: c.decorators.add "Py_XNewRef(" & e.resolve(p[1], c) & ")"
      else: discard
  proc pyDepth(c: PyClassInfo): int =
    # (each after its bases)
    if c.base != nil: result = pyDepth(c.base) + 1
    for d in c.deps: result = max(result, pyDepth(d) + 1)
  pyFound.sort(proc (a, b: PyClassInfo): int = cmp(pyDepth(a), pyDepth(b)))
  e.pyClasses = pyFound
  e.classes = found   # (each after its base: see `linkClasses`)

proc depth(c: ClassInfo): int =
  var c = c.base
  while c != nil:
    inc result
    c = c.base

proc linkClasses*(run: Run) =
  ## Each class's base, of whichever module of the run, once every module
  ## has found its own; each after its base.
  for c in run.classes:
    let b = c.obj.baseClass
    if b == nil: continue
    var s = b.skipTypes({tyGenericInst, tyAlias, tySink, tyRef, tyPtr})
    c.base = run.classByObj.getOrDefault(s.id)
  run.classes.sort(proc (a, b: ClassInfo): int = cmp(depth(a), depth(b)))

proc methodClass(e: Emitter; s: PSym): ClassInfo =
  ## The class `s` is a method of: its first parameter is `self`, of one of
  ## the module's classes (as the translator has it).
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return nil
  let p = t.n[1].sym
  if p.name.s != "self": return nil
  e.classOfType(p.typ)

proc staticOf(e: Emitter; s: PSym): (ClassInfo, bool) =
  ## The class `s` is a static method of (its first parameter is the class,
  ## `PyClassOf[C]`), and whether a class method, given the class it is
  ## called on.
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym: return
  let pt = t.n[1].sym.typ
  if not isPyClassOf(pt): return
  let c = e.classOfType(pt.skipTypes({tyAlias, tyVar}).firstGenericParam)
  if c == nil: return
  (c, s.hasPragma(["classmethod"]) or
    s.name.s in ["=class_getitem", "=init_subclass", "=new"])

proc root(c: ClassInfo): ClassInfo =
  result = c
  while result.base != nil: result = result.base

proc vtab(c: ClassInfo; o: string): string =
  ## The vtable of `o`, an object of `c` (in its root's struct).
  "__ntc_D_" & c.root.mang & "(" & o & ")->__ntc_vtab"

proc slotName(s: PSym): string = "m_" & mangle(s.name.s)

proc isCpdef(run: Run; s: PSym): bool =
  ## A `method` that Python calls too, and a subclass of Python's overrides:
  ## one said cpdef, or an override of one (as Cython's must be).
  s.id in run.cpdefs

proc findMethods*(run: Run) =
  ## Each class's vtable (of the run's, each after its base): its base's,
  ## with its own methods, which override a base's of their name or start a
  ## slot. Each slot's methods may all raise if one may.
  var groups: Table[int, seq[PSym]]   # (by the slot's first method)
  var byClass: Table[int, seq[PSym]]  # (each class's, by its object's id)
  for s in run.methodProcs:
    let t = s.typ
    if s.kind != skMethod or t.n.len < 2 or t.n[1].kind != nkSym: continue
    var o = t.n[1].sym.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyRef})
    byClass.mgetOrPut(o.id, @[]).add s
  for c in run.classes:
    if c.base != nil:
      c.slots = c.base.slots
      c.impls = c.base.impls
    for s in byClass.getOrDefault(c.obj.id):
      var i = 0
      while i < c.slots.len and c.slots[i].name.s != s.name.s: inc i
      if i == c.slots.len:
        c.slots.add s
        c.impls.add s
      else: c.impls[i] = s
      var intro = c
      while intro.base != nil and i < intro.base.slots.len: intro = intro.base
      run.slotOf[s.id] = (intro, i)
      groups.mgetOrPut(c.slots[i].id, @[]).add s
  for g in groups.values:
    if g.anyIt(it.hasPragma(["cpdef"])):
      for s in g: run.cpdefs.incl s.id
    if g.anyIt(noRaise(it)):
      # (a slot that one says raises nothing: none of its methods does, as
      # Cython's `noexcept`; what one raises is unraisable)
      for s in g: run.quiet.incl s.id
    else:
      for s in g: run.calls.mgetOrPut(s.id, @[]).add g

proc addProperty(e: var Emitter; c: ClassInfo; s: PSym) =
  ## A `{.property.}` proc: a getter, or (`name=`) its setter.
  let setter = s.name.s.endsWith("=")
  let name = if setter: s.name.s[0 .. ^2] else: s.name.s
  var i = 0
  while i < c.props.len and c.props[i].name != name: inc i
  if i == c.props.len: c.props.add (name, nil, nil)
  if setter: c.props[i].set = s else: c.props[i].get = s

proc specialName(s: PSym): string =
  ## The special method of Python's that a class's proc is, as the
  ## translator names it, or "".
  if s.typ == nil or s.typ.n == nil: return ""
  let np = s.typ.n.len - 1
  let name = s.name.s
  case name
  of "$": (if np == 1: "__str__" else: "")
  of "len": (if np == 1: "__len__" else: "")
  of "[]": (if np == 2: "__getitem__" else: "")
  of "[]=": (if np == 3: "__setitem__" else: "")
  of "=del": (if np == 2: "__delitem__" else: "")
  of "contains": (if np == 2: "__contains__" else: "")
  of "=init", "=cinit", "=destroy": ""
  else:
    if name.len > 1 and name[0] == '=' and name[1] in IdentStartChars:
      "__" & name[1 .. ^1] & "__"
    else: ""

proc pyMethodName(s: PSym): string =
  ## A Python class's proc's name in its class.
  if s.name.s == "=init": "__init__"
  elif s.name.s == "=del" and s.typ.n.len == 2: "__del__"   # (Python's finalizer)
  elif specialName(s).len > 0: specialName(s)
  else: s.name.s

proc specialCall(e: var Emitter; n: PNode; s: PSym; name: string): string =
  ## A call of a class's special method from Nim, or of a Python class's
  ## method: Python's (as the translator writes it: `len(x)`, `x[i]`,
  ## `x.f()`), which finds a subclass's.
  var args: seq[string]
  for i in 1 ..< n.len:
    if not isMarker(n[i].typ): args.add e.obj(n[i])
  let r = e.objTmp("PyObject_VectorcallMethod(" & e.konst('n', name) &
    ", (PyObject *[]){" & args.join(", ") & "}, " & $args.len & ", NULL)", n)
  let ret = s.typ.returnType
  if ret.isVoid: ""
  elif isPy(ret): r
  else: e.unboxed(ret, r, n)

const
  unarySlots = {"__repr__": "Py_tp_repr", "__str__": "Py_tp_str",
    "__iter__": "Py_tp_iter", "__next__": "Py_tp_iternext",
    "__int__": "Py_nb_int", "__float__": "Py_nb_float",
    "__index__": "Py_nb_index", "__neg__": "Py_nb_negative",
    "__pos__": "Py_nb_positive", "__abs__": "Py_nb_absolute",
    "__invert__": "Py_nb_invert"}
  binarySlots = {"add": "Py_nb_add", "sub": "Py_nb_subtract",
    "mul": "Py_nb_multiply", "truediv": "Py_nb_true_divide",
    "floordiv": "Py_nb_floor_divide", "mod": "Py_nb_remainder",
    "lshift": "Py_nb_lshift", "rshift": "Py_nb_rshift", "and": "Py_nb_and",
    "or": "Py_nb_or", "xor": "Py_nb_xor",
    "matmul": "Py_nb_matrix_multiply"}
  richOps = {"__lt__": "Py_LT", "__le__": "Py_LE", "__eq__": "Py_EQ",
    "__ne__": "Py_NE", "__gt__": "Py_GT", "__ge__": "Py_GE"}

proc specialSlots(e: var Emitter; c: ClassInfo; L, slots: var seq[string]) =
  ## The type's slots of its special methods: each calls the method's
  ## Python function (its arguments checked and converted as a call's
  ## are), as the former C backend's did.
  let m = c.mang
  var done: HashSet[string]
  var wrappers: Table[string, string]
  for name, s in c.specials:
    wrappers[name] = if s.kind == skIterator: e.procName(s)   # (the generator's maker)
                     else: e.procName(s).replace("__ntc_f_", "__ntc_w_")
  proc has(name: string): bool = name in wrappers
  proc w(name: string): string =
    done.incl name
    wrappers[name]
  if has("__iter__") and c.specials["__iter__"].kind == skIterator:
    slots.add "{Py_tp_iter, " & w("__iter__") & "}"
  for (name, slot) in unarySlots:
    if name in done: continue
    if has(name):
      L.add "static PyObject *__ntc_sl_" & m & name & "(PyObject *o) { return " &
        w(name) & "(o, NULL, 0, NULL); }"
      slots.add "{" & slot & ", __ntc_sl_" & m & name & "}"
  if has("__call__"):
    L.add "static PyObject *__ntc_sl_" & m & "__call__(PyObject *o, PyObject *a, PyObject *k) {"
    L.add "  return __ntc_call_td(" & w("__call__") & ", o, a, k);\n}"
    slots.add "{Py_tp_call, __ntc_sl_" & m & "__call__}"
  if has("__hash__"):
    L.add "static Py_hash_t __ntc_sl_" & m & "__hash__(PyObject *o) {"
    L.add "  PyObject *r = " & w("__hash__") & "(o, NULL, 0, NULL);\n  Py_hash_t h;"
    L.add "  if (!r) return -1;"
    L.add "  h = PyLong_AsSsize_t(r);"
    L.add "  if (h == -1 && PyErr_Occurred()) { PyErr_Clear(); h = PyObject_Hash(r); }"
    L.add "  Py_DECREF(r);\n  return h == -1 && !PyErr_Occurred() ? -2 : h;\n}"
    slots.add "{Py_tp_hash, __ntc_sl_" & m & "__hash__}"
  elif has("__eq__"):
    slots.add "{Py_tp_hash, PyObject_HashNotImplemented}"
  if has("__len__"):
    L.add "static Py_ssize_t __ntc_sl_" & m & "__len__(PyObject *o) {"
    L.add "  PyObject *r = " & w("__len__") & "(o, NULL, 0, NULL);\n  Py_ssize_t n;"
    L.add "  if (!r) return -1;\n  n = PyLong_AsSsize_t(r);\n  Py_DECREF(r);\n  return n;\n}"
    slots.add "{Py_sq_length, __ntc_sl_" & m & "__len__}"
    slots.add "{Py_mp_length, __ntc_sl_" & m & "__len__}"
  if has("__bool__"):
    L.add "static int __ntc_sl_" & m & "__bool__(PyObject *o) {"
    L.add "  PyObject *r = " & w("__bool__") & "(o, NULL, 0, NULL);\n  int t;"
    L.add "  if (!r) return -1;\n  t = PyObject_IsTrue(r);\n  Py_DECREF(r);\n  return t;\n}"
    slots.add "{Py_nb_bool, __ntc_sl_" & m & "__bool__}"
  if has("__getitem__"):
    L.add "static PyObject *__ntc_sl_" & m & "__getitem__(PyObject *o, PyObject *k) { return " &
      w("__getitem__") & "(o, &k, 1, NULL); }"
    L.add "static PyObject *__ntc_sl_" & m & "__sq_item(PyObject *o, Py_ssize_t i) {"
    L.add "  PyObject *k = PyLong_FromSsize_t(i), *r;\n  if (!k) return NULL;"
    L.add "  r = " & w("__getitem__") & "(o, &k, 1, NULL);\n  Py_DECREF(k);\n  return r;\n}"
    slots.add "{Py_mp_subscript, __ntc_sl_" & m & "__getitem__}"
    slots.add "{Py_sq_item, __ntc_sl_" & m & "__sq_item}"
  if has("__setitem__") or has("__delitem__"):
    L.add "static int __ntc_sl_" & m & "__setitem__(PyObject *o, PyObject *k, PyObject *v) {"
    L.add "  PyObject *r;"
    if has("__setitem__"):
      L.add "  if (v) { PyObject *a[2] = {k, v}; r = " & w("__setitem__") & "(o, a, 2, NULL); }"
    else:
      L.add "  if (v) { PyErr_Format(PyExc_TypeError, \"%T object does not support item assignment\", o); return -1; }"
    if has("__delitem__"):
      L.add "  else r = " & w("__delitem__") & "(o, &k, 1, NULL);"
    else:
      L.add "  else { PyErr_Format(PyExc_TypeError, \"%T object does not support item deletion\", o); return -1; }"
    L.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_mp_ass_subscript, __ntc_sl_" & m & "__setitem__}"
  if has("__contains__"):
    L.add "static int __ntc_sl_" & m & "__contains__(PyObject *o, PyObject *k) {"
    L.add "  PyObject *r = " & w("__contains__") & "(o, &k, 1, NULL);\n  int t;"
    L.add "  if (!r) return -1;\n  t = PyObject_IsTrue(r);\n  Py_DECREF(r);\n  return t;\n}"
    slots.add "{Py_sq_contains, __ntc_sl_" & m & "__contains__}"
  for (stem, slot) in binarySlots:
    let (l, r, i) = ("__" & stem & "__", "__r" & stem & "__", "__i" & stem & "__")
    if has(l) or has(r):
      L.add "static PyObject *__ntc_sl_" & m & l & "(PyObject *a, PyObject *b) {"
      if has(l):
        L.add "  if (PyObject_TypeCheck(a, (PyTypeObject *)" & c.tyVar & ")) {"
        L.add "    PyObject *r = " & w(l) & "(a, &b, 1, NULL);"
        L.add "    if (r != Py_NotImplemented) return r;\n    Py_DECREF(r);\n  }"
      if has(r):
        L.add "  if (PyObject_TypeCheck(b, (PyTypeObject *)" & c.tyVar & ")) return " &
          w(r) & "(b, &a, 1, NULL);"
      L.add "  Py_RETURN_NOTIMPLEMENTED;\n}"
      slots.add "{" & slot & ", __ntc_sl_" & m & l & "}"
    if has(i):
      L.add "static PyObject *__ntc_sl_" & m & i & "(PyObject *a, PyObject *b) { return " &
        w(i) & "(a, &b, 1, NULL); }"
      slots.add "{" & slot.replace("Py_nb_", "Py_nb_inplace_") & ", __ntc_sl_" & m & i & "}"
  var rich = false
  for (name, _) in richOps: rich = rich or has(name)
  if rich:
    L.add "static PyObject *__ntc_sl_" & m & "__rich(PyObject *o, PyObject *x, int op) {"
    L.add "  switch (op) {"
    for (name, op) in richOps:
      if has(name):
        L.add "    case " & op & ": return " & w(name) & "(o, &x, 1, NULL);"
    if has("__eq__") and not has("__ne__"):
      L.add "    case Py_NE: {"
      L.add "      PyObject *r = " & w("__eq__") & "(o, &x, 1, NULL);\n      int t;"
      L.add "      if (!r || r == Py_NotImplemented) return r;"
      L.add "      t = PyObject_IsTrue(r);\n      Py_DECREF(r);"
      L.add "      if (t < 0) return NULL;\n      return PyBool_FromLong(!t);\n    }"
    if c.base != nil:
      # (the others are the base's, as Cython has it)
      L.add "    default: {"
      L.add "      richcmpfunc f = (richcmpfunc)PyType_GetSlot((PyTypeObject *)" &
        c.base.tyVar & ", Py_tp_richcompare);"
      L.add "      if (f) return f(o, x, op);"
      L.add "      Py_RETURN_NOTIMPLEMENTED;\n    }\n  }\n}"
    else: L.add "    default: Py_RETURN_NOTIMPLEMENTED;\n  }\n}"
    slots.add "{Py_tp_richcompare, __ntc_sl_" & m & "__rich}"
  if has("__getattribute__") or has("__getattr__"):
    L.add "static PyObject *__ntc_sl_" & m & "__getattr__(PyObject *o, PyObject *n) {"
    L.add "  PyObject *r = " & (if has("__getattribute__"):
      w("__getattribute__") & "(o, &n, 1, NULL)" else: "PyObject_GenericGetAttr(o, n)") & ";"
    if has("__getattr__"):
      L.add "  if (!r && PyErr_ExceptionMatches(PyExc_AttributeError)) {"
      L.add "    PyErr_Clear();\n    r = " & w("__getattr__") & "(o, &n, 1, NULL);\n  }"
    L.add "  return r;\n}"
    slots.add "{Py_tp_getattro, __ntc_sl_" & m & "__getattr__}"
  if has("__setattr__") or has("__delattr__"):
    L.add "static int __ntc_sl_" & m & "__setattr__(PyObject *o, PyObject *n, PyObject *v) {"
    L.add "  PyObject *r;"
    if has("__setattr__"):
      L.add "  if (v) { PyObject *a[2] = {n, v}; r = " & w("__setattr__") & "(o, a, 2, NULL); }"
    else: L.add "  if (v) return PyObject_GenericSetAttr(o, n, v);"
    if has("__delattr__"): L.add "  else r = " & w("__delattr__") & "(o, &n, 1, NULL);"
    else: L.add "  else return PyObject_GenericSetAttr(o, n, NULL);"
    L.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_tp_setattro, __ntc_sl_" & m & "__setattr__}"
  if has("__pow__") or has("__rpow__"):
    # (a third argument, `pow(a, b, m)`, is Cython's refusal too)
    L.add "static PyObject *__ntc_sl_" & m & "__pow__(PyObject *a, PyObject *b, PyObject *z) {"
    L.add "  if (z != Py_None) Py_RETURN_NOTIMPLEMENTED;"
    if has("__pow__"):
      L.add "  if (PyObject_TypeCheck(a, (PyTypeObject *)" & c.tyVar & ")) {"
      L.add "    PyObject *r = " & w("__pow__") & "(a, &b, 1, NULL);"
      L.add "    if (r != Py_NotImplemented) return r;\n    Py_DECREF(r);\n  }"
    if has("__rpow__"):
      L.add "  if (PyObject_TypeCheck(b, (PyTypeObject *)" & c.tyVar & ")) return " &
        w("__rpow__") & "(b, &a, 1, NULL);"
    L.add "  Py_RETURN_NOTIMPLEMENTED;\n}"
    slots.add "{Py_nb_power, __ntc_sl_" & m & "__pow__}"
  if has("__ipow__"):
    L.add "static PyObject *__ntc_sl_" & m & "__ipow__(PyObject *a, PyObject *b, PyObject *z) {"
    L.add "  if (z != Py_None) Py_RETURN_NOTIMPLEMENTED;"
    L.add "  return " & w("__ipow__") & "(a, &b, 1, NULL);\n}"
    slots.add "{Py_nb_inplace_power, __ntc_sl_" & m & "__ipow__}"
  if has("__get__"):
    L.add "static PyObject *__ntc_sl_" & m & "__get__(PyObject *o, PyObject *i, PyObject *t) {"
    L.add "  PyObject *a[2] = {i ? i : Py_None, t ? t : Py_None};"
    L.add "  return " & w("__get__") & "(o, a, 2, NULL);\n}"
    slots.add "{Py_tp_descr_get, __ntc_sl_" & m & "__get__}"
  if has("__set__") or has("__delete__"):
    L.add "static int __ntc_sl_" & m & "__set__(PyObject *o, PyObject *i, PyObject *v) {"
    L.add "  PyObject *r;"
    if has("__set__"):
      L.add "  if (v) { PyObject *a[2] = {i, v}; r = " & w("__set__") & "(o, a, 2, NULL); }"
    else: L.add "  if (v) { PyErr_SetString(PyExc_AttributeError, \"__set__\"); return -1; }"
    if has("__delete__"): L.add "  else r = " & w("__delete__") & "(o, &i, 1, NULL);"
    else: L.add "  else { PyErr_SetString(PyExc_AttributeError, \"__delete__\"); return -1; }"
    L.add "  if (!r) return -1;\n  Py_DECREF(r);\n  return 0;\n}"
    slots.add "{Py_tp_descr_set, __ntc_sl_" & m & "__set__}"
  # the buffer's: the procs themselves (a `Py_buffer` is no Python value)
  if has("__getbuffer__"):
    let s = c.specials["__getbuffer__"]
    let call = e.procName(s) & "(o, view, flags)"
    done.incl "__getbuffer__"
    L.add "static int __ntc_sl_" & m & "__getbuffer__(PyObject *o, Py_buffer *view, int flags) {"
    L.add "  if (view) view->obj = NULL;"
    if s.id in e.fallible:
      L.add "  if (" & call & " < 0) { if (view) Py_CLEAR(view->obj); return -1; }"
    else: L.add "  " & call & ";"
    L.add "  if (view && !view->obj) view->obj = Py_NewRef(o);"
    L.add "  return 0;\n}"
    slots.add "{Py_bf_getbuffer, __ntc_sl_" & m & "__getbuffer__}"
  if has("__releasebuffer__"):
    let s = c.specials["__releasebuffer__"]
    let call = e.procName(s) & "(o, view)"
    done.incl "__releasebuffer__"
    L.add "static void __ntc_sl_" & m & "__releasebuffer__(PyObject *o, Py_buffer *view) {"
    if s.id in e.fallible:
      L.add "  PyObject *exc = PyErr_GetRaisedException();"
      L.add "  if (" & call & " < 0) PyErr_WriteUnraisable(o);"
      L.add "  PyErr_SetRaisedException(exc);"
    else: L.add "  " & call & ";"
    L.add "}"
    slots.add "{Py_bf_releasebuffer, __ntc_sl_" & m & "__releasebuffer__}"
  for name, s in c.specials:
    if name in done: continue
    if name in ["__del__", "__new__"]:
      # (the translator's errors: an extension type has neither)
      e.fail(s.ast, "the special method " & name & " of an extension type")
    # (one that fills no slot, `__format__`, `__enter__`: a method)
    c.mdefs.add "  {" & cstr(name) & ", (PyCFunction)(void (*)(void))" & wrappers[name] &
      ", METH_FASTCALL | METH_KEYWORDS, " & docC(e.docOf(s)) & "},"

proc isWeakref(f: PSym): bool = f.name.s == "=weakref"
  ## (`=weakref`: the object's weak references, Python's alone to touch)

proc holds(f: PSym): bool = isPy(f.typ) and not f.isWeakref
  ## Whether the field holds an object of its own.

proc held(e: var Emitter; f: PSym): seq[(string, PType)] =
  ## The objects the field holds, by their paths in it: itself, or those
  ## of a tuple, an object or an array (see `pyItemTypes`).
  if f.holds: @[("", f.typ)]
  elif f.isWeakref: @[]
  else: e.pyItemTypes(f.typ).filterIt(not isSeqItem(it[0], it[1]))

proc heldSeqs(e: var Emitter; f: PSym): seq[string] =
  ## The seqs of a tuple, an object or an array that the field holds.
  if f.holds or f.isWeakref: @[] else: e.seqItems(f.typ).mapIt(it[0])

proc heldObjSeqs(e: var Emitter; f: PSym): seq[string] =
  ## The seqs the field holds, itself or a tuple's, an object's or an
  ## array's, that hold Python objects: the collector's to visit and clear.
  if f.holds or f.isWeakref: @[]
  elif isCSeq(f.typ): (if holdsObjs(f.typ): @[""] else: @[])
  else: e.seqItems(f.typ).filterIt(holdsObjs(it[1])).mapIt(it[0])

proc needsGc(e: var Emitter; c: ClassInfo): bool =
  ## Whether the class, or a base, holds objects: only such a class is the
  ## collector's, as in Cython.
  var c = c
  while c != nil:
    for f in c.fields:
      if e.held(f).len > 0 or e.heldObjSeqs(f).len > 0: return true
    c = c.base

proc classStruct(e: var Emitter; c: ClassInfo; lazy = false) =
  ## The class's structs, and what C names its type and its data by. Those
  ## of a `lazy` class, another module's, look it up as they are first
  ## used (see `foreignClass`).
  var lines: seq[string]
  if c.slots.len > 0:
    lines.add "struct __ntc_vt_" & c.mang & " {"
    for s in c.slots:
      lines.add "  " & e.signature(s, "(*" & slotName(s) & ")", names = false) & ";"
    lines.add "};"
  lines.add "struct __ntc_o_" & c.mang & " {"
  if c.base == nil: lines.add "  void *__ntc_vtab;"
  for f in c.fields:
    lines.add "  " & e.decl(f.typ, fieldName(f), f.ast) & ";"
  if c.fields.len == 0 and c.base != nil: lines.add "  char __ntc_empty;"
  lines.add "};"
  if lazy:
    let m = c.mang
    lines.add "static PyObject *__ntc_lzT_" & m & ";"
    lines.add "static Py_ssize_t __ntc_lzoff_" & m & ";"
    lines.add "#define __ntc_LZ_" & m & " &__ntc_lzT_" & m & ", &__ntc_lzoff_" & m &
      ", &__ntc_vti_" & m & ", " & cstr(c.home) & ", " & cstr(c.name) &
      ", sizeof(struct __ntc_o_" & m & ")"
    lines.add "#define " & c.tyVar & " (__ntc_lzT_" & m & " ? __ntc_lzT_" & m &
      " : __ntc_lazy_type(__ntc_LZ_" & m & "))"
    # (in a bundle its module's own, which that one sets as it makes the
    # class: before any object of the class is, so no test where a field
    # is read)
    lines.add "#ifdef NIMEXT_BUNDLE\nextern __NTC_XSTATIC Py_ssize_t __ntc_off_" & m & ";\n#else"
    lines.add "#define __ntc_off_" & m & " (__ntc_lzoff_" & m & " ? __ntc_lzoff_" & m &
      " : __ntc_lazy_off(__ntc_LZ_" & m & "))\n#endif"
  else: lines.add "static PyObject *" & c.tyVar & ";"
  if c.home == e.modName:
    # (for `C.__new__(C)`, which calls it: see `newCall`)
    lines.add "static PyObject *__ntc_new_" & c.mang &
      "(PyTypeObject *t, PyObject *a, PyObject *k);"
  if c.home == e.modName:   # (see `lazy`, above, for a bundle's)
    lines.add "__NTC_XSTATIC Py_ssize_t __ntc_off_" & c.mang & ";"
  elif not lazy: lines.add "static Py_ssize_t __ntc_off_" & c.mang & ";"
  lines.add "#define __ntc_D_" & c.mang & "(o) ((struct __ntc_o_" & c.mang &
    " *)((char *)(o) + __ntc_off_" & c.mang & "))"
  e.typeDefs.add lines.join("\n")

proc kwargsCinit(s: PSym): bool =
  ## Is `s`, a `=cinit`, of `*args, **kwargs` alone (which takes the
  ## call's tuple and a dict)?
  let ps = s.typ.n
  ps.len == 4 and ps[2].typ.kind == tyVarargs and typeToString(ps[3].typ) == "PyKwargs"

proc readsSym(n: PNode; s: PSym): bool =
  ## Whether `n` names `s` anywhere.
  if n == nil: return false
  if n.kind == nkSym: return n.sym == s
  if n.safeLen == 0: return false
  for k in n:
    if readsSym(k, s): return true

proc vecNew(e: Emitter; c: ClassInfo): bool =
  ## Whether the class and its bases are all this module's, of no `=cinit`
  ## of `*args, **kwargs`: such a class is made by a vectorcall of its own
  ## (`__ntc_vc_`), of a vectorcall's arguments (`__ntc_newv_`).
  var b = c
  while b != nil:
    if b.home != e.modName or (b.cinit != nil and kwargsCinit(b.cinit)): return false
    # (nor one that Python cannot make, whose call is type's, which says so)
    if b.noPythonNew: return false
    b = b.base
  true

proc pythonCannotMake(c: ClassInfo): bool =
  ## Whether Python cannot make the class: `{.noPythonNew.}`, of it or of
  ## a base.
  var b = c
  while b != nil:
    if b.noPythonNew: return true
    b = b.base
  false

proc emitClass(e: var Emitter; c: ClassInfo) =
  ## The type's slots and spec (see `classInit` for its making).
  let m = c.mang
  let p = "__ntc_p"
  let pdecl = "  struct __ntc_o_" & m & " *" & p & " = __ntc_D_" & m & "(o); (void)" &
    p & ";"
  var L: seq[string]
  var slots: seq[string]
  let gc = e.needsGc(c)
  if c.slots.len > 0:
    # (a base's of another module: its, from that module's vtable, as the
    # module starts; see `classInit`)
    L.add "static struct __ntc_vt_" & m & " __ntc_V_" & m & " = {" &
      c.impls.mapIt(if e.homeFile(it) == e.ownFile: e.procName(it) else: "NULL").join(", ") & "};"

  # tp_new: the base's, the fields' objects None, and `=cinit`; and, of
  # a class whose bases are all this module's, its form of a vectorcall's
  # arguments (`__ntc_newv_`), for its own vectorcall (see below)
  let vecNew = e.vecNew(c)
  # (a root class's own, and this module's classes made from it: their
  # slots are known, as Python's subclasses' and others' are not, so it
  # needs not look them up: `PyType_GenericAlloc`, and `PyObject_Free`, or
  # `PyObject_GC_Del` of a class of the collector's)
  var known: seq[ClassInfo]
  if c.base == nil:
    for d in e.classes:
      var b = d
      while b.base != nil: b = b.base
      if b == c and known.len < 8: known.add d
  proc isOf(known: seq[ClassInfo]; v: string): string =
    known.mapIt(v & " == (PyTypeObject *)" & it.tyVar).join(" || ")
  for vec in (if vecNew: @[false, true] else: @[false]):
    let (fn, params, args) =
      if vec: ("__ntc_newv_", "(PyTypeObject *t, PyObject *const *a, Py_ssize_t n, PyObject *k)", "(t, a, n, k)")
      else: ("__ntc_new_", "(PyTypeObject *t, PyObject *a, PyObject *k)", "(t, a, k)")
    L.add "static PyObject *" & fn & m & params & " {"
    if c.base == nil:
      L.add "  PyObject *o = " &
        (if known.len > 0: known.isOf("t") & " ? PyType_GenericAlloc(t, 0) : " else: "") &
        (if vec: "((allocfunc)PyType_GetSlot(t, Py_tp_alloc))(t, 0);"
         else: "__ntc_base_new(&PyBaseObject_Type, t, a, k);")
    else:
      L.add "  PyObject *o = " & fn & c.base.mang & args & ";"
    L.add "  if (!o) return NULL;"
    if c.slots.len > 0: L.add "  " & vtab(c, "o") & " = &__ntc_V_" & m & ";"
    L.add "  {"
    L.add pdecl
    for f in c.fields:
      for (q, t) in e.held(f):
        # (None, Cython's; a str that a tuple or an object holds, "", as
        # its variable's starts: see `itemDefault`)
        let str = q.len > 0 and (isNStr(t) or builtinOf(t) == "str")
        L.add "  " & p & "->" & fieldName(f) & q & " = Py_NewRef(" &
          (if str: e.konst('s', "") else: "Py_None") & ");"
    L.add "  }"
    if c.cinit != nil:
      # (of no arguments at all, which Python never passes: Nim's `new(C)`,
      # which runs no `=cinit`, of this class nor of its bases)
      if not vec: L.add "  if (!a) return o;"
      let w = e.procName(c.cinit).replace("__ntc_f_", "__ntc_w_")
      # (one that takes `self` alone leaves the arguments to `=init`)
      let takes = c.cinit.typ.n.len > 2
      if kwargsCinit(c.cinit):
        # (`*args, **kwargs` alone: the call's tuple, and a dict of its own,
        # as Cython passes them)
        # (but a dict that the body never reads is not made, as Cython's)
        let body = c.cinit.ast[bodyPos]
        if body.readsSym(c.cinit.typ.n[3].sym):
          L.add "  { PyObject *kw = k ? PyDict_Copy(k) : PyDict_New();"
          L.add "    int r = kw ? " & e.procName(c.cinit) &
            "(o, a ? a : __ntc_empty_tuple, kw) : -1;"
          L.add "    Py_XDECREF(kw);"
        else:
          L.add "  { int r = " & e.procName(c.cinit) & "(o, a ? a : __ntc_empty_tuple, Py_None);"
        L.add "    if (r < 0) { Py_DECREF(o); return NULL; } }"
      else:
        let call =
          if not takes: w & "(o, NULL, 0, NULL)"
          elif vec: w & "(o, a, n, k)"
          else: "__ntc_call_td(" & w & ", o, a, k)"
        L.add "  { PyObject *r = " & call & ";"
        L.add "    if (!r) { Py_DECREF(o); return NULL; }"
        L.add "    Py_DECREF(r); }"
    L.add "  return o;"
    L.add "}"
  slots.add "{Py_tp_new, __ntc_new_" & m & "}"
  if c.pythonCannotMake:
    # (which Python then leaves out of the type: for `new(C)` of another
    # module, the module exports it; see `__ntc_nim_new`)
    e.exports.add ("new " & c.name, "  {" & cstr("new " & c.name) &
      ", (void *)__ntc_new_" & m & ", \"newfunc\"},")
  if c.init != nil:
    let w = e.procName(c.init).replace("__ntc_f_", "__ntc_w_")
    L.add "static int __ntc_init_" & m & "(PyObject *o, PyObject *a, PyObject *k) {"
    L.add "  PyObject *r = __ntc_call_td(" & w & ", o, a, k);"
    L.add "  if (!r) return -1;"
    L.add "  Py_DECREF(r);"
    L.add "  return 0;"
    L.add "}"
    slots.add "{Py_tp_init, __ntc_init_" & m & "}"
  # tp_vectorcall, as Cython's: `C(args)` of the class itself made, by its
  # `=cinit`s, and its `__init__` called, of the call's own arguments (of
  # no tuple, no dict); a subclass's is `type`'s call
  var initOf: ClassInfo = nil
  var b = c
  while b != nil:
    if initOf == nil and b.init != nil: initOf = b
    b = b.base
  if vecNew:
    L.add "static PyObject *__ntc_vc_" & m &
      "(PyObject *t, PyObject *const *args, size_t nargsf, PyObject *kwnames) {"
    L.add "  PyObject *o;"
    L.add "  if (t != " & c.tyVar & ") return __ntc_type_vcall(t, args, nargsf, kwnames);"
    L.add "  o = __ntc_newv_" & m & "((PyTypeObject *)t, args, PyVectorcall_NARGS(nargsf), kwnames);"
    L.add "  if (!o) return NULL;"
    if initOf != nil:
      let w = e.procName(initOf.init).replace("__ntc_f_", "__ntc_w_")
      L.add "  { PyObject *r = " & w & "(o, args, PyVectorcall_NARGS(nargsf), kwnames);"
      L.add "    if (!r) { Py_DECREF(o); return NULL; }"
      L.add "    Py_DECREF(r); }"
    L.add "  return o;"
    L.add "}"
    # (not in the stable ABI of 3.12, which has no fast path here: `C(args)`
    # goes through tp_new and tp_init, as it does with no =cinit anyway)
    slots.add "#if __NTC_HAVE_313"
    slots.add "{Py_tp_vectorcall, __ntc_vc_" & m & "}"
    slots.add "#endif"
  # tp_traverse and tp_clear, of a class that holds objects
  L.add "static int __ntc_trav_" & m & "(PyObject *o, visitproc visit, void *arg) {"
  L.add pdecl
  if c.base == nil: L.add "  Py_VISIT(Py_TYPE(o));"
  else:
    L.add "  { int r = __ntc_trav_" & c.base.mang & "(o, visit, arg); if (r) return r; }"
  for f in c.fields:
    for (q, _) in e.held(f): L.add "  Py_VISIT(" & p & "->" & fieldName(f) & q & ");"
    for q in e.heldObjSeqs(f):
      L.add "  { int r = __ntc_seq_visit(" & p & "->" & fieldName(f) & q &
        ", visit, arg); if (r) return r; }"
  L.add "  return 0;"
  L.add "}"
  # (`{.noGcClear.}`: the collector leaves the fields, for `=destroy`, its
  # own and its bases' alike: a clear that does nothing, which a subclass's
  # calls, and which keeps a base's from being inherited)
  L.add "static int __ntc_clear_" & m & "(PyObject *o) {"
  if not c.noGcClear:
    L.add pdecl
    for f in c.fields:
      for (q, _) in e.held(f):
        L.add "  __NTC_SET(" & p & "->" & fieldName(f) & q & ", Py_NewRef(Py_None));"
      for q in e.heldObjSeqs(f):
        L.add "  __ntc_seq_free(&" & p & "->" & fieldName(f) & q & ");"
    if c.base != nil: L.add "  __ntc_clear_" & c.base.mang & "(o);"
  else: L.add "  (void)o;"
  L.add "  return 0;"
  L.add "}"
  if gc:
    slots.add "{Py_tp_traverse, __ntc_trav_" & m & "}"
    slots.add "{Py_tp_clear, __ntc_clear_" & m & "}"
  # tp_dealloc: `=destroy` (`__dealloc__`), with the object alive and any
  # error set kept
  L.add "static void __ntc_dealloc_" & m & "(PyObject *o) {"
  L.add pdecl
  if gc: L.add "  PyObject_GC_UnTrack(o);"
  for f in c.fields:
    if f.isWeakref:
      L.add "  if (" & p & "->" & fieldName(f) & ") PyObject_ClearWeakRefs(o);"
  if c.destroy != nil:
    let call = e.procName(c.destroy) & "(o)"
    if c.destroy.id in e.fallible:
      L.add "  { PyObject *exc = PyErr_GetRaisedException();"
      L.add "    Py_SET_REFCNT(o, Py_REFCNT(o) + 1);"
      L.add "    if (" & call & " < 0) PyErr_WriteUnraisable(o);"
      L.add "    Py_SET_REFCNT(o, Py_REFCNT(o) - 1);"
      L.add "    PyErr_SetRaisedException(exc); }"
    else:
      # (one that raises nothing leaves the error set, if any, as it is)
      L.add "  Py_SET_REFCNT(o, Py_REFCNT(o) + 1);"
      L.add "  " & call & ";"
      L.add "  Py_SET_REFCNT(o, Py_REFCNT(o) - 1);"
  for f in c.fields:
    if e.held(f).len > 0 or e.heldSeqs(f).len > 0:
      for (q, _) in e.held(f): L.add "  Py_CLEAR(" & p & "->" & fieldName(f) & q & ");"
      for q in e.heldSeqs(f): L.add "  __ntc_seq_free(&" & p & "->" & fieldName(f) & q & ");"
    elif isCSeq(f.typ): L.add "  __ntc_seq_free(&" & p & "->" & fieldName(f) & ");"
      # (a string's or a seq's: the object's own)
  if c.base == nil:
    L.add "  { PyTypeObject *tp = Py_TYPE(o);"
    for collected in [true, false]:
      let these = known.filterIt(e.needsGc(it) == collected)
      if these.len > 0:
        L.add "    if (" & these.isOf("tp") & ") { " &
          (if collected: "PyObject_GC_Del" else: "PyObject_Free") &
          "(o); Py_DECREF(tp); return; }"
    L.add "    __ntc_base_dealloc(&PyBaseObject_Type, o); }"
  else: L.add "  __ntc_dealloc_" & c.base.mang & "(o);"
  L.add "}"
  slots.add "{Py_tp_dealloc, __ntc_dealloc_" & m & "}"
  e.specialSlots(c, L, slots)
  # (what another module that uses the class checks it by: see
  # `foreignClass`)
  L.add "static __ntc_typeinfo __ntc_ti_" & m & " = {sizeof(struct __ntc_o_" & m &
    "), " & (if c.slots.len > 0: "&__ntc_V_" & m else: "NULL") & "};"
  e.exports.add ("type " & c.name, "  {" & cstr("type " & c.name) & ", &__ntc_ti_" & m &
    ", \"type\"},")
  # the fields Python sees: `{.readonly.}`, and `{.public.}`, which it sets
  var gdefs: seq[string]
  for i, f in c.fields:
    let public = "public" in c.vis[i]
    if not public and "readonly" notin c.vis[i]: continue
    let fname = fieldName(f)
    let src = p & "->" & fname
    L.add "static PyObject *__ntc_fg_" & m & "_" & fname & "(PyObject *o, void *c) {"
    L.add pdecl
    L.add "  return " & (if isPy(f.typ): "Py_NewRef(" & src & ")"
                         else: e.box(f.typ, src, f.ast)) & ";"
    L.add "}"
    var setter = "NULL"
    if public:
      setter = "__ntc_fs_" & m & "_" & fname
      L.add "static int " & setter & "(PyObject *o, PyObject *v, void *c) {"
      L.add pdecl
      if isPy(f.typ):
        if e.classOfType(f.typ) != nil and
            not e.orNoneField(f):
          # (a class's, which is never None, unless the field is `OrNone[T]`)
          L.add "  if (!v || v == Py_None) { PyErr_SetString(PyExc_TypeError, " &
            cstr(c.name & "." & f.name.s & " must not be None") & "); return -1; }"
        else:
          L.add "  if (!v) v = Py_None;"
        let (tp, exact) = e.typeTest(f.typ)
        if tp.len > 0:
          L.add "  if (" & (if exact: "__ntc_exacttest(" else: "__ntc_typetest(") &
            "v, " & tp & ") < 0) return -1;"
        L.add "  __NTC_SET(" & src & ", Py_NewRef(v));"
      else:
        L.add "  if (!v) { PyErr_SetString(PyExc_TypeError, \"cannot delete attribute\"); return -1; }"
        if isCSeq(f.typ):
          # (a value of its own, what it held freed)
          L.add "  { __ntc_seq x = {0};"
          L.add "    " & e.unbox(f.typ, "v", "x", "return -1", f.ast)
          L.add "    __ntc_seq_move(&" & src & ", &x); }"
        else:
          L.add "  { " & e.decl(f.typ, "x", f.ast) & ";"
          L.add "    " & e.unbox(f.typ, "v", "x", "return -1", f.ast)
          L.add "    " & src & " = x; }"
      L.add "  return 0;"
      L.add "}"
    gdefs.add "  {" & cstr(f.name.s) & ", __ntc_fg_" & m & "_" & fname & ", " &
      setter & ", " & docC(e.classDocs.getOrDefault(c.name & "." & f.name.s)) & ", NULL},"
  for (name, get, set) in c.props:
    let pn = m & "_" & mangle(name)
    var getter, setter = "NULL"
    if get != nil:
      getter = "__ntc_pg_" & pn
      let call = e.procName(get) & "(o)"
      let ret = get.typ.returnType
      L.add "static PyObject *" & getter & "(PyObject *o, void *c) {"
      if isPy(ret): L.add "  return " & call & ";"
      else:
        L.add "  " & e.decl(ret, "r", get.ast) & " = " & call & ";"
        if get.id in e.fallible:
          L.add "  if (" & (case kindOf(ret)
            of kInt, kFloat: "r == " & e.castTo(ret, "-1", get.ast) & " && PyErr_Occurred()"
            else: "PyErr_Occurred()") & ") return NULL;"
        L.add "  return " & e.box(ret, "r", get.ast) & ";"
      L.add "}"
    if set != nil:
      setter = "__ntc_ps_" & pn
      let pt = set.typ.n[2].sym.typ
      L.add "static int " & setter & "(PyObject *o, PyObject *v, void *c) {"
      L.add "  if (!v) return __ntc_no_deleter(o, " & cstr(name) & ");"
      var arg = "v"
      if isPy(pt):
        let (tp, exact) = e.typeTest(pt)
        if tp.len > 0:
          L.add "  if (" & (if exact: "__ntc_exacttest(" else: "__ntc_typetest(") &
            "v, " & tp & ") < 0) return -1;"
      else:
        arg = "x"
        L.add "  " & e.decl(pt, "x", set.ast) & ";"
        L.add "  " & e.unbox(pt, "v", "x", "return -1", set.ast)
      let call = e.procName(set) & "(o, " & arg & ")"
      L.add(if set.id in e.fallible: "  if (" & call & " < 0) return -1;"
            else: "  " & call & ";")
      L.add "  return 0;"
      L.add "}"
    if get != nil: e.autoTest(c.name & "." & name & ".__get__", e.docOf(get), get)
    gdefs.add "  {" & cstr(name) & ", " & getter & ", " & setter & ", " &
      docC(if get != nil: e.docOf(get) else: "") & ", NULL},"
  for f in c.fields:
    if f.isWeakref:
      L.add "static PyMemberDef __ntc_mb_" & m & "[] = {"
      L.add "  {\"__weaklistoffset__\", Py_T_PYSSIZET, offsetof(struct __ntc_o_" & m &
        ", " & fieldName(f) & "), Py_READONLY | Py_RELATIVE_OFFSET, NULL},"
      L.add "  {NULL, 0, 0, 0, NULL}\n};"
      slots.add "{Py_tp_members, __ntc_mb_" & m & "}"
  if gdefs.len > 0:
    L.add "static PyGetSetDef __ntc_gs_" & m & "[] = {"
    L.add gdefs
    L.add "  {NULL, NULL, NULL, NULL, NULL}"
    L.add "};"
    slots.add "{Py_tp_getset, __ntc_gs_" & m & "}"
  # (each static method's function is the module's, as doctest asks of it)
  L.add "static int __ntc_statics_" & m & "(PyObject *T) {"
  for name in c.statics:
    L.add "  { PyObject *f = PyObject_GetAttr(T, " & e.konst('n', name) & ");"
    L.add "    if (!f || PyObject_SetAttr(f, " & e.konst('n', "__module__") & ", " &
      e.konst('s', e.modName) & ") < 0) { Py_XDECREF(f); return -1; }"
    L.add "    Py_DECREF(f); }"
  L.add "  (void)T;\n  return 0;\n}"
  if c.mdefs.len > 0:
    L.add "static PyMethodDef __ntc_md_" & m & "[] = {"
    L.add c.mdefs
    L.add "  {NULL, NULL, 0, NULL}"
    L.add "};"
    slots.add "{Py_tp_methods, __ntc_md_" & m & "}"
  if c.name in e.classDocs: slots.add "{Py_tp_doc, (void *)" & cstr(e.classDocs[c.name]) & "}"
  L.add "static PyType_Slot __ntc_slots_" & m & "[] = {"
  for s in slots:
    if s.startsWith('#'): L.add s   # (an #if around an entry, as above)
    else: L.add "  " & s & ","
  L.add "  {0, NULL}"
  L.add "};"
  # (immutable: a Nim type's procs are fixed, so its class's are too)
  L.add "static PyType_Spec __ntc_spec_" & m & " = {" &
    cstr(e.modName & "." & c.name) & ", -(int)sizeof(struct __ntc_o_" & m &
    "), 0, Py_TPFLAGS_DEFAULT" & (if c.final: "" else: " | Py_TPFLAGS_BASETYPE") &
    (if c.pythonCannotMake: " | Py_TPFLAGS_DISALLOW_INSTANTIATION" else: "") &
    " | Py_TPFLAGS_IMMUTABLETYPE" &
    (if gc: " | Py_TPFLAGS_HAVE_GC" else: "") & ", __ntc_slots_" & m & "};"
  e.bodies.add L.join("\n")

proc classInit(e: var Emitter; c: ClassInfo): seq[string] =
  ## Makes the type, as the module starts.
  let T = c.tyVar
  if c.base != nil and c.base.home != e.modName:
    # (its base's methods, of another module: from its vtable)
    for i, s in c.impls:
      if e.homeFile(s) != e.ownFile:
        result.add "  __ntc_V_" & c.mang & "." & slotName(c.slots[i]) &
          " = ((struct __ntc_vt_" & c.base.mang & " *)__ntc_vti_" & c.base.mang &
          ")->" & slotName(c.slots[i]) & ";"
  for f in c.fields:
    if f.isWeakref:
      # (3.12's and 3.13's own bug with a relative `__weaklistoffset__`:
      # see runtime.h's __ntc_fix_relative_member)
      result.add "#if !__NTC_HAVE_314 && __NTC_HAVE_312"
      result.add "  if (__ntc_fix_relative_member(&__ntc_mb_" & c.mang &
        "[0], " & (if c.base != nil: c.base.tyVar else: "NULL") & ") < 0) return -1;"
      result.add "#endif"
  result.add "  " & T & " = __ntc_type_new(__ntc_m, &__ntc_spec_" &
    c.mang & ", " & (if c.base != nil: c.base.tyVar else: "NULL") & ");"
  result.add "  if (!" & T & ") return -1;"
  result.add "  __ntc_off_" & c.mang & " = __ntc_data_offset(" & T & ");"
  result.add "  if (__ntc_off_" & c.mang & " < 0) return -1;"
  result.add "  if (PyDict_SetItem(__ntc_d, " & e.konst('n', c.name) & ", " & T &
    ") < 0) return -1;"
  # (its static methods', which are found later: see `emitClass`)
  result.add "  if (__ntc_statics_" & c.mang & "(" & T & ") < 0) return -1;"

proc foreignClass(e: var Emitter; c: ClassInfo; based, lazy: bool): seq[string] =
  ## Another module's class, which this one uses: its structs, which C
  ## checks the size of as the module imports it (see `__ntc_import_type`),
  ## and, if a class of this module's is `based` on it, what that one calls
  ## of it, through the type.
  ##
  ## A `lazy` class is of a module that imports this one back, and no base
  ## of this one's: as this module starts, that one may be starting too,
  ## and not have made the class yet. The class is then looked up as it is
  ## first used, as Python finds a name of a module of an import cycle when
  ## a function asks for it (see `__ntc_lazy_type`).
  let m = c.mang
  # (declared before the structs, whose macros name it)
  e.typeDefs.add "static void *__ntc_vti_" & m & ";"
  e.classStruct(c, lazy)
  if based:
    let T = "((PyTypeObject *)" & c.tyVar & ")"
    var L: seq[string]
    # (its tp_new, found once: a `{.noPythonNew.}` class's is not in its
    # slot, but exported; under free threading two threads may both find
    # it, the same function)
    L.add "static PyObject *__ntc_new_" & m & "(PyTypeObject *t, PyObject *a, PyObject *k) {"
    L.add "  static newfunc f;"
    L.add "  if (!f && !(f = __ntc_tp_new((PyTypeObject *)" & T & "))) return NULL;"
    L.add "  return f(t, a, k);\n}"
    L.add "static int __ntc_trav_" & m & "(PyObject *o, visitproc visit, void *arg) {"
    L.add "  traverseproc f = (traverseproc)PyType_GetSlot(" & T & ", Py_tp_traverse);"
    L.add "  if (f) return f(o, visit, arg);"
    L.add "  Py_VISIT(Py_TYPE(o));"
    L.add "  return 0;\n}"
    L.add "static int __ntc_clear_" & m & "(PyObject *o) {"
    L.add "  inquiry f = (inquiry)PyType_GetSlot(" & T & ", Py_tp_clear);"
    L.add "  return f ? f(o) : 0;\n}"
    L.add "static void __ntc_dealloc_" & m & "(PyObject *o) {"
    L.add "  __ntc_base_dealloc(" & T & ", o);\n}"
    e.typeDefs.add L.join("\n")
  # (what its row of a table of `__ntc_import_types` points to)
  discard e.importedModule(c.home)
  if lazy:
    result.add "static const __ntc_tclass __ntc_tc_" & m & " = {" & cstr(c.name) &
      ", sizeof(struct __ntc_o_" & m & "), &__ntc_lzT_" & m & ", &__ntc_lzoff_" & m &
      ", &__ntc_vti_" & m & ", 1};"
  else:
    result.add "static const __ntc_tclass __ntc_tc_" & m & " = {" & cstr(c.name) &
      ", sizeof(struct __ntc_o_" & m & "), &" & c.tyVar & ", &__ntc_off_" & m &
      ", &__ntc_vti_" & m & ", 0};"

proc autoInit(e: var Emitter; c: PyClassInfo): string =
  ## The `__init__` the translator writes for a plain Python class of only
  ## fields: each field from its argument, converted as a def function's.
  let w = "__ntc_ai_" & c.tyVar[9 .. ^1]
  var fields: seq[PSym]   # (a field with a value is the class's)
  for f in c.fields:
    if f.ast == nil or f.ast.kind == nkEmpty: fields.add f
  var names = @["&" & e.konst('n', "self")]
  for f in fields: names.add "&" & e.konst('n', f.name.s)
  let n = names.len
  var L = @["static PyObject **const " & w & "_names[] = {" & names.join(", ") & "};",
    "static PyObject *" & w & "(PyObject *__ntc_f, PyObject *const *__ntc_args, Py_ssize_t __ntc_nargs, PyObject *__ntc_kwnames) {",
    "  PyObject *a[" & $n & "];",
    "  if (__ntc_parse(\"__init__\", __ntc_args, __ntc_nargs, __ntc_kwnames, " & w &
      "_names, 0, " & $n & ", 0, " & cstr(repeat('1', n)) & ", a, NULL, NULL) < 0) goto err;"]
  for i, f in fields:
    let o = "a[" & $(i + 1) & "]"
    let k = e.konst('n', f.name.s)
    if isPy(f.typ):
      let (tp, exact) = e.typeTest(f.typ)
      if tp.len > 0:
        L.add "  if (__ntc_argtest(" & o & ", " & tp & ", " & $ord(exact) & ", 0, " &
          cstr(f.name.s) & ") < 0) goto err;"
      L.add "  if (PyObject_SetAttr(a[0], " & k & ", " & o & ") < 0) goto err;"
    else:
      L.add "  { " & e.decl(f.typ, "x", f.ast) & (if isCSeq(f.typ): " = {0}" else: "") &
        "; PyObject *v;"
      L.add "    " & e.unbox(f.typ, o, "x", "goto err", f.ast)
      L.add "    v = " & e.box(f.typ, "x", f.ast) & ";"
      if isCSeq(f.typ): L.add "    __ntc_seq_free(&x);"
      L.add "    if (!v || PyObject_SetAttr(a[0], " & k & ", v) < 0) { Py_XDECREF(v); goto err; }"
      L.add "    Py_DECREF(v); }"
  L.add "  Py_RETURN_NONE;"
  L.add "  err:;"
  L.add "  __ntc_traceback(\"__init__\", " & $e.srcLine(c.obj.sym.info) & ");"
  L.add "  return NULL;"
  L.add "}"
  e.bodies.add L.join("\n")
  w

proc sourceInt(e: var Emitter; n: PNode): string =
  ## The C of an integer the source writes as a class attribute's value
  ## (untyped: the checker leaves it out): C's constants, by their names,
  ## and literals, of Nim's operators.
  case n.kind
  of nkIntLit .. nkUInt64Lit: $n.intVal & "LL"
  of nkIdent:
    case n.ident.s
    of "true": "1"
    of "false": "0"
    else: n.ident.s
  of nkAccQuoted: e.sourceInt(n[0])
  of nkDotExpr: e.sourceInt(n[1])   # (`lib.X`: C's `X`)
  of nkPar: "(" & e.sourceInt(n[0]) & ")"
  of nkPrefix:
    if n[0].kind == nkIdent and n[0].ident.s in ["-", "+", "not"]:
      (if n[0].ident.s == "not": "~" else: n[0].ident.s) & "(" & e.sourceInt(n[1]) & ")"
    else:
      e.fail(n, "a class attribute's value `" & renderTree(n) & "` is not done yet")
  of nkInfix:
    let op = if n[0].kind == nkIdent: n[0].ident.s else: ""
    let c = case op
            of "shl": "<<"
            of "shr": ">>"
            of "or": "|"
            of "and": "&"
            of "xor": "^"
            of "+", "-", "*": op
            else: ""
    if c.len == 0: e.fail(n, "a class attribute's value `" & renderTree(n) & "` is not done yet")
    "((long long)(" & e.sourceInt(n[1]) & ") " & c & " (long long)(" & e.sourceInt(n[2]) & "))"
  else:
    e.fail(n, "a class attribute's value `" & renderTree(n) & "` is not done yet")

proc pyClassInit(e: var Emitter; c: PyClassInfo; procs, symbols: seq[PSym]): seq[string] =
  ## Makes the class, as the module starts, as Python does a `class`
  ## statement: its namespace prepared, its attributes and functions put in
  ## it, and its decorators called.
  var members: seq[(string, string)]   # (name, what makes its value: a new reference)
  proc fn(e: var Emitter; s: PSym; name: string): string =
    "__ntc_func_new(" & e.procName(s).replace("__ntc_f_", "__ntc_w_") & ", " &
      e.konst('n', name) & ", " & e.konst('s', c.name & "." & name) & ", " &
      e.docK(e.docOf(s)) & ", NULL)"
  # class attributes: those the source gives values (C's constants, as an
  # enum's members are), in its order, with their annotations
  var notes: seq[(string, string)]
  for d in e.pyValued.getOrDefault(c.name):
    for k in 0 ..< d.len - 2:
      var nameN = d[k]
      var note = ""
      if nameN.kind == nkPragmaExpr:
        for p in nameN[1]:
          if p.kind == nkExprColonExpr and p[0].kind == nkIdent and p[0].ident.s == "annotation" and
              p[1].kind in {nkStrLit .. nkTripleStrLit}:
            note = p[1].strVal
        nameN = nameN[0]
      if nameN.kind == nkPostfix: nameN = nameN[1]
      if nameN.kind == nkAccQuoted: nameN = nameN[0]
      if nameN.kind != nkIdent: e.fail(d, "a class attribute's name is not done yet")
      if c.fields.anyIt(it.name.s == nameN.ident.s): continue   # (Nim's type has it: below)
      let v = d[^1]
      members.add (nameN.ident.s,
        if v.kind in {nkStrLit .. nkTripleStrLit}: "Py_NewRef(" & e.konst('s', v.strVal) & ")"
        else: "PyLong_FromLongLong((long long)(" & e.sourceInt(v) & "))")
      if note.len > 0: notes.add (nameN.ident.s, note)
  if notes.len > 0 and c.fields.len == 0:
    members.add ("__annotations__", "Py_BuildValue(" &
      cstr("{" & notes.mapIt("s:s").join(",") & "}") & ", " &
      notes.mapIt(cstr(it[0]) & ", " & cstr(it[1])).join(", ") & ")")
  # class attributes: the fields with values
  for f in c.fields:
    if f.ast == nil or f.ast.kind == nkEmpty: continue
    members.add (f.name.s, if isPy(f.typ): "Py_NewRef(" & e.obj(f.ast) & ")"
                           else: e.box(f.typ, e.expr(f.ast), f.ast))
  var hasInit = false
  var props: seq[(string, PSym, PSym)]
  proc prop(name: string): int =
    for i, (n, _, _) in props:
      if n == name: return i
    props.add (name, nil, nil)
    props.high
  for s in procs:
    if e.pyMethodClass(s) != c: continue
    if s.name.s.len > 1 and s.name.s.endsWith("=") and s.name.s notin ["[]=", "=="]:
      props[prop(s.name.s[0 ..< ^1])][2] = s
      continue
    if s.hasPragma(["property"]):
      props[prop(s.name.s)][1] = s
      continue
    let name = pyMethodName(s)
    if name == "__init__": hasInit = true
    members.add (name, e.fn(s, name))
  for (name, get, set) in props:
    let g = if get != nil: e.fn(get, name) else: "NULL"
    let st = if set != nil: e.fn(set, name) else: "NULL"
    members.add (name, "__ntc_property(" & e.konst('n', "property") & ", " & g & ", " & st &
      ", 0)")
  for s in procs:
    let (pc, classMethod) = e.pyStaticOf(s)
    if pc != c: continue
    let name = pyMethodName(s)
    # (`__new__` is a static method that is given the class)
    let d = if classMethod and name != "__new__": "classmethod" else: "staticmethod"
    members.add (name, "__ntc_decorate(" & e.konst('n', d) & ", " & e.fn(s, name) & ")")
  for s in symbols:
    if s.kind == skIterator and s.name.s == "items" and e.pyMethodClass(s) == c:
      members.add ("__iter__", e.fn(s, "__iter__"))
  if c.fields.len > 0:
    # (the class body's `x: int`, as strings, in order: what `dataclass` reads)
    var fmt, args: seq[string]
    for f in c.fields:
      let b = builtinOf(f.typ)
      let tn = if b.len > 0: b
               elif isPy(f.typ) and f.typ.skipTypes({tyGenericInst, tyAlias, tyRef}).sym != nil and
                   e.pyClassOf(f.typ) != nil: e.pyClassOf(f.typ).name
               else: "object"
      fmt.add "s:s"
      args.add cstr(f.name.s) & ", " & cstr(tn)
    members.add ("__annotations__", "Py_BuildValue(" & cstr("{" & fmt.join(",") & "}") &
      ", " & args.join(", ") & ")")
  var plain = 0   # (the fields an `__init__` of the translator's takes)
  for f in c.fields:
    if f.ast == nil or f.ast.kind == nkEmpty: inc plain
  if not hasInit and c.base == nil and c.baseExc.len == 0 and c.firstBase.len == 0 and
      c.more.len == 0 and c.decorators.len == 0 and plain > 0:
    members.add ("__init__", "__ntc_func_new(" & e.autoInit(c) & ", " & e.konst('n', "__init__") &
      ", " & e.konst('s', c.name & ".__init__") & ", NULL, NULL)")
  var bases: seq[string]
  if c.base != nil: bases.add c.base.tyVar
  elif c.baseExc.len > 0: bases.add c.baseExc
  elif c.firstBase.len > 0: bases.add c.firstBase
  bases.add c.more
  let basesTuple = if bases.len == 0: "PyTuple_New(0)"
              else: "PyTuple_Pack(" & $bases.len & ", " & bases.join(", ") & ")"
  e.globals.add "static PyObject *" & c.tyVar & ";"
  if members.len == 0 and c.decorators.len == 0:
    # (of no body but its docstring: by the runtime's call)
    let doc = if c.name in e.classDocs: e.konst('s', e.classDocs[c.name]) else: "NULL"
    result.add "  if (!(" & c.tyVar & " = __ntc_class_new(" & e.konst('n', c.name) & ", " &
      e.konst('s', c.name) & ", " & basesTuple & ", " & doc & "))) return -1;"
    return
  if c.name in e.classDocs:
    members.insert(("__doc__", "Py_NewRef(" & e.konst('s', e.classDocs[c.name]) & ")"), 0)
  result.add "  { PyObject *bases = " & basesTuple & ", *meta, *ns, *res, *kw, *cls = NULL;"
  result.add "    if (!bases) return -1;"
  result.add "    if (__ntc_class_prepare(__ntc_modname, " & e.konst('n', c.name) & ", " &
    e.konst('s', c.name) & ", bases, NULL, &meta, &ns, &res, &kw) == 0) {"
  result.add "      do {"
  for (name, make) in members:
    result.add "        { PyObject *f = " & make & ";"
    result.add "          if (!f || PyObject_SetItem(ns, " & e.konst('n', name) &
      ", f) < 0) { Py_XDECREF(f); break; }"
    result.add "          Py_DECREF(f); }"
  result.add "        cls = __ntc_class_finish(" & e.konst('n', c.name) & ", meta, ns, res, kw);"
  result.add "      } while (0);"
  result.add "    }"
  result.add "    Py_DECREF(bases); Py_XDECREF(meta); Py_XDECREF(ns); Py_XDECREF(res); Py_XDECREF(kw);"
  for d in c.decorators:
    result.add "    if (cls) { PyObject *d = " & d & ", *r = d ? __ntc_call1(d, cls) : NULL; " &
      "Py_XDECREF(d); Py_DECREF(cls); cls = r; }"
  result.add "    if (!cls) return -1;"
  result.add "    " & c.tyVar & " = cls; }"
  result.add "  if (PyDict_SetItem(__ntc_d, " & e.konst('n', c.name) & ", " & c.tyVar &
    ") < 0) return -1;"
