# Included by rules.nim: see there.
#
# The rules of declarations: what a module may call of another (a plain
# proc of a class is its module's, and needs `*` and an import, as Nim has
# it, although the checker lets a class's procs be found as Python finds
# its methods), what a type may declare, and what nimc can't compile of
# them (generic procs, a class's fields given to its constructor).
# Some read the source as written (its imports, a name's `*`), which the
# checker's copy changes.

import ../parse
import ../imports
import compiler/pathutils

type DeclSources = object
  ## The source files that the rules read, each parsed once.
  trees: Table[string, PNode]

proc tree(d: var DeclSources; e: Emitter; file: string): PNode =
  ## The syntax tree of `file` as written (nil when the check did not read
  ## it: not a module of the project's).
  if file in d.trees: return d.trees[file]
  result = nil
  if file in e.sourceLines:
    try: result = parseNim(e.sourceLines[file].join("\n"), file).tree
    except NimSyntaxError: result = nil
  d.trees[file] = result

proc origin(e: Emitter; info: TLineInfo): (string, int) =
  ## The source file (an absolute path) and line of a typed node's `info`,
  ## of the checker's copy.
  let path = toFullPath(e.conf, info.fileIndex)
  let line = info.line.int
  if path in e.lines and line in 1 .. e.lines[path].len:
    let (f, l) = e.lines[path][line - 1]
    return (absolutePath(f), l)
  (path, line)

proc reportAt(e: var Emitter; file: string; line, col: int; msg: string) =
  ## An error at a line and column (from 1) of a source file.
  let n = newNodeI(nkEmpty, newLineInfo(fileInfoIdx(e.conf, AbsoluteFile(file)),
    line, col - 1))
  e.report(n, msg)

proc reportTyped(e: var Emitter; n: PNode; msg: string) =
  ## An error at a node of the typed tree, at its place in the source.
  e.report(n, msg)

proc reportSource(e: var Emitter; file: string; n: PNode; msg: string) =
  ## An error at a node of `file`'s syntax tree, as written.
  e.reportAt(file, n.info.line.int, n.info.col.int + 1, msg)

proc bareName(n: PNode): PNode =
  ## The name a declaration's first part gives, past its `*` and pragmas.
  result = n
  while result.kind in {nkPostfix, nkPragmaExpr} and result.len > 0:
    result = if result.kind == nkPostfix: result[1] else: result[0]

proc nameText(n: PNode): string =
  let n = bareName(n)
  case n.kind
  of nkIdent: n.ident.s
  of nkAccQuoted:
    var s = ""
    for c in n:
      if c.kind == nkIdent: s.add c.ident.s
    s
  else: ""

proc pragmaNames(def: PNode): seq[string] =
  ## The pragmas of a type's or a routine's name (`T {.p.}`, `f*() {.p.}`).
  var n = def
  if n.kind == nkPostfix: n = n[1]
  if n.kind == nkPragmaExpr and n.len > 1 and n[1].kind == nkPragma:
    for p in n[1]:
      let head = if p.kind == nkExprColonExpr: p[0] else: p
      if head.kind == nkIdent: result.add head.ident.s

proc routinePragmas(n: PNode): seq[string] =
  if n.len > pragmasPos and n[pragmasPos].kind == nkPragma:
    for p in n[pragmasPos]:
      let head = if p.kind == nkExprColonExpr: p[0] else: p
      if head.kind == nkIdent: result.add head.ident.s

iterator declarations(n: PNode): PNode =
  ## A module's top-level statements, in its `when` branches too.
  var stack = @[n]
  while stack.len > 0:
    let x = stack.pop
    case x.kind
    of nkStmtList, nkStmtListExpr:
      for i in countdown(x.len - 1, 0): stack.add x[i]
    of nkWhenStmt:
      for i in countdown(x.len - 1, 0): stack.add x[i][^1]
    else: yield x

proc routineAt(d: var DeclSources; e: Emitter; file: string; line: int): PNode =
  ## The routine that `file` declares at its top at `line` (of its name),
  ## or nil.
  let t = d.tree(e, file)
  if t == nil: return nil
  for n in declarations(t):
    if n.kind in routineDefs and n[namePos].info.line.int == line: return n

# ---------------------------------------------------------------------------
# what a module may call of another's

proc isPyMember(e: Emitter; s: PSym): bool =
  ## Whether `s`, a proc whose first parameter is a class, is the class's
  ## to Python too, found as its attribute (as the translator has it): a
  ## `def`, `cpdef` or property, a special method, a `method`, a static or
  ## class method.
  s.kind notin {skProc, skFunc} or
    s.hasPragma(["def", "py", "cpdef", "property", "staticmethod",
      "classmethod"]) or
    specialName(s).len > 0 or s.name.s.startsWith("=")

proc firstClass(s: PSym): bool =
  ## Whether `s`'s first parameter is a class of the program's, not a
  ## Python class (`{.pyclass.}`), whose procs are all its methods.
  let t = s.typ
  if t == nil or t.n == nil or t.n.len < 2 or t.n[1].kind != nkSym or
      not isClass(t.n[1].sym.typ):
    return false
  var o = t.n[1].sym.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar,
    tyLent, tyOwned})
  o = o.elementType.skipTypes({tyGenericInst, tyAlias})
  while o != nil and o.kind == tyObject:
    var b = o.baseClass
    if b == nil: break
    b = b.skipTypes({tyGenericInst, tyAlias, tyRef, tyPtr})
    if b.sym != nil and b.sym.name.s in ["PyObject", "PyObject:ObjectType"]:
      return false
    o = b
  true

proc reaches(start, target: string): bool =
  ## Whether `start` imports `target`, itself or through others.
  var seen: HashSet[string]
  var todo = @[start]
  let sites = moduleImports()
  while todo.len > 0:
    let f = todo.pop
    if f in seen: continue
    seen.incl f
    for (_, g) in sites.getOrDefault(f):
      if g == target: return true
      todo.add g

proc sees(d: var DeclSources; e: Emitter; s: PSym; home: string): bool =
  ## Whether the module's source imports `s` of the module `home`, as Nim
  ## would find it: `import` of that module (not `except` it), or `from`
  ## it with its name. (True, too, of what NimToCy can't tell: a module
  ## that exports others, one of an import cycle.)
  let t = d.tree(e, e.ownFile)
  if t == nil or e.ownFile notin moduleImports() or reaches(home, e.ownFile):
    return true
  let name = s.name.s.nimIdentNormalize
  let sites = moduleImports()[e.ownFile]
  proc stmts(n: PNode; acc: var seq[PNode]) =
    case n.kind
    of nkStmtList, nkStmtListExpr: (for c in n: stmts(c, acc))
    of nkWhenStmt: (for b in n: stmts(b[^1], acc))
    of nkImportStmt, nkFromStmt, nkImportExceptStmt: acc.add n
    else: discard
  var imports: seq[PNode]
  stmts(t, imports)
  for n in imports:
    var files: seq[string]
    for (line, f) in sites:
      if line == n.info.line.int: files.add f
    if files.len == 0: continue
    case n.kind
    of nkFromStmt:
      if home notin files: continue
      for k in 1 ..< n.len:
        let it = if n[k].kind == nkInfix and n[k].len == 3: n[k][1] else: n[k]
        if nameText(it).nimIdentNormalize == name: return true
    of nkImportExceptStmt:
      if home notin files: continue
      var hidden = false
      for k in 1 ..< n.len:
        if nameText(n[k]).nimIdentNormalize == name: hidden = true
      if not hidden: return true
    else:
      if home in files: return true
      # (one that exports what it imports)
      for f in files:
        let g = d.tree(e, f)
        if g == nil: return true
        for x in declarations(g):
          if x.kind == nkExportStmt: return true
  false

proc isOwnClass(e: Emitter; t: PType): bool =
  ## Whether `t` is a class of the project's modules, not an exception's
  ## (which `newException` makes).
  if t == nil or not isClass(t): return false
  var o = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  o = o.elementType
  while o != nil:
    o = o.skipTypes({tyGenericInst, tyAlias, tyRef, tyPtr})
    if o.sym != nil and o.sym.name.s == "Exception" and fromSystem(o.sym):
      return false
    if o.kind != tyObject: break
    o = o.baseClass
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  let sym = if s.sym != nil: s.sym else: s.elementType.sym
  sym != nil and e.homeFile(sym) in e.sourceLines

proc checkCalls(d: var DeclSources; e: var Emitter; n: PNode) =
  ## The calls in `n` of another module's procs that a class's instance
  ## finds only in the checker: those its module does not export, or that
  ## this module does not import.
  if n == nil: return
  if n.kind in nkCallKinds and n.len > 0 and n[0].kind == nkSym:
    let s = n[0].sym
    if s.kind in {skProc, skFunc} and sfFromGeneric notin s.flags and
        sfImportc notin s.flags and s.ast != nil and firstClass(s) and
        not e.isPyMember(s) and e.origin(n[0].info)[0] == e.ownFile:
      # (not one a template of the other module calls: Nim's, as it binds
      # the template's names where it is declared)
      let home = e.homeFile(s)
      if home != e.ownFile and home in e.sourceLines:
        let (_, line) = e.origin(s.info)
        let def = d.routineAt(e, home, line)
        if def != nil and def[namePos].kind != nkPostfix:
          e.reportTyped(n[0], "proc " & s.name.s & " is not exported by its " &
            "module; declare it `" & s.name.s & "*` to use it here")
        elif def != nil and not d.sees(e, s, home):
          e.reportTyped(n[0], "proc " & s.name.s & " of module " &
            home.splitFile.name & " takes a " & typeToString(s.typ.n[1].sym.typ) &
            "; import it to call it here")
  if n.kind == nkObjConstr and n.len > 1 and e.isOwnClass(n.typ):
    e.reportTyped(n[0], "field initializers on a cdef class are unsupported; " &
      "assign the fields after construction")
  for i in 0 ..< n.safeLen:
    if n.kind in routineDefs and i != bodyPos: continue
    d.checkCalls(e, n[i])

# ---------------------------------------------------------------------------
# what a module declares

proc boxable(t: PType): bool =
  ## Whether Python can be given a field's value of `t` (as `box` makes
  ## one in an expression).
  if t == nil or isPy(t) or isCSeq(t): return true
  if kindOf(t) in {kInt, kFloat, kBool, kTuple}: return true
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  case s.kind
  of tySet, tyCstring: true
  of tyArray:
    # (a C string in an array: its str)
    s.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar
  of tyPtr:
    s.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
      {tyChar, tyInt8, tyUInt8}
  else: false

proc docType(e: Emitter; s: PSym): string =
  ## A property's type, as its doc comment's `:type:` says it (see `docOf`).
  let ret = s.typ.returnType
  result =
    if ret.skipTypes({tyAlias, tyGenericInst}).kind == tyBool: "bool"
    elif isPy(ret): builtinOf(ret)
    else: (case kindOf(ret)
           of kInt: "int"
           of kFloat: "float"
           else: "")
  if result.len > 0 and (e.srcLine(s.info), "result") in e.orNone:
    result.add " | None"

proc checkTypes(d: var DeclSources; e: var Emitter) =
  ## The module's type declarations, as written.
  let t = d.tree(e, e.ownFile)
  if t == nil: return
  for n in declarations(t):
    if n.kind != nkTypeSection: continue
    for td in n:
      if td.kind != nkTypeDef: continue
      let pragmas = pragmaNames(td[0])
      var body = td[2]
      let imported = pragmas.anyIt(it in ["importc", "importcpp"])
      if imported and body.kind == nkRefTy:
        e.reportSource(e.ownFile, bareName(td[0]),
          "an imported C type must be `object`, not `ref object`")
      if "anonymous" in pragmas and body.kind != nkEnumTy:
        e.reportSource(e.ownFile, bareName(td[0]), "{.anonymous.} is for enums")

proc checkUnions(d: var DeclSources; e: var Emitter) =
  ## A union of types (`A | B`), which is Python's: of Python types only.
  let t = d.tree(e, e.ownFile)
  if t == nil: return
  var alts: Table[int, seq[PNode]]   # (each union's, by its line)
  proc flatten(n: PNode; into: var seq[PNode]) =
    if n.kind == nkInfix and n.len == 3 and n[0].kind == nkIdent and
        n[0].ident.s == "|":
      flatten(n[1], into)
      flatten(n[2], into)
    elif n.kind == nkPar and n.len == 1: flatten(n[0], into)
    else: into.add n
  for n in declarations(t):
    if n.kind != nkTypeSection: continue
    for td in n:
      if td.kind == nkTypeDef and td[2].kind == nkInfix:
        var into: seq[PNode]
        flatten(td[2], into)
        alts[td[0].info.line.int] = into
  for s in e.symbols:
    if s.kind != skType or s.typ == nil: continue
    let u = s.typ.skipTypes({tyAlias})
    if u.kind != tyOr: continue
    let line = e.srcLine(s.info)
    if line notin alts or alts[line].len != u.kidsLen: continue
    for i in 0 ..< u.kidsLen:
      let k = u[i].skipTypes(abstractRange + {tyGenericInst, tyAlias})
      if k.kind in {tyBool, tyChar, tyInt .. tyUInt64, tyFloat .. tyFloat128,
          tyPtr, tyPointer, tyCstring, tyArray, tyUncheckedArray, tyProc}:
        e.reportSource(e.ownFile, alts[line][i],
          "a union's alternatives are Python types")

proc checkGenerics(d: var DeclSources; e: var Emitter) =
  ## Generic procs that nimc writes no instance of: a `def` or `cpdef`
  ## one, which Python would call, and a method or an iterator. (Another's
  ## instances are written where they are used: see `findInstances`.)
  let t = d.tree(e, e.ownFile)
  if t == nil: return
  for n in declarations(t):
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef} and
        n[genericParamsPos].kind != nkEmpty and
        "compileTime" notin routinePragmas(n) and
        "compileTime" notin pragmaNames(n[namePos]):
      let pragmas = routinePragmas(n) & pragmaNames(n[namePos])
      if n.kind == nkMethodDef:
        e.reportSource(e.ownFile, n, "a generic method is not done yet")
      elif n.kind == nkIteratorDef:
        e.reportSource(e.ownFile, n, "a generic iterator is not done yet")
      elif "def" in pragmas or "cpdef" in pragmas or "py" in pragmas:
        e.reportSource(e.ownFile, n, "a generic `def`/`cpdef` proc, which " &
          "Python calls, is not done: Python has no type arguments")
  for (n, msg) in e.instanceErrors: e.report(n, msg)

proc checkFields(e: var Emitter) =
  ## A class's fields that Python sees, `{.readonly.}` and `{.public.}`:
  ## of types Python can be given.
  for c in e.classes:
    if c.home != e.modName: continue
    for i, f in c.fields:
      if i < c.vis.len and ("readonly" in c.vis[i] or "public" in c.vis[i]) and
          not boxable(f.typ):
        e.reportTyped(newNodeI(nkEmpty, f.info), "field '" & f.name.s &
          "' has a C pointer/array type and cannot be exported to Python")

proc checkDocTypes(e: var Emitter) =
  ## A property's doc comment that says its `:type:`: not otherwise than its
  ## return type about None.
  for s in e.procs:
    if not s.hasPragma(["property"]) or s.name.s.endsWith("="): continue
    let doc = e.docs.getOrDefault(e.srcLine(s.info))
    let at = doc.find(":type:")
    if at < 0: continue
    let ty = e.docType(s)
    if ty.len == 0: continue
    let written = doc[at + 6 .. ^1].splitLines[0]
    if ("None" in written) != ty.endsWith(" | None"):
      let (file, line) = e.origin(s.info)
      e.reportAt(file, line, 1, "the doc comment says `:type:" & written &
        "` but the return type is `" & ty & "`: they disagree about None")

proc checkModuleNames(e: var Emitter) =
  ## Python has one function of a name in a module, where Nim has
  ## overloads: of two def or cpdef procs of one name (as Nim compares
  ## names), the second would replace the first, to Python.
  var seen: seq[PSym]
  var at: Table[int, int]
  var own: seq[PSym]
  for s in e.symbols:
    if s.kind notin {skProc, skFunc, skIterator} or not isDefLike(s) or
        s.id in e.twinOf or e.homeFile(s) != e.ownFile or
        selfClass(e.run, s) != nil:
      continue
    at[s.id] = e.srcLine(s.info)
    own.add s
  own.sort(proc (a, b: PSym): int = cmp(at[a.id], at[b.id]))
  for s in own:
    for m in seen:
      if cmpIgnoreStyle(m.name.s, s.name.s) == 0:
        e.report(s.ast, "a proc named " & s.name.s & " is already declared " &
          "here, at line " & $at[m.id] & ", and a Python module has one " &
          s.name.s & "; rename one")
        break
    seen.add s

proc checkDeclRules(e: var Emitter) =
  e.checkModuleNames()
  var d: DeclSources
  d.checkTypes(e)
  d.checkUnions(e)
  d.checkGenerics(e)
  e.checkFields()
  e.checkDocTypes()
  for s in e.procs:
    if s.ast != nil and s.ast.len > bodyPos: d.checkCalls(e, s.ast[bodyPos])
