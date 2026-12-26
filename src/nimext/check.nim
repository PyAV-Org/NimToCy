## `nimext --check`: run the real Nim checker (`nim check`) on nimext
## source, with `prelude.nim` imported implicitly so Python types, nimext pragmas
## and GIL blocks are understood.
##
## All the files of a run are checked by one `nim check`, of a module that
## imports each of them: a module many of them import is checked once.

import std/[os, osproc, strutils, sequtils, hashes, sets, tables,
  algorithm]
import compiler/renderer
import ./parse

var workDir: string   # (the directory the program runs in, read once)

proc absPath*(p: string): string =
  ## `absolutePath`, of the directory the program runs in, read once: Nim's
  ## reads it again for each relative path.
  if p.isAbsolute: return p
  if workDir.len == 0: workDir = getCurrentDir()
  absolutePath(p, workDir)

const preludeSource = staticRead("prelude.nim")
const pytypesSource = staticRead("pytypes.nim")
const pyalgorithmSource = staticRead("pyalgorithm.nim")
const widestrsSource = staticRead("lib/widestrs.nim")
  ## Nim's `std/widestrs`, as nimext has it: see `libOverrides`.

const libOverrides* = [("stdlib_widestrs", "nimext/lib/widestrs")]
  ## Modules of Nim's library that the checker gives Nim another source
  ## for, below its support folder: Nim's key for each (its package and
  ## name), and the file.

const stubNames* = ["cpython", "cpython/buffer", "cpython/bytes", "cpython/exc",
  "cpython/memoryview", "cpython/pycapsule", "cpython/pyref", "cpython/unicode",
  "libc/errno",
  "libc/math", "libc/stddef", "libc/stdint", "libc/stdio", "libc/stdlib",
  "libc/string"]
  ## Cython's own modules have no `.nim` file: the checker gets these.

const stubs = block:
  var all: seq[(string, string)]
  for name in stubNames: all.add (name, staticRead("stubs/" & name & ".nim"))
  all

proc fnv1a(s: string): uint32 =
  ## Only used to name the temp dir after the support module's content.
  result = 2166136261'u32
  for c in s:
    result = (result xor uint32(ord(c))) * 16777619'u32

var supportPath: string   # (worked out once)

proc supportRoot(): string =
  ## The private temp dir of the embedded `prelude.nim` and stub modules: one
  ## of each build of nimext, named by what they hold.
  if supportPath.len == 0:
    var content = preludeSource & pytypesSource & pyalgorithmSource & widestrsSource
    for (_, source) in stubs: content.add source
    supportPath = getTempDir() / ("nimext-check-" & toHex(fnv1a(content)))
  supportPath

proc supportDir(): string =
  ## Writes the embedded `prelude.nim` and stub modules to their temp dir.
  result = supportRoot()
  for (name, source) in @[("nimext/prelude", preludeSource), ("nimext/pytypes", pytypesSource),
                          ("nimext/pyalgorithm", pyalgorithmSource),
                          ("nimext/lib/widestrs", widestrsSource)] & @stubs:
    let file = result / name & ".nim"
    # (a stub names prelude.nim's types: see `preludeImport`. Not
    # `std/widestrs`, which `system` imports: prelude.nim's converters
    # would be every module's, through it.)
    let text = if name in ["nimext/prelude", "nimext/pytypes",
                           "nimext/lib/widestrs"]: source
               else: "import " & (result / "nimext" / "prelude").escape & "; " & source
    if not fileExists(file) or readFile(file) != text:
      createDir(file.parentDir)
      writeFile(file, text)

proc validModule(m: string): bool =
  m.len > 0 and m.allCharsInSet(IdentChars + {'/', '`'})

const knownPyClasses = {"decimal.Decimal": "PyStdDecimal"}.toTable
  ## Python's classes whose methods prelude.nim declares, by where they are
  ## imported from.

const knownPyBuiltins = {"sorted": "pyBuiltinSorted",
  "reversed": "pyBuiltinReversed"}.toTable
  ## Python's builtins that a Nim module has of `std/algorithm` instead,
  ## and imports with `from py/builtins import sorted`: prelude.nim's, by name.

proc importsAlgorithm(stmt: string): bool =
  ## Whether the `import` or `from` statement `stmt` imports `std/algorithm`.
  var s = stmt.multiReplace(("\n", " "), ("\t", " "))
  let words = s.strip.splitWhitespace
  if words.len < 2 or words[0] notin ["import", "from"]: return false
  var at = s.find("std/")
  while at >= 0:
    var rest = s[at + 4 .. ^1].strip(trailing = false)
    if rest.startsWith("["):
      let close = rest.find(']')
      if close > 0:
        for m in rest[1 ..< close].split(','):
          if m.strip.splitWhitespace.len > 0 and m.strip.splitWhitespace[0] == "algorithm":
            return true
    elif rest.startsWith("algorithm") and
        (rest.len == 9 or rest[9] notin IdentChars):
      return true
    at = s.find("std/", at + 4)
  false

proc dropStrformat(stmt: string): string =
  ## `stmt`, an `import` or `from` statement, without `std/strformat`,
  ## whose `&"..."` and `fmt"..."` prelude.nim has (Python's f-strings), or ""
  ## if it has none. (Nim's would make each call ambiguous.)
  proc isIt(item: string): bool =
    var t = item.strip
    if t.startsWith("std/"): t = t[4 .. ^1].strip
    t == "strformat" or t.startsWith("strformat ")   # (`strformat as f`)
  let flat = stmt.multiReplace(("\n", " "), ("\t", " "))
  let body = flat.strip
  if body.startsWith("from "):
    let words = body.splitWhitespace
    return (if words.len > 1 and isIt(words[1]): " " else: "")
  if not body.startsWith("import "): return ""
  var code = body[7 .. ^1]
  var comment = ""
  let hashPos = code.find('#')
  if hashPos >= 0: (comment = code[hashPos .. ^1]; code = code[0 ..< hashPos])
  # (the items, split at the commas that are in no `[...]`)
  var items: seq[string]
  var depth = 0
  var cur = ""
  for c in code:
    if c == '[': inc depth
    elif c == ']': dec depth
    if c == ',' and depth == 0: (items.add cur; cur = "")
    else: cur.add c
  items.add cur
  var kept: seq[string]
  var found = false
  for item in items:
    let t = item.strip
    if isIt(t):
      found = true
      continue
    let open = t.find('[')
    if open > 0 and t.endsWith("]"):
      var inner: seq[string]
      for m in t[open + 1 ..< ^1].split(','):
        if m.strip.len == 0: continue
        if m.strip.splitWhitespace[0] == "strformat" and t[0 ..< open].strip == "std/":
          found = true
        else: inner.add m.strip
      if inner.len > 0: kept.add t[0 ..< open] & "[" & inner.join(", ") & "]"
    elif t.len > 0: kept.add t
  if not found: return ""
  if kept.len == 0: return " " & comment
  "import " & kept.join(", ") & (if comment.len > 0: " " & comment else: "")

proc rewritePyImports*(source: string): (string, bool) =
  ## Python modules have no Nim declarations: for the checker,
  ## `import py/math` becomes `let math = pyImport("math")` (a dynamic
  ## `PyObject`). Lines are rewritten in place so positions stay the same.
  ## Also renames `=destroy` (see below).
  var lines = source.splitLines
  var changed = false
  for line in lines.mitems:
    var code = line
    let hashPos = code.find('#')
    if hashPos >= 0: code = code[0..<hashPos]
    let body = code.strip
    let indent = line[0 ..< line.len - line.strip(trailing = false).len]
    if body.startsWith("import py/"):
      let parts = body["import py/".len .. ^1].splitWhitespace
      if parts.len notin [1, 3] or (parts.len == 3 and parts[1] != "as") or
          not validModule(parts[0]):
        continue
      let name = if parts.len == 3: parts[2] else: parts[0].split('/')[^1]
      line = indent & "let " & name & " = pyImport(" &
        parts[0].replace("/", ".").replace("`", "").escape & ")"
      changed = true
    elif body.startsWith("from py/"):
      let rest = body["from py/".len .. ^1]
      let at = rest.find(" import ")
      if at < 0 or not validModule(rest[0..<at].strip): continue
      let module = rest[0..<at].strip.replace("/", ".").replace("`", "").escape
      var lets: seq[string]
      for item in rest[at + " import ".len .. ^1].split(','):
        # `Name` or `Name as Other`
        let words = item.splitWhitespace
        if words.len notin [1, 3]: continue
        if words[^1] in ["Iterator", "Iterable", "Literal"]: continue
          # (typing's, which prelude.nim has)
        if rest[0..<at].strip == "cython/operator" and words.len == 1 and
            words[0] in ["dereference", "preincrement", "predecrement",
              "postincrement", "postdecrement"]:
          continue   # (Cython's, which prelude.nim has, typed)
        # A class, to use as a type and (as `NamePyClass`) as a value.
        # (One of Python's own that prelude.nim declares has its methods and no
        # others; any other class is a Python object.)
        if rest[0..<at].strip == "builtins" and words[0] in knownPyBuiltins:
          # (Python's builtin, as prelude.nim declares it)
          lets.add "template " & words[^1] & "(x: untyped): untyped = " &
            knownPyBuiltins[words[0]] & "(x)"
          continue
        let known = knownPyClasses.getOrDefault(
          rest[0..<at].strip.replace("/", ".") & "." & words[0], "PyObject")
        lets.add "type " & words[^1] & " = " & known & "; let " & words[^1] &
          "PyClass = PyClassOf[" & known & "]()"
      line = indent & lets.join("; ")
      changed = true
  # `import std/algorithm`: Nim's, and pyalgorithm.nim's procs of a Python
  # object besides, on the statement's last line.
  var i = 0
  while i < lines.len:
    let body = lines[i].strip
    if not (body.startsWith("import ") or body.startsWith("from ")):
      inc i
      continue
    var stop = i
    var stmt = lines[i]
    while stmt.count('[') > stmt.count(']') and stop + 1 < lines.len:
      inc stop
      stmt.add "\n" & lines[stop]
    let dropped = dropStrformat(stmt)
    if dropped.len > 0:
      # (on the statement's first line, from where it starts)
      let indent = lines[i].len - lines[i].strip(trailing = false).len
      lines[i] = lines[i][0 ..< indent] & dropped.strip
      for k in i + 1 .. stop: lines[k] = ""
      stmt = lines[i]
      stop = i
      changed = true
    if importsAlgorithm(stmt):
      var code = lines[stop]
      let hashPos = code.find('#')
      let comment = if hashPos >= 0: code[hashPos .. ^1] else: ""
      if hashPos >= 0: code = code[0 ..< hashPos]
      # (by its whole path: a module's own search path may hold another
      # `nimext/pyalgorithm`, as nimext's own source does)
      lines[stop] = code.strip(leading = false) & "; import " &
        (supportRoot() / "nimext" / "pyalgorithm").escape &
        (if comment.len > 0: " " & comment else: "")
      changed = true
    i = stop + 1
  # `raise ValueError("...")`: see `pyRaised` in prelude.nim. (Not a bare
  # `raise`, nor Nim's own `raise newException(...)`.)
  for line in lines.mitems:
    var at = -1
    let body = line.strip
    if body.startsWith("raise "): at = line.find("raise ")
    else:
      let inl = line.find(": raise ")
      if inl >= 0 and line[0 ..< inl].count('"') mod 2 == 0: at = inl + 2
    if at >= 0:
      let rest = line[at + 6 .. ^1].strip
      if rest.len > 0 and not rest.startsWith("#") and
          not rest.startsWith("newException("):
        line = line[0 ..< at + 6] & "pyRaised " & line[at + 6 .. ^1]
        changed = true
  # A `{.pyclass.}` is a Python class: with no base in Nim's terms, it is
  # the first of its `bases`, or a Python object, whose attributes are open.
  for line in lines.mitems:
    let at = line.find("{.pyclass")
    if at < 0 or not line.strip(leading = false).endsWith("= ref object"):
      continue
    var base = "PyObject"
    let b = line.find("bases:", at)
    if b >= 0:
      let open = line.find('[', b)
      var stop = open + 1
      while stop < line.len and line[stop] notin {',', ']'}: inc stop
      if open >= 0 and line[open + 1 ..< stop].strip.len > 0:
        base = line[open + 1 ..< stop].strip
    line = line.strip(leading = false) & " of " & base
    changed = true
  # `ref` is no name for a Nim module: Cython's `cpython.ref` is `pyref`.
  for line in lines.mitems:
    if "cpython/`ref`" in line and (line.strip.startsWith("from ") or
        line.strip.startsWith("import ")):
      line = line.replace("cpython/`ref`", "cpython/pyref")
      changed = true
  # A pushed `nogil` would reach enum fields too, which Nim allows no custom
  # pragma on. (The checker does not model the GIL.)
  for line in lines.mitems:
    if line.strip.startsWith("{.push ") and "nogil" in line:
      for form in [", nogil", "nogil, ", " nogil"]:
        if form in line:
          line = line.replace(form, "")
          changed = true
          break
  # `=destroy` on a class is `__dealloc__`, but Nim only allows that hook on
  # a plain `object`; give the checker an ordinary proc of the same width.
  for line in lines.mitems:
    if "`=destroy`" in line:
      line = line.replace("`=destroy`", "`xdestroy`")
      changed = true
  (lines.join("\n"), changed)

proc nimExe(): string =
  result = getEnv("NIMEXT_NIM")
  if result.len == 0: result = findExe("nim")
  if result.len == 0:
    raise newException(OSError, "`nim` not found on PATH (set NIMEXT_NIM)")

const reorder = "{.experimental: \"codeReordering\".}; " &
  "{.experimental: \"dotOperators\".}"

proc preludeImport(root: string): string =
  ## The import of prelude.nim, which each module the checker writes
  ## starts with: not Nim's `--import`, which is every module's that is
  ## not of Nim's library, one of Nim's compiler too.
  "import " & (root.parentDir / "nimext" / "prelude").escape

type
  CheckRunner* = proc (nim: string; args: seq[string]): (string, int)
    ## Runs Nim's checker with `args`, as `nim` would: its messages and its
    ## exit code. (nimext runs the semantic pass in process, and keeps what
    ## it typed: see front.nim.)

  CheckResult* = object
    output*: string         ## the compiler's messages, with the files' own paths
    code*: int              ## its exit code
    failed*: seq[string]    ## the files (absolute paths) that have errors
    lines*: Table[string, seq[(string, int)]]
      ## for each file Nim read (by its absolute path), the file and line
      ## each of its lines is from
    texts*: Table[string, string]
      ## each checked file's text (by its absolute path), as the check read
      ## it: what a later reader takes, of a file that may change meanwhile

proc mirrored*(root, file: string): string =
  ## Where the checker's copy of `file` (an absolute path) is, below `root`.
  ## A file name that is no Nim identifier (`_core.nim`) gets one that is.
  var rel = file.replace(":", "")
  while rel.len > 0 and rel[0] in {DirSep, AltSep}: rel = rel[1..^1]
  let (dir, name, ext) = splitFile(rel)
  let valid = name.len > 0 and name[0] in IdentStartChars - {'_'} and
    name.allCharsInSet(IdentChars) and "__" notin name and name[^1] != '_'
  root / dir / (if valid: name else: "nimextModule" & $name.len & "x" &
    name.multiReplace(("_", "u"), ("-", "d"), (".", "p"))) & ext

proc errorFile(line: string): string =
  ## The file of a `file(line, col) Error: ...` message, or "".
  let at = line.find(") Error: ")
  if at < 0: return
  let open = line.rfind('(', 0, at)
  if open > 0 and line[open + 1 ..< at].allCharsInSet(Digits + {',', ' '}):
    result = line[0 ..< open]

# --- import cycles ------------------------------------------------------------
#
# Nim reads a module that imports the one importing it before that one is
# done: it sees only what was declared above the `import`. The modules of a
# cycle are therefore checked as one module, made of their imports, then
# their types in one type section (so that they can name each other), then
# the rest of each. The file of each of them only exports that module.

type
  Origin = tuple
    file: string      ## "" for a line that is in no file
    line: int
    shift: int        ## columns added before the line's text
    mark: int         ## where `soleMark` starts on the line (1-based), or 0

  Imports* = Table[string, seq[(int, string)]]
    ## for each module, by file: the line of each import statement that
    ## names a `.nim` module, and that module's file

proc cycles(files: seq[string]; imports: Imports): seq[seq[string]] =
  ## The groups of two or more of `files` that import each other (strongly
  ## connected components), each in the order of `files`.
  var index, low: Table[string, int]
  var stack: seq[string]
  var onStack: HashSet[string]
  var found: seq[seq[string]]
  var count = 0
  proc visit(v: string) =
    index[v] = count
    low[v] = count
    inc count
    stack.add v
    onStack.incl v
    for (_, w) in imports.getOrDefault(v):
      if w notin files: continue
      if w notin index:
        visit(w)
        low[v] = min(low[v], low[w])
      elif w in onStack:
        low[v] = min(low[v], index[w])
    if low[v] == index[v]:
      var group: seq[string]
      while true:
        let w = stack.pop
        onStack.excl w
        group.add w
        if w == v: break
      if group.len > 1: found.add group
  for f in files:
    if f notin index: visit(f)
  for group in found:
    result.add files.filterIt(it in group)

proc mentions(n: PNode; names: openArray[string]): bool =
  if n.kind == nkIdent: return n.ident.s in names
  for i in 0 ..< n.safeLen:
    if mentions(n[i], names): return true

proc forwardDecl(n: PNode; declared: PNode = nil): string =
  ## `proc f(x: T): R {.pragmas.}` for the proc `n`, or "" where Nim takes
  ## no forward declaration (a generic proc) or `n` is one already. With
  ## the pragmas of `declared` too, the source's own declaration of it.
  if n.kind notin {nkProcDef, nkFuncDef, nkMethodDef} or
      n[bodyPos].kind == nkEmpty or n[genericParamsPos].kind != nkEmpty or
      mentions(n[paramsPos], ["untyped", "typed", "static"]) or
      mentions(n[paramsPos][0], ["auto"]):
    return ""
  let decl = copyTree(n)
  decl[bodyPos] = newNode(nkEmpty)
  if declared != nil and declared[pragmasPos].kind == nkPragma:
    if decl[pragmasPos].kind != nkPragma: decl[pragmasPos] = newNode(nkPragma)
    var has: seq[string]
    for p in decl[pragmasPos]: has.add renderTree(p, {renderNoComments})
    for p in declared[pragmasPos]:
      if renderTree(p, {renderNoComments}) notin has: decl[pragmasPos].add copyTree(p)
  renderTree(decl, {renderNoComments}).replace("\n", " ")

# --- classes as values ------------------------------------------------------
#
# To Python a class is a value too: `C(args)`, `C.MEMBER`, `(name, C)`. To
# Nim `C` is a type. For a `{.pyclass.}` and for what a module imports from
# Python, the checker's copy of a module names `CPyClass`, a `PyClassOf[C]`
# (see prelude.nim), wherever `C` stands for a value.

const classSuffix = "PyClass"
const generated = "\1nimext-generated"   ## in place of a path, in Nim's output
const builtinClasses = ["PyObject", "PyDict", "PyList", "PyTuple", "PySet",
  "PyBytes", "PyInt", "PyFloat", "PyBool", "PyStr"]   ## (see prelude.nim)
const typeTakers = ["cast", "typedesc", "seq", "array", "openArray", "set",
  "varargs", "sink", "lent", "static", "range", "ptr", "ref"]

type
  Edit = tuple[line, col, cut: int; text: string]
    ## at `col` of `line`, `text` for `cut` characters

  Module = object
    file: string
    lines: seq[string]            ## its text, as the checker reads it
    tree: PNode
    classes: seq[(string, int)]   ## its classes, and their lines
    edits: seq[Edit]
    methods: seq[string]          ## the names of its classes' methods
    extra: seq[(string, string)]  ## imports to add: a module, the line
    shift: Table[int, int]        ## by line: columns that an edit moved it
    pyNames: seq[string]          ## what it imports from Python modules
    drop: HashSet[int]            ## lines that the checker does not read
    cycleRoutines: HashSet[string]  ## the procs of its import cycle
    structs: HashSet[string]        ## C's structs, of every file read
    topLevelProcs: bool             ## (see `checkFiles`)
    shared: bool                    ## `nimext_shared.nim` is written
    cycleClasses: HashSet[string]   ## the classes of its import cycle
    declaredBy, bodiedBy: HashSet[string]
      ## the procs of an included file that the module which includes it
      ## declares before, and those it has the bodies of: see
      ## `includedForwards`
    problems: seq[(int, int, string)]
      ## what the checker itself reports: a line, a column, the message
    finals: HashSet[string]       ## its classes that are `{.final.}`
    iterated, asked: HashSet[string]
      ## its classes with `__iter__` or `__getitem__`, and those too with
      ## `__contains__`: `for x in it`, `x in it`
    callables: Table[string, seq[string]]
      ## each class's fields of any Python object, which may hold what is
      ## called
    renamed: Table[string, string]  ## its names that the checker renames
    bases: Table[string, string]    ## the class that each class is `of`
    members: Table[string, HashSet[string]]  ## each class's fields
    hidden: Table[string, HashSet[string]]
      ## each class's fields that Python does not see: C's only
    added: Table[string, seq[string]]
      ## the attributes that only a class's subclasses have

proc declName(n: PNode): string =
  ## The name that `n` declares; of `` `_ Name` `` it is `_Name`.
  var name = n
  while name.kind in {nkPragmaExpr, nkPostfix} and name.len > 0:
    name = if name.kind == nkPostfix: name[1] else: name[0]
  if name.kind == nkIdent: result = name.ident.s
  elif name.kind == nkAccQuoted:
    for part in name:
      if part.kind == nkIdent: result.add part.ident.s

proc written(name: string): string =
  ## `name` as Nim reads it: `` `_ Name` `` for `_Name`, which is no
  ## identifier of Nim's.
  ## (and `` `_ name _` `` for `_name_`)
  var first = 0
  var last = name.high
  while first < last and name[first] == '_': inc first
  while last > first and name[last] == '_': dec last
  "`" & "_ ".repeat(first) & name[first .. last] &
    " _".repeat(name.high - last) & "`"

proc hasPragma(name: PNode; pragma: string): bool =
  if name.kind != nkPragmaExpr: return false
  for p in name[^1]:
    let head = if p.kind in {nkExprColonExpr, nkCall} and p.len > 0: p[0]
               else: p
    if head.kind == nkIdent and cmpIgnoreStyle(head.ident.s, pragma) == 0:
      return true

const soleMark = "discard nimextSole; "
  ## what the checker writes before a body that is one expression

proc renameEdits(tree: PNode; lines: seq[string]; name, suffix: string):
    seq[Edit] =
  ## Where the module-level `name` is written in `tree`, in any of Nim's
  ## spellings of it and inside an f-string, to add `suffix` there. Not
  ## where the word is a keyword argument, a field or a method, nor in a
  ## proc that has a parameter or a variable of that name.
  let wanted = nimIdentNormalize(name)
  var edits: seq[Edit]
  proc word(l, c: int): string =
    if l in 1 .. lines.len and c >= 0:
      var e = c
      while e < lines[l - 1].len and lines[l - 1][e] in IdentChars: inc e
      result = lines[l - 1][c ..< e]
  proc at(l, c: int) =
    let w = word(l, c)
    if w.len > 0 and nimIdentNormalize(w) == wanted and
        (c == 0 or lines[l - 1][c - 1] notin IdentChars):
      edits.add (l, c + w.len, 0, suffix)
  proc isName(n: PNode): bool =
    var n = n
    while n.kind in {nkPragmaExpr, nkPostfix} and n.len > 0:
      n = if n.kind == nkPostfix: n[1] else: n[0]
    n.kind == nkIdent and nimIdentNormalize(n.ident.s) == wanted
  proc declares(n: PNode; top: bool): bool =
    ## Whether a proc's parameters or body declare the name.
    case n.kind
    of nkIdentDefs, nkConstDef, nkVarTuple:
      for i in 0 ..< n.len - 2:
        if isName(n[i]): return true
    of nkForStmt:
      for i in 0 ..< n.len - 2:
        if isName(n[i]): return true
        if n[i].kind == nkVarTuple and declares(n[i], false): return true
    of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkLambda:
      if not top: return false
    else: discard
    for i in 0 ..< n.safeLen:
      if n[i].kind notin {nkIdent, nkEmpty} and declares(n[i], false):
        return true
  proc fstring(lit: PNode) =
    let (l, start) = (lineOf(lit), colOf(lit) - 1)
    if l notin 1 .. lines.len or start < 0: return
    let text = lines[l - 1]
    var c = text.find('"', start)
    if c < 0: return
    let triple = text.continuesWith("\"\"\"", c)   # (on its one line)
    c += (if triple: 3 else: 1)
    var depth = 0
    while c < text.len and (if triple: not text.continuesWith("\"\"\"", c)
                            else: text[c] != '"'):
      if text[c] == '\\': inc c
      elif text[c] == '{': inc depth
      elif text[c] == '}': dec depth
      elif depth > 0 and text[c] in IdentStartChars and
          text[c - 1] notin IdentChars + {'.'}:
        at(l, c)
        while c + 1 < text.len and text[c + 1] in IdentChars: inc c
      inc c
  proc walk(n: PNode) =
    case n.kind
    of nkIdent:
      if nimIdentNormalize(n.ident.s) == wanted: at(lineOf(n), colOf(n) - 1)
    of nkAccQuoted:
      # (`` `=getattr` ``: the suffix inside the quotes)
      if nimIdentNormalize(declName(n)) == wanted:
        let l = lineOf(n)
        if l in 1 .. lines.len:
          let open = lines[l - 1].rfind('`', 0, max(colOf(n) - 1, 0))
          let start = if open >= 0: open else: colOf(n) - 1
          let close = lines[l - 1].find('`', start + 1)
          if close > start: edits.add (l, close, 0, suffix)
    of nkTableConstr, nkBracket, nkCurly:
      for item in n:   # (`{name: v}`, `[name: v]`: the key is a value)
        if item.kind == nkExprColonExpr:
          for c in item: walk(c)
        else: walk(item)
    of nkExprEqExpr, nkExprColonExpr:
      for i in 1 ..< n.len: walk(n[i])   # (not a keyword argument's name)
    of nkDotExpr:
      walk(n[0])                         # (not a field or a method)
    of nkRecList:
      for def in n:
        if def.kind == nkIdentDefs:
          walk(def[^2])
          walk(def[^1])
        else: walk(def)
    of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkLambda:
      if not declares(n, true):
        for i in 0 ..< n.len: walk(n[i])
    of nkPrefix:
      if n.len == 2 and n[0].kind == nkIdent and n[0].ident.s == "&" and
          n[1].kind in {nkStrLit .. nkTripleStrLit}:
        fstring(n[1])
      else:
        for i in 0 ..< n.len: walk(n[i])
    of nkCallStrLit:
      if n[0].kind == nkIdent and n[0].ident.s in ["fmt", "f"]: fstring(n[1])
    else:
      for i in 0 ..< n.safeLen: walk(n[i])
  walk(tree)
  edits

proc closing(lines: seq[string]; line, col: int): (int, int)
proc firstPos(n: PNode; at: var (int, int))

proc cDeclType(decl: string): string =
  ## C's declaration of a type, as `cython.typedef` takes it, to Nim:
  ## `int (*f)(void *opaque, int n)` is `proc (a0: pointer; a1: cint): cint
  ## {.cdecl.}`, `unsigned int` is `cuint`.
  const words = {"char": "cchar", "int": "cint", "unsigned": "cuint",
    "unsigned int": "cuint", "long": "clong", "unsigned long": "culong",
    "long long": "clonglong", "unsigned long long": "culonglong",
    "short": "cshort", "unsigned short": "cushort", "unsigned char": "uint8",
    "signed char": "int8", "float": "cfloat", "double": "cdouble",
    "size_t": "csize_t"}.toTable
  const keys = ["char", "int", "unsigned", "signed", "long", "short", "float",
    "double", "void"]
  proc one(text: string; named: bool): string =
    var stars = text.count('*')
    var parts: seq[string]
    for w in text.replace("*", " ").splitWhitespace:
      if w notin ["const", "struct", "volatile", "restrict"]: parts.add w
    if named and parts.len > 1 and parts[^1] notin keys: parts.setLen parts.len - 1
    var base = parts.join(" ")
    if base == "void":
      if stars == 0: return ""
      base = "pointer"
      dec stars
    else:
      base = words.getOrDefault(base, base)
      # (to Nim a proc that gives a `ptr Const[T]` is not one that gives a
      # `ptr T`)
      if "const" in text.replace("*", " ").splitWhitespace:
        base = "Const[" & base & "]"
    "ptr ".repeat(stars) & base
  let star = decl.find("(*")
  if star < 0: return one(decl, false)
  let close = decl.find(')', star)
  let open = decl.find('(', max(close, 0))
  let last = decl.rfind(')')
  if close < 0 or open < 0 or last < open: return "pointer"
  var params: seq[string]
  let listed = decl[open + 1 ..< last].split(',')
  for i, p in listed:
    let t = one(p, true)
    if t.len > 0: params.add "a" & $i & ": " & t
  let ret = one(decl[0 ..< star], false)
  "(proc (" & params.join("; ") & ")" & (if ret.len > 0: ": " & ret else: "") &
    " {.cdecl" & (if "noexcept" in decl[last .. ^1]: ", raises: []" else: "") &
    ".})"

proc prepare(file, source: string): Module =
  result = Module(file: file, lines: source.splitLines,
    tree: parseNim(source, file).tree)
  for line in result.lines:
    if "PyClass = PyClassOf[" in line:
      for piece in line.strip.split("; "):
        let words = piece.splitWhitespace
        if words.len > 1 and words[0] == "type": result.pyNames.add words[1]
  for section in result.tree:
    if section.kind == nkImportStmt and section.len == 1 and
        section[0].kind == nkInfix and section[0].len == 3 and
        section[0][0].kind == nkIdent and section[0][0].ident.s == "as":
      # `import m as name`: the module's names are `name.x`, and do not
      # clash with the names that a `from ... import` gives. (One of Nim's
      # library or its compiler is Nim's: its names too, as Nim has them.)
      var head = section[0][1]
      while head.kind in {nkInfix, nkPrefix} and head.len >= 2: head = head[1]
      let nims = head.kind == nkIdent and head.ident.s in ["std", "compiler", "pkg"]
      let (l, c) = (lineOf(section), colOf(section) - 1)
      if not nims and l in 1 .. result.lines.len and '#' notin result.lines[l - 1] and
          result.lines[l - 1].continuesWith("import ", c):
        result.edits.add (l, c, 6, "from")
        result.edits.add (l, result.lines[l - 1].len, 0, " import nil")
    if section.kind in {nkLetSection, nkConstSection} and section.len == 1 and
        section[0].kind in {nkIdentDefs, nkConstDef} and
        section[0][^1].kind == nkBracketExpr and
        section[0][^1][0].kind == nkIdent and
        section[0][^1][0].ident.s == "Literal":
      # `let Kind = Literal["a", "b"]` names a type
      let (l, c) = (lineOf(section), colOf(section) - 1)
      let word = if section.kind == nkLetSection: "let" else: "const"
      if l in 1 .. result.lines.len and
          result.lines[l - 1].continuesWith(word & " ", c):
        result.edits.add (l, c, word.len, "type")
    if section.kind in {nkLetSection, nkConstSection} and section.len == 1 and
        section[0].kind in {nkIdentDefs, nkConstDef} and
        section[0][^1].kind == nkCall and section[0][^1].len >= 2 and
        section[0][^1][0].kind == nkDotExpr and
        section[0][^1][0][0].kind == nkIdent and
        section[0][^1][0][0].ident.s == "cython" and
        section[0][^1][0][1].kind == nkIdent and
        section[0][^1][0][1].ident.s in ["struct", "union", "typedef"]:
      # `let T = cython.struct(a = A, b = B)` and `cython.typedef("C's")`
      # name a type: to Nim a tuple of those fields, and what C's
      # declaration says.
      let call = section[0][^1]
      let (l, c) = (lineOf(section), colOf(section) - 1)
      let word = if section.kind == nkLetSection: "let" else: "const"
      let (cl, cc) = (lineOf(call[0][0]), colOf(call[0][0]) - 1)
      if l in 1 .. result.lines.len and cl == l and
          result.lines[l - 1].continuesWith(word & " ", c) and
          result.lines[l - 1].continuesWith("cython.", cc):
        let line = result.lines[l - 1]
        let open = cc + len("cython.") + call[0][1].ident.s.len
        let stop = if open < line.len and line[open] == '(':
                     closing(result.lines, l, open) else: (0, 0)
        if call[0][1].ident.s == "typedef":
          if stop[0] == l and call[1].kind in {nkStrLit .. nkTripleStrLit}:
            result.edits.add (l, c, word.len, "type")
            result.edits.add (l, cc, stop[1] + 1 - cc, cDeclType(call[1].strVal))
        elif stop[0] == l:
          var colons: seq[Edit]
          for i in 1 ..< call.len:
            if call[i].kind != nkExprEqExpr or lineOf(call[i][1]) != l:
              colons.setLen 0
              break
            var first = (high(int), high(int))
            firstPos(call[i][1], first)
            var eq = first[1] - 2
            while eq > open and line[eq] != '=': dec eq
            colons.add (l, eq, 1, ":")
          if colons.len == call.len - 1:
            result.edits.add (l, c, word.len, "type")
            result.edits.add (l, cc, open + 1 - cc, "tuple[")
            result.edits.add colons
            result.edits.add (l, stop[1], 1, "]")
            # (`cython.pointer[T]` is `ptr T`)
            var at = line.find("cython.pointer[", open)
            while at >= 0 and at < stop[1]:
              let shut = closing(result.lines, l, at + len("cython.pointer"))
              if shut[0] == l:
                result.edits.add (l, at, len("cython.pointer["), "ptr (")
                result.edits.add (l, shut[1], 1, ")")
              at = line.find("cython.pointer[", at + 1)
    if section.kind != nkTypeSection: continue
    for def in section:
      # An anonymous enum's name is nothing to C: each file may use it.
      if def.kind == nkTypeDef and hasPragma(def[0], "final"):
        let name = declName(if def[0].kind == nkPragmaExpr: def[0][0]
                            else: def[0])
        if name.len > 0: result.finals.incl name
      if def.kind == nkTypeDef and hasPragma(def[0], "anonymous"):
        var name = def[0]
        while name.kind in {nkPragmaExpr, nkPostfix} and name.len > 0:
          name = if name.kind == nkPostfix: name[1] else: name[0]
        if name.kind == nkIdent:
          result.edits.add renameEdits(result.tree, result.lines,
            name.ident.s, "Of" & toHex(fnv1a(file)))
    for def in section:
      # A class is a `ref object`, with `{.pyclass.}` or not.
      if def.kind != nkTypeDef or def[^1].kind != nkRefTy or
          def[^1].len == 0 or def[^1][0].kind != nkObjectTy:
        continue
      result.classes.add (declName(def[0]), lineOf(def))
      let body = def[^1][0]
      let cls = declName(def[0])
      result.members[cls] = initHashSet[string]()
      if body.len > 1 and body[1].kind == nkOfInherit and body[1].len > 0:
        var base = body[1][0]
        if base.kind == nkDotExpr: base = base[1]
        result.bases[cls] = declName(base)
      if body[^1].kind != nkRecList: continue
      let classExported = def[0].kind == nkPostfix or
        def[0].kind == nkPragmaExpr and def[0][0].kind == nkPostfix
      for field in body[^1]:
        if field.kind == nkIdentDefs:
          for i in 0 ..< field.len - 2:
            let name = declName(field[i])
            if name.len > 0: result.members[cls].incl name
            # (as the translator makes it: `{.readonly.}` and `{.public.}`
            # fields are Python's, and an exported one of a class that is
            # not; any other is a C field, which Python cannot find)
            var pragmas: seq[string]
            var exported = false
            var at = field[i]
            while at.kind in {nkPostfix, nkPragmaExpr} and at.len > 0:
              if at.kind == nkPostfix:
                exported = true
                at = at[1]
              else:
                for p in at[1]:
                  let q = if p.kind == nkExprColonExpr: p[0] else: p
                  if q.kind == nkIdent: pragmas.add q.ident.s
                at = at[0]
            if name.len > 0 and "readonly" notin pragmas and
                "public" notin pragmas and not (exported and not classExported):
              result.hidden.mgetOrPut(cls, initHashSet[string]()).incl name
        if field.kind == nkIdentDefs and field[^2].kind == nkIdent and
            field[^2].ident.s == "PyObject":
          # (it may hold what is called: `self.read(n)`)
          for i in 0 ..< field.len - 2:
            var name = field[i]
            while name.kind in {nkPostfix, nkPragmaExpr}:
              name = if name.kind == nkPostfix: name[1] else: name[0]
            if name.kind == nkIdent:
              result.callables.mgetOrPut(cls, @[]).add name.ident.s
        if field.kind == nkIdentDefs and field[^2].kind == nkIdent and
            field[^2].ident.s == "auto" and
            lineOf(field[^2]) in 1 .. result.lines.len and
            result.lines[lineOf(field[^2]) - 1].continuesWith("auto",
              colOf(field[^2]) - 1):
          # (`auto` is no type of a field, to Nim: see `pyAutoField` in
          # prelude.nim)
          result.edits.add (lineOf(field[^2]), colOf(field[^2]) - 1, 4,
            "pyAutoField(auto)")
        # A Python class's attributes (`NAME = value`, as an enum's members)
        # are no fields to Nim: they are attributes of `CPyClass`.
        if field.kind in {nkRecCase, nkRecWhen, nkCommentStmt, nkNilLit} or
            (field.kind == nkIdentDefs and field[^2].kind != nkEmpty):
          continue
        var l = lineOf(field)
        let indent = result.lines[l - 1].len -
          result.lines[l - 1].strip(trailing = false).len
        result.drop.incl l
        # (with what continues it: a value on more lines, its comment)
        while l < result.lines.len:
          let next = result.lines[l]
          if next.strip.len == 0 or
              next.len - next.strip(trailing = false).len <= indent: break
          inc l
          result.drop.incl l

const nimKeywords = ["addr", "and", "as", "asm", "bind", "block", "break",
  "case", "cast", "concept", "const", "continue", "converter", "defer",
  "discard", "distinct", "div", "do", "elif", "else", "end", "enum", "except",
  "export", "finally", "for", "from", "func", "if", "import", "in", "include",
  "interface", "is", "isnot", "iterator", "let", "macro", "method", "mixin",
  "mod", "nil", "not", "notin", "object", "of", "or", "out", "proc", "ptr",
  "raise", "ref", "return", "shl", "shr", "static", "template", "try",
  "tuple", "type", "using", "var", "when", "while", "xor", "yield"]

proc fstringNames(n: PNode; names: var seq[string]) =
  ## The names in the `{...}` fields of the f-strings of `n`.
  var lit: PNode
  if n.kind == nkPrefix and n.len == 2 and n[0].kind == nkIdent and
      n[0].ident.s == "&":
    lit = n[1]
  elif n.kind in {nkCallStrLit, nkCall, nkCommand} and n.len == 2 and
      n[0].kind == nkIdent and n[0].ident.s in ["fmt", "f"]:
    lit = n[1]
  if lit != nil and lit.kind in {nkStrLit .. nkTripleStrLit}:
    var depth = 0
    var word = ""
    for ch in lit.strVal & " ":
      if ch == '{': inc depth
      elif ch == '}': depth = max(depth - 1, 0)
      if depth > 0 and ch in IdentChars:
        word.add ch
      else:
        if word.len > 0 and word[0] in IdentStartChars and
            word notin nimKeywords and word notin names:
          names.add word
        word = ""
    return
  for i in 0 ..< n.safeLen: fstringNames(n[i], names)

proc firstPos(n: PNode; at: var (int, int)) =
  ## Where the text of `n` starts. (An infix's own position is its
  ## operator's.)
  if n.kind notin {nkEmpty, nkCommentStmt} and lineOf(n) > 0 and
      (lineOf(n), colOf(n)) < at:
    at = (lineOf(n), colOf(n))
  for i in 0 ..< n.safeLen: firstPos(n[i], at)

proc fstringEdits(m: var Module) =
  ## Nim puts declarations in order by the names that each has: not those
  ## inside an f-string's text. A proc with one starts by naming them.
  for n in m.tree:
    if n.kind notin {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef} or
        n[bodyPos].kind == nkEmpty:
      continue
    var names: seq[string]
    fstringNames(n[bodyPos], names)
    if names.len == 0: continue
    var at = (high(int), high(int))
    firstPos(n[bodyPos], at)
    let (l, c) = (at[0], at[1] - 1)
    if l notin 1 .. m.lines.len or c > m.lines[l - 1].len: continue
    # (a first statement that starts its line, or follows the header's `=`)
    let before = m.lines[l - 1][0 ..< c].strip
    if before.len > 0 and not before.endsWith("="): continue
    let text = "pyNames(" & names.join(", ") & "); "
    m.edits.add (l, c, 0, text)
    m.shift[l] = m.shift.getOrDefault(l) + text.len

proc shape(n: PNode; count: int): string =
  ## `(PyObject, (PyObject, PyObject))` for the names `a, (b, c)`: the first
  ## `count` sons of `n`.
  var parts: seq[string]
  for i in 0 ..< count:
    if n[i].kind == nkVarTuple:
      var inner = n[i].len
      while inner > 0 and n[i][inner - 1].kind == nkEmpty: dec inner
      parts.add shape(n[i], inner)
    else:
      parts.add "PyDyn"
  "(" & parts.join(", ") & (if parts.len == 1: ",)" else: ")")

proc closing(lines: seq[string]; line, col: int): (int, int) =
  ## Where the bracket that opens at `col` (0-based) of `line` (1-based)
  ## closes; `(0, 0)` when it does not.
  var depth = 0
  var l = line
  var c = col
  while l <= lines.len:
    let text = lines[l - 1]
    while c < text.len:
      case text[c]
      of '"':
        inc c
        while c < text.len and text[c] != '"':
          if text[c] == '\\': inc c
          inc c
      of '\'':
        # (`'\''` first: its third character is a quote too)
        if c + 3 < text.len and text[c + 1] == '\\' and text[c + 3] == '\'':
          c += 3
        elif c + 2 < text.len and text[c + 2] == '\'': c += 2
      of '#':
        c = text.len
      of '(', '[', '{': inc depth
      of ')', ']', '}':
        dec depth
        if depth == 0: return (l, c)
      else: discard
      inc c
    inc l
    c = 0

const knownExceptions = block:
  ## The exception classes that are types to Nim: its own and pytypes.nim's.
  var names = @["Exception", "CatchableError", "Defect", "BaseException",
    "ValueError", "KeyError", "OSError", "IOError", "EOFError", "IndexError",
    "OverflowError", "AssertionError", "ArithmeticError",
    "FloatingPointError"]
  for line in pytypesSource.splitLines:
    let words = line.splitWhitespace
    if words.len >= 4 and words[1] == "=" and words[2] == "object" and
        words[0].endsWith("*"):
      names.add words[0][0 .. ^2]
  names

proc genericDotEdits(m: var Module) =
  ## In a proc that is generic (a parameter of `auto`), Nim reads
  ## `x.name(args)` as a call of a `name` it knows before it knows what `x`
  ## is: so `logger.log(msg)` of a Python object is the module's own `log`.
  ## There the call is written `pyDotOf(x, name, args)`, which is read when
  ## `x` is known: see prelude.nim.
  var modules: HashSet[string]
  for n in m.tree:
    if n.kind in {nkImportStmt, nkFromStmt, nkImportExceptStmt}:
      let last = if n.kind == nkImportStmt: n.len - 1 else: 0
      for i in 0 .. last:
        var name = n[i]
        if name.kind == nkInfix and name.len == 3 and
            name[0].kind == nkIdent and name[0].ident.s == "as":
          name = name[2]
        while name.kind in {nkInfix, nkPrefix, nkDotExpr} and name.len > 0:
          name = name[^1]
        if name.kind == nkIdent: modules.incl name.ident.s
  let lines = m.lines
  var edits: seq[Edit]
  proc walk(n: PNode) =
    if n.kind == nkCall and n[0].kind == nkDotExpr and n[0].len == 2 and
        n[0][1].kind in {nkIdent, nkAccQuoted} and
        not (n[0][0].kind == nkIdent and n[0][0].ident.s in modules):
      var spread = false
      for i in 1 ..< n.len:
        if n[i].kind == nkPrefix and n[i][0].kind == nkIdent and
            n[i][0].ident.s in ["*", "**"]:
          spread = true
      var start = (high(int), high(int))
      firstPos(n[0][0], start)
      let field = n[0][1]
      let (l, c) = (lineOf(field), colOf(field) - 1)
      if not spread and l == start[0] and l in 1 .. lines.len and c > 0 and
          c <= lines[l - 1].len and lines[l - 1][c - 1] == '.':
        let line = lines[l - 1]
        var stop = c
        if stop < line.len and line[stop] == '`':
          inc stop
          while stop < line.len and line[stop] != '`': inc stop
          inc stop
        else:
          while stop < line.len and line[stop] in IdentChars: inc stop
        if stop < line.len and line[stop] == '(':
          edits.add (l, start[1] - 1, 0, "pyDotOf(")
          edits.add (l, c - 1, 1, ", ")
          edits.add (l, stop, 1, if n.len > 1: ", " else: "")
    for i in 0 ..< n.safeLen: walk(n[i])
  for n in m.tree:
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef} and
        n[bodyPos].kind != nkEmpty and
        (n[genericParamsPos].kind != nkEmpty or
         (n[paramsPos].kind == nkFormalParams and
          mentions(n[paramsPos], ["auto"]))):
      walk(n[bodyPos])
  m.edits.add edits

const neverNil = ["PyStr", "PyList", "PyDict", "PyTuple", "PyListOf",
  "PyDictOf", "PyTupleOf", "PyInt", "PyFloat", "int", "float", "float64",
  "PyBytes", "PySet", "PySetOf", "PyBool", "bool", "PyKwargs"]   ## (see `pyNilOf` in prelude.nim)

proc callbackEdits(mods: var seq[Module]) =
  ## A proc that is handed on as a value (`ctx.callback = interrupt_cb`,
  ## `avio_alloc_context(..., pyio_read, ...)`) is a C function, as each is
  ## to Cython: so it is `{.cdecl.}` to Nim, whose own calling convention is
  ## another.
  # A Nim proc of the run's whose parameter is a proc type of no calling
  # convention, a closure (`pred: proc (x: T): bool`), takes Nim's procs,
  # not C's: a proc handed only there stays Nim's.
  var closureParams: Table[string, seq[int]]   # (its name: their positions)
  for m in mods:
    for n in m.tree:
      if n.kind notin {nkProcDef, nkFuncDef} or n[paramsPos].kind != nkFormalParams or
          mentions(n[pragmasPos], ["importc"]):
        continue
      var k = 0
      for i in 1 ..< n[paramsPos].len:
        let d = n[paramsPos][i]
        if d.kind != nkIdentDefs: continue
        let ty = d[^2]
        let plain = ty.kind == nkProcTy and
          (ty.len < 2 or ty[1].kind == nkEmpty or
           not mentions(ty[1], ["cdecl", "stdcall", "noconv", "nimcall", "inline"]))
        for _ in 0 ..< d.len - 2:
          if plain: closureParams.mgetOrPut(declName(n[namePos]), @[]).add k
          inc k
  var handed: HashSet[string]
  proc value(n: PNode) =
    if n.kind == nkIdent: handed.incl n.ident.s
    elif n.kind == nkExprEqExpr and n.len == 2: value(n[1])
  proc collect(n: PNode) =
    case n.kind
    of nkAsgn, nkFastAsgn:
      value(n[1])
    of nkCall, nkCommand:
      # (`f(a, p)` and `a.f(p)`: the parameter each argument is)
      var callee = ""
      var shift = -1
      if n[0].kind == nkIdent: callee = n[0].ident.s
      elif n[0].kind == nkDotExpr and n[0][1].kind == nkIdent:
        (callee = n[0][1].ident.s; shift = 0)
      let closures = closureParams.getOrDefault(callee)
      for i in 1 ..< n.len:
        if n[i].kind == nkIdent and i + shift in closures: continue
        value(n[i])
    of nkCast:
      if n.len == 2: value(n[1])
    of nkIdentDefs, nkConstDef:
      value(n[^1])
    else: discard
    for i in 0 ..< n.safeLen: collect(n[i])
  for m in mods: collect(m.tree)
  const own = ["def", "cpdef", "cdecl", "importc", "property", "setter",
    "inline", "compileTime", "classmethod"]
  for m in mods.mitems:
    for n in m.tree:
      if n.kind notin {nkProcDef, nkFuncDef} or
          n[genericParamsPos].kind != nkEmpty or n[bodyPos].kind == nkEmpty:
        continue
      var name = n[namePos]
      if name.kind == nkPostfix: name = name[1]
      if name.kind != nkIdent or name.ident.s notin handed: continue
      if n[paramsPos].kind == nkFormalParams and
          mentions(n[paramsPos], ["auto", "typedesc"]):
        continue
      let pragma = n[pragmasPos]
      if pragma.kind == nkPragma:
        var skip = false
        for p in pragma:
          let head = if p.kind in {nkExprColonExpr, nkCall} and p.len > 0: p[0]
                     else: p
          if head.kind == nkIdent and head.ident.s in own: skip = true
        let (l, c) = (lineOf(pragma), colOf(pragma) - 1)
        if not skip and l in 1 .. m.lines.len and
            m.lines[l - 1].continuesWith("{.", c):
          m.edits.add (l, c + 2, 0, "cdecl, ")
      else:
        # before the `=` of the body
        var at = (high(int), high(int))
        firstPos(n[bodyPos], at)
        var (l, c) = (at[0], at[1] - 2)
        var found = false
        while l >= lineOf(n) and l in 1 .. m.lines.len and not found:
          c = min(c, m.lines[l - 1].len - 1)
          while c >= 0 and m.lines[l - 1][c] != '=': dec c
          if c >= 0: found = true
          else:
            dec l
            c = high(int)
        if found: m.edits.add (l, c, 0, "{.cdecl.} ")

proc kwargsEdits(mods: var seq[Module]) =
  ## `g.add("buffer", name = n, size = s)`, of a proc that takes
  ## `kwargs: PyKwargs`: the names that are none of its parameters are its
  ## keyword arguments. Such a call is written `pyKwCall(["its", "names"],
  ## call)`: see prelude.nim.
  var params: Table[string, HashSet[string]]
  var takers: HashSet[string]
  var own: Table[string, HashSet[string]]   # of those that take `kwargs`
  proc collect(n: PNode) =
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef} and
        n[paramsPos].kind == nkFormalParams:
      var names: HashSet[string]
      var takes = false
      for i in 1 ..< n[paramsPos].len:
        let p = n[paramsPos][i]
        if p.kind != nkIdentDefs: continue
        if p[^2].kind == nkIdent and p[^2].ident.s == "PyKwargs": takes = true
        for k in 0 ..< p.len - 2:
          if p[k].kind == nkIdent: names.incl p[k].ident.s
          elif p[k].kind == nkAccQuoted and p[k].len == 1 and
              p[k][0].kind == nkIdent:
            names.incl p[k][0].ident.s
      # (the names of every proc of that name: which one is called is not
      # known here)
      let name = declName(n[namePos])
      if name.len > 0:
        params.mgetOrPut(name, initHashSet[string]()).incl names
        if takes:
          takers.incl name
          own.mgetOrPut(name, initHashSet[string]()).incl names
    for i in 0 ..< n.safeLen: collect(n[i])
  for m in mods: collect(m.tree)
  if takers.len == 0: return
  for m in mods.mitems:
    let lines = m.lines
    var edits: seq[Edit]
    proc walk(n: PNode) =
      if n.kind == nkCall and n.len > 1 and
          n[0].kind in {nkIdent, nkDotExpr}:
        let callee = if n[0].kind == nkIdent: n[0] else: n[0][1]
        if callee.kind == nkIdent and callee.ident.s in takers:
          var extra = false
          var spread = false
          for i in 1 ..< n.len:
            if n[i].kind == nkExprEqExpr and n[i][0].kind == nkIdent and
                n[i][0].ident.s notin own[callee.ident.s]:
              extra = true
            if n[i].kind == nkPrefix and n[i][0].kind == nkIdent and
                n[i][0].ident.s in ["*", "**"]:
              spread = true   # (see `pySpread`)
          if spread: extra = false
          var start = (high(int), high(int))
          firstPos(n[0], start)
          let (l, c) = (lineOf(callee), colOf(callee) - 1 + callee.ident.s.len)
          if extra and l in 1 .. lines.len and c < lines[l - 1].len and
              lines[l - 1][c] == '(' and start[0] in 1 .. lines.len:
            let stop = closing(lines, l, c)
            if stop[0] > 0:
              var known: seq[string]
              for name in own[callee.ident.s]: known.add name.escape
              known.sort()
              edits.add (start[0], start[1] - 1, 0,
                "pyKwCall([" & known.join(", ") & "], ")
              edits.add (stop[0], stop[1] + 1, 0, ")")
      for i in 0 ..< n.safeLen: walk(n[i])
    walk(m.tree)
    m.edits.add edits

proc sharedMembers(mods: var seq[Module]; root: string) =
  ## A member that two classes have (`candidate.device_type`, `x.update(y)`,
  ## of an object that may be of either): of an unchecked Python value it
  ## is Python's own lookup. (To Nim alone the value could be taken for
  ## either class, and the call is ambiguous.) Each such name is a proc of
  ## an unchecked value, in a module that every file imports.
  var classNames: HashSet[string]
  for m in mods:
    for (name, _) in m.classes: classNames.incl name
  var owners: Table[string, HashSet[string]]
  var iters: HashSet[string]   # (a name that is an iterator of a class)
  for m in mods:
    for n in m.tree:
      if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef} and
          n[paramsPos].kind == nkFormalParams and n[paramsPos].len > 1 and
          n[paramsPos][1].kind == nkIdentDefs and
          n[paramsPos][1][^2].kind == nkIdent and
          n[paramsPos][1][^2].ident.s in classNames and
          n[namePos].kind in {nkIdent, nkPostfix}:
        let name = declName(n[namePos])
        if name.len > 0 and name.allCharsInSet(IdentChars):
          owners.mgetOrPut(name, initHashSet[string]()).incl(
            n[paramsPos][1][^2].ident.s)
          if n.kind == nkIteratorDef: iters.incl name
  var names: seq[string]
  for name, classes in owners:
    if classes.len > 1: names.add name
  if names.len == 0: return
  names.sort()
  var text = preludeImport(root) & "\n"
  for name in names:
    # (not one that prelude.nim has of such a value already: `len`)
    text.add "when not compiles(" & written(name) & "(PyDyn())):\n" &
      "  proc " & written(name) & "*(self: PyDyn; args: " &
      "varargs[PyObject, toPy]): PyDyn {.used, discardable.} = discard\n"
    if name in iters and name notin ["items", "pairs"]:
      # (and so is a loop over it: Nim would take a class's iterator first.
      # prelude.nim has a loop over any value's `items` and `pairs` already.)
      text.add "iterator " & written(name) & "*(self: PyDyn; args: " &
        "varargs[PyObject, toPy]): PyDyn {.used.} = discard\n"
  createDir(root)
  writeFile(root / "nimext_shared.nim", text)
  for m in mods.mitems: m.shared = true

proc bytesLiteralEdits(m: var Module) =
  ## `b"..."` is Python's bytes literal, which Nim reads as a call of `b`:
  ## the checker names prelude.nim's proc that says so. (A proc named `b`
  ## there would be every module's `b`: what a template's `b` then means.)
  ## Not where the module has a routine `b` of its own.
  for n in m.tree:
    if n.kind in routineDefs and declName(n[namePos]) == "b": return
  var edits: seq[Edit]
  let lines = m.lines
  proc walk(n: PNode) =
    if n.kind == nkCallStrLit and n[0].kind == nkIdent and n[0].ident.s == "b":
      let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
      if l in 1 .. lines.len and lines[l - 1].continuesWith("b", c):
        edits.add (l, c, 1, "pyBytesLiteral")
    for i in 0 ..< n.safeLen: walk(n[i])
  walk(m.tree)
  m.edits.add edits

proc unpackEdits(m: var Module) =
  ## Python unpacks any object: `a, (b, c) = x`, `for a, (b, c) in xs`. Nim
  ## unpacks a tuple, so the checker has the object give one (see prelude.nim).
  ## (What a loop is over is known only to Nim: `pyEachOf` leaves what is not
  ## Python's as it is.)
  var edits: seq[Edit]
  let lines = m.lines
  var literals: HashSet[string]   # the names of `let T = Literal[...]`
  for section in m.tree:
    if section.kind in {nkLetSection, nkConstSection}:
      for def in section:
        if def.kind in {nkIdentDefs, nkConstDef} and
            def[^1].kind == nkBracketExpr and def[^1][0].kind == nkIdent and
            def[^1][0].ident.s == "Literal":
          for i in 0 ..< def.len - 2:
            var name = def[i]
            if name.kind == nkPostfix: name = name[1]
            if name.kind == nkIdent: literals.incl name.ident.s
  proc at(n: PNode; text: string) =
    var pos = (high(int), high(int))
    firstPos(n, pos)
    if pos[0] in 1 .. lines.len and pos[1] - 1 <= lines[pos[0] - 1].len:
      edits.add (pos[0], pos[1] - 1, 0, text)
  var inDef = false   # (in a `{.def.}` proc's body: Python's loops)
  proc walk(n: PNode)
  proc walkInner(n: PNode) =
    if n.kind == nkIteratorDef and n[paramsPos].kind == nkFormalParams:
      # A generator's bare `return` ends it.
      proc returns(b: PNode) =
        if b.kind in {nkProcDef, nkFuncDef, nkIteratorDef, nkLambda}: return
        if b.kind == nkReturnStmt and b[0].kind == nkEmpty and
            lineOf(b) in 1 .. lines.len and
            lines[lineOf(b) - 1].continuesWith("return", colOf(b) - 1):
          edits.add (lineOf(b), colOf(b) - 1, 6, "raise (ref StopIteration)()")
        for i in 0 ..< b.safeLen: returns(b[i])
      returns(n[bodyPos])
    if n.kind == nkForStmt and n.len >= 3:
      var nested = false
      for i in 0 ..< n.len - 2:
        if n[i].kind == nkVarTuple: nested = true
      # (`for k, v in d.items()`: Nim's `items` gives one)
      let source = n[^2]
      if n.len - 2 == 2 and source.kind == nkCall and source.len == 1 and
          source[0].kind == nkDotExpr and source[0][1].kind == nkIdent and
          source[0][1].ident.s == "items":
        nested = true
      # (`for x in items`, of a variable named `items`, which hides the
      # iterator Nim calls for it: prelude.nim's, by its module's name,
      # of an object; see `pyItemsOf`)
      if not nested and source.kind == nkIdent and
          source.ident.s in ["items", "pairs"] and
          lineOf(source) in 1 .. lines.len and
          lines[lineOf(source) - 1].continuesWith(source.ident.s, colOf(source) - 1):
        let it = (if n.len - 2 == 2: "pairs" else: "items")
        edits.add (lineOf(source), colOf(source) - 1, 0,
          (if it == "pairs": "pyPairsOf(" else: "pyItemsOf("))
        edits.add (lineOf(source), colOf(source) - 1 + source.ident.s.len, 0, ")")
      # (`for a in xs` and `for a, b in xs` are Nim's own, of any type; and
      # outside a `{.def.}` proc, `for a, b, c in xs` too)
      if nested or n.len - 2 >= 3 and inDef:
        let one = n.len - 2 == 1
        at(n[^2], "pyEachOf[" & (if one: "(" & shape(n, 1)[1 .. ^3] & ")"
                              else: shape(n, n.len - 2)) & "] ")
    elif n.kind in {nkLetSection, nkVarSection}:
      for def in n:
        # `let v: MemoryView[T] = obj` asks `obj` for its buffer: see
        # `pyView` in prelude.nim.
        if def.kind == nkIdentDefs and def[^1].kind != nkEmpty and
            def[^2].kind == nkBracketExpr and def[^2].len == 2 and
            def[^2][0].kind == nkIdent and
            def[^2][0].ident.s in ["MemoryView", "MemoryViewC"]:
          let (l, c) = (lineOf(def[^2][0]), colOf(def[^2][0]) - 1)
          let open = c + def[^2][0].ident.s.len
          if l in 1 .. lines.len and open < lines[l - 1].len and
              lines[l - 1][open] == '[':
            let stop = closing(lines, l, open)
            if stop[0] == l:
              at(def[^1], "pyView[" & lines[l - 1][open + 1 ..< stop[1]] &
                "] ")
        # `let s: PySetOf[T] = PySet()`: an empty one of what is declared
        # (a `PySet` is not a `PySetOf[T]`).
        if def.kind == nkIdentDefs and def[^2].kind == nkBracketExpr and
            def[^2][0].kind == nkIdent and def[^1].kind == nkCall and
            def[^1].len == 1 and def[^1][0].kind == nkIdent and
            (def[^2][0].ident.s, def[^1][0].ident.s) in
              [("PyListOf", "PyList"), ("PySetOf", "PySet"),
               ("PyDictOf", "PyDict")]:
          let (tl, tc) = (lineOf(def[^2][0]), colOf(def[^2][0]) - 1)
          let (vl, vc) = (lineOf(def[^1][0]), colOf(def[^1][0]) - 1)
          let made = def[^1][0].ident.s & "()"
          if tl in 1 .. lines.len and vl == tl and
              lines[vl - 1].continuesWith(made, vc):
            let stop = closing(lines, tl, tc + def[^2][0].ident.s.len)
            if stop[0] == tl and stop[1] < vc:
              edits.add (vl, vc, 0,
                "pyEmptyAs(" & lines[tl - 1][tc .. stop[1]] & ", ")
              edits.add (vl, vc + made.len, 0, ")")
        # `var s: PyStr = nil` is no str, and so a list, a dict, a tuple and a
        # number:
        # see `pyNilOf` in prelude.nim.
        if def.kind == nkIdentDefs and def[^1].kind == nkNilLit:
          # (where the type is not one to wrap, the error is put before the
          # `nil`)
          let ty = def[^2]
          let said =
            if ty.kind in {nkPar, nkTupleConstr} and ty.len > 1: "Tuple"
            elif ty.kind == nkIdent and ty.ident.s == "bytearray": "bytearray"
            elif ty.kind == nkIdent and ty.ident.s in literals: "LiteralName"
            elif ty.kind == nkBracketExpr and ty[0].kind == nkIdent and
                ty[0].ident.s == "Literal": "Literal"
            else: ""
          let (vl, vc) = (lineOf(def[^1]), colOf(def[^1]) - 1)
          if said.len > 0 and vl in 1 .. lines.len and
              lines[vl - 1].continuesWith("nil", vc):
            var value = "nil"
            if said == "Tuple":
              # (a tuple takes no `nil`: its default is read after the error)
              let (tl, tc) = (lineOf(ty), colOf(ty) - 1)
              let stop = closing(lines, tl, tc)
              value = if stop[0] == tl: "default(" &
                lines[tl - 1][tc .. stop[1]] & ")" else: ""
            if value.len > 0 and said == "bytearray" and vc > 0 and
                lines[vl - 1][vc - 1] == ' ':
              # (the error at the `nil`: the call starts there)
              edits.add (vl, vc - 1, 4, "(pyNilIs" & said & "(); " & value & ")")
            elif value.len > 0:
              edits.add (vl, vc, 3, "(pyNilIs" & said & "(); " & value & ")")
          var head = def[^2]
          if head.kind == nkBracketExpr and head.len > 1: head = head[0]
          if head.kind == nkIdent and head.ident.s in neverNil:
            let (l, c) = (lineOf(head), colOf(head) - 1)
            if l in 1 .. lines.len and
                lines[l - 1].continuesWith(head.ident.s, c):
              var stop = (l, c + head.ident.s.len - 1)
              if def[^2].kind == nkBracketExpr:
                stop = closing(lines, l, c + head.ident.s.len)
              if stop[0] == l:
                edits.add (l, c, 0, "pyNilOf(")
                edits.add (l, stop[1] + 1, 0, ")")
        if def.kind == nkVarTuple and def.len >= 3:
          # (the value; of an `if` or a `case`, each branch's, which a
          # command before the whole would not take)
          let text = "pyUnpack[" & shape(def, def.len - 2) & "] "
          proc unpacked(v: PNode) =
            case v.kind
            of nkEmpty, nkTupleConstr, nkPar: discard
            of nkIfExpr, nkIfStmt, nkWhenStmt, nkCaseStmt:
              for i in (if v.kind == nkCaseStmt: 1 else: 0) ..< v.len:
                if v[i].len > 0: unpacked(v[i][^1])
            of nkStmtList, nkStmtListExpr, nkBlockExpr, nkBlockStmt:
              if v.len > 0: unpacked(v[^1])
            else: at(v, text)
          unpacked(def[^1])
    for i in 0 ..< n.safeLen: walk(n[i])
  proc walk(n: PNode) =
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef}:
      let outer = inDef
      inDef = mentions(n[pragmasPos], ["def", "py"])
      walkInner(n)
      inDef = outer
    else: walkInner(n)
  walk(m.tree)
  m.edits.add edits

proc valueEdits(m: Module; classes, finals: HashSet[string]): seq[Edit] =
  ## Where `m` names one of `classes` as a value.
  var edits: seq[Edit]
  var caughtCount = 0
  var typeTests = 0   # inside a `when`'s condition: `T is cint` is Nim's
  proc textAt(n: PNode; text: string): bool =
    let (l, c) = (lineOf(n), colOf(n) - 1)
    l in 1 .. m.lines.len and c >= 0 and m.lines[l - 1].continuesWith(text, c)
  var inDef = false   # (in a `{.def.}` proc's body)
  proc comprehension(n: PNode): bool =
    n.len == 1 and n[0].kind == nkForStmt
  proc literal(n: PNode) =
    # `{a, b}` and the comprehensions are Python's: see `@~` in prelude.nim; and
    # `[a, b]` in a `{.def.}` proc (elsewhere, Nim's array).
    if n.kind == nkBracket and not inDef and not comprehension(n): return
    let (l, c) = (lineOf(n), colOf(n) - 1)
    if l notin 1 .. m.lines.len or c < 0 or c >= m.lines[l - 1].len or
        m.lines[l - 1][c] notin {'[', '{', '('}:
      return
    if c > 0 and m.lines[l - 1][c - 1] == '@': return   # `@[...]`: a seq
    if n.kind == nkCurly and n.len == 0: return   # `{}`: Nim's empty set
    if n.kind == nkBracket and m.lines[l - 1][0 ..< c].strip(leading = false).endsWith(" %"):
      # (`"$1 $2" % [a, b]`, where `std/strutils` is imported: Nim's array,
      # which its `%` takes; Python's `%` takes a tuple)
      for line in m.lines:
        let t = line.strip
        if (t.startsWith("import ") or t.startsWith("from ")) and
            t.contains("strutils"):
          return
    if n.kind == nkBracket and m.lines[l - 1][0 ..< c].endsWith("hash("):
      # (`hash([a, b])`, where `std/hashes` is imported: Nim's array, whose
      # items it hashes; Python hashes no list)
      for line in m.lines:
        let t = line.strip
        if (t.startsWith("import ") or t.startsWith("from ")) and
            t.contains("hashes"):
          return
    if n.kind == nkBracket and (m.lines[l - 1][0 ..< c].endsWith("toHashSet(") or
        m.lines[l - 1][0 ..< c].endsWith("toOrderedSet(")):
      # (`toHashSet([a, b])`, where `std/sets` is imported: Nim's array too)
      for line in m.lines:
        let t = line.strip
        if (t.startsWith("import ") or t.startsWith("from ")) and
            t.contains("sets"):
          return
    if n.kind == nkTableConstr and m.lines[l - 1][0 ..< c].endsWith("newStringTable("):
      # (`newStringTable({k: v})`, where `std/strtabs` is imported: Nim's
      # own pairs too)
      for line in m.lines:
        let t = line.strip
        if (t.startsWith("import ") or t.startsWith("from ")) and
            t.contains("strtabs"):
          return
    if n.kind == nkTableConstr:
      # (`{k: v}.toTable`, where `std/tables` is imported: Nim's own pairs,
      # of which it makes its table, no dict)
      var tables = false
      for line in m.lines:
        let t = line.strip
        if (t.startsWith("import ") or t.startsWith("from ")) and
            t.contains("tables") and not t.contains("strtabs"):
          tables = true
          break
      let stop = closing(m.lines, l, c)
      if tables and stop[0] > 0:
        let rest = m.lines[stop[0] - 1][stop[1] + 1 .. ^1]
        for name in [".toTable", ".toOrderedTable", ".newTable", ".newOrderedTable"]:
          if rest.startsWith(name) and
              (rest.len == name.len or rest[name.len] notin IdentChars):
            return
    let apart = c == 0 or m.lines[l - 1][c - 1] in {' ', '(', '[', '{', ','}
    edits.add (l, c, 0, (if apart: "@~" else: " @~"))
  proc emptyList(n: PNode; target: string): bool =
    # `x = []`, `let x: T = []`, `return []`: an empty list of whatever is
    # expected there (a `PyList` is not a `PyListOf[T]`).
    result = n.kind == nkBracket and n.len == 0 and textAt(n, "[]") and
      target.len > 0
    if result:
      edits.add (lineOf(n), colOf(n) - 1, 2, "pyEmpty(" & target & ")")
    elif n.kind == nkBracket and n.len > 0 and target.len > 0 and not inDef and
        not comprehension(n) and textAt(n, "["):
      # (`return [a, b]` outside a `{.def.}` proc: the list expected, where
      # one is, of items of its type or not: see `pyListAs` in prelude.nim)
      let (l, c) = (lineOf(n), colOf(n) - 1)
      let stop = closing(m.lines, l, c)
      if stop[0] > 0:
        edits.add (l, c, 0, "pyListAs(" & target & ", ")
        edits.add (stop[0], stop[1] + 1, 0, ")")
  # An `if` that is a proc's value (its last statement, with an `else`):
  # each branch's value is the result, and is read as one that `return`
  # gives is. (To Nim alone the branches must agree with each other: a
  # class and an unchecked Python value do not, nor `[]` and a typed list.)
  var tailValues: seq[PNode]
  proc tails(n: PNode) =
    if n.kind in {nkProcDef, nkFuncDef, nkMethodDef} and
        n[bodyPos].kind != nkEmpty:
      if n[paramsPos].kind == nkFormalParams and
          n[paramsPos][0].kind != nkEmpty and
          not mentions(n[paramsPos][0], ["auto", "void"]) and
          n[bodyPos].kind == nkStmtList and n[bodyPos].len > 0:
        var k = n[bodyPos].len - 1
        while k > 0 and n[bodyPos][k].kind == nkCommentStmt: dec k
        let last = n[bodyPos][k]
        var found: seq[PNode]
        proc setsResult(b: PNode): bool =
          # (a proc that sets `result` ends, as a rule, in statements: an
          # `if` of calls, which may give nothing)
          if b.kind in {nkProcDef, nkFuncDef, nkIteratorDef, nkLambda}: return
          if b.kind in {nkAsgn, nkFastAsgn} and b[0].kind == nkIdent and
              b[0].ident.s == "result":
            return true
          for c in b:
            if setsResult(c): return true
        var plain = last.kind in {nkIfStmt, nkIfExpr} and last.len > 1 and
          last[^1].kind in {nkElse, nkElseExpr} and not setsResult(n[bodyPos])
        proc gather(v: PNode) =
          # the value a branch ends with: its last statement's, which may
          # be an `if` of its own; one that ends in `return` or `raise` has
          # none
          var v = v
          while v.kind == nkStmtList and v.len > 0:
            var k = v.len - 1
            while k > 0 and v[k].kind == nkCommentStmt: dec k
            v = v[k]
          if v.kind in {nkIfStmt, nkIfExpr}:
            if v.len < 2 or v[^1].kind notin {nkElse, nkElseExpr}:
              plain = false
            else:
              for branch in v: gather(branch[^1])
          elif v.kind in {nkReturnStmt, nkRaiseStmt}: discard
          elif v.kind in {nkIdent, nkCall, nkDotExpr, nkBracketExpr,
              nkNilLit, nkObjConstr, nkBracket, nkPar, nkTupleConstr,
              nkCast, nkPrefix, nkAccQuoted, nkCharLit .. nkTripleStrLit}:
            found.add v
          else: plain = false
        if last.kind == nkBracket:
          # (`[a, b]`, the proc's value: the list it gives, where one is,
          # which the bracket's own walk makes; see `emptyList`)
          tailValues.add last
        if plain: gather(last)
        if plain:
          for v in found:
            var pos = (high(int), high(int))
            firstPos(v, pos)
            if pos[0] in 1 .. m.lines.len:
              edits.add (pos[0], pos[1] - 1, 0, "result = ")
              tailValues.add v
    else:
      for i in 0 ..< n.safeLen: tails(n[i])
  tails(m.tree)
  proc written(n: PNode; before: PNode): string =
    ## The text of `n`, which ends at the `=` before `before`, on its line.
    var pos = (high(int), high(int))
    firstPos(n, pos)
    let (l, c) = (lineOf(before), colOf(before) - 1)
    if pos[0] != l or l notin 1 .. m.lines.len or c > m.lines[l - 1].len:
      return ""
    let eq = m.lines[l - 1].rfind('=', 0, c - 1)
    if eq <= pos[1] - 1 or m.lines[l - 1][eq + 1 ..< c].strip.len > 0:
      return ""
    m.lines[l - 1][pos[1] - 1 ..< eq].strip
  proc walk(n: PNode; inType: bool) =
    if n.kind in {nkCall, nkCommand} and n.len >= 2 and not inType and
        n[0].kind == nkIdent and n[0].ident.s == "assert" and textAt(n[0], "assert"):
      # `assert c, msg`, which Python's `-O` turns off: see `pyAssert` in prelude.nim
      edits.add (lineOf(n[0]), colOf(n[0]) - 1, "assert".len, "pyAssert")
    case n.kind
    of nkPar, nkTupleConstr:
      if n.kind == nkPar and not inType and n.len == 1 and
          n[0].kind == nkForStmt:
        literal(n)
      var starred = false
      for item in n:
        if item.kind == nkPrefix and item[0].kind == nkIdent and
            item[0].ident.s == "*":
          starred = true
      if not inType and n.len > 1:
        # `(RuntimeError, RuntimeError("..."), nil)`: one of Python's
        # exception classes as a value, and one made of it. See
        # `pyExcClass` and `pyExcMade` in prelude.nim.
        for item in n:
          if item.kind == nkIdent and item.ident.s in knownExceptions and
              item.ident.s notin classes and textAt(item, item.ident.s):
            edits.add (lineOf(item), colOf(item) - 1, 0, "pyExcClass(")
            edits.add (lineOf(item), colOf(item) - 1 + item.ident.s.len, 0, ")")
          elif item.kind == nkCall and item[0].kind == nkIdent and
              item[0].ident.s in knownExceptions and
              item[0].ident.s notin classes and
              textAt(item[0], item[0].ident.s & "("):
            let (l, c) = (lineOf(item[0]), colOf(item[0]) - 1)
            edits.add (l, c, 0, "pyExcMade(")
            edits.add (l, c + item[0].ident.s.len, 1, ", ")
      if starred and not inType and textAt(n, "("):
        # `(a, *rest)`: see `pyStarred` in prelude.nim
        edits.add (lineOf(n), colOf(n) - 1, 0, "pyStarred")
      for item in n: walk(item, inType)
    of nkAsgn, nkReturnStmt:
      if n.kind == nkAsgn and n[0].kind in {nkPar, nkTupleConstr} and
          n[0].len > 1 and textAt(n[0], "("):
        # `(a, b) = value` declares the names that are new: see `pyAssignEach`
        # in prelude.nim.
        let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
        let stop = closing(m.lines, l, c)
        if stop[0] == l:
          var eq = stop[1] + 1
          while eq < m.lines[l - 1].len and m.lines[l - 1][eq] == ' ': inc eq
          if eq < m.lines[l - 1].len and m.lines[l - 1][eq] == '=' and
              (eq + 1 >= m.lines[l - 1].len or m.lines[l - 1][eq + 1] != '='):
            edits.add (l, c, 0, "pyAssignEach ")
            edits.add (l, eq, 1, ",")
      for i in 0 ..< n.len - 1: walk(n[i], inType)
      let target =
        if n.kind == nkReturnStmt: "typeof(result)"
        elif n[^1].kind == nkBracket and n[^1].len == 0 and
            written(n[0], n[^1]).len > 0:
          "typeof(" & written(n[0], n[^1]) & ")"
        else: ""
      if not emptyList(n[^1], target): walk(n[^1], inType)
    of nkBracket, nkCurly, nkTableConstr:
      if n in tailValues and emptyList(n, "typeof(result)"): return
      if not inType: literal(n)
      for c in n: walk(c, inType)
    of nkStmtListExpr:
      # (`(for x in xs: f(x))` is Nim's: a loop in parentheses, no
      # generator of Python's)
      if not inType and n.len == 1 and
          n[0].kind in {nkIfExpr, nkIfStmt} and n[0].len > 1 and
          textAt(n, "("):
        # `(if c: FLAG else: 0)`: C's enum or an integer, which are one to
        # C. See `pyIfInt` in prelude.nim.
        proc value(branch: PNode): PNode =
          result = branch[^1]
          while result.kind == nkStmtList and result.len == 1:
            result = result[0]
        var later = false
        for k in 1 ..< n[0].len:
          if value(n[0][k]).kind in {nkIntLit .. nkUInt64Lit}: later = true
        if later and value(n[0][0]).kind notin {nkIntLit .. nkUInt64Lit}:
          edits.add (lineOf(n), colOf(n) - 1, 0, "pyIfInt")
        elif n[0][^1].kind in {nkElse, nkElseExpr}:
          # (see `pyIfDyn` in prelude.nim)
          edits.add (lineOf(n), colOf(n) - 1, 0, "pyIfDyn")
      for c in n: walk(c, inType)
    of nkIdent:
      if inType and n.ident.s == "bytearray" and textAt(n, "bytearray"):
        edits.add (lineOf(n), colOf(n) - 1, 9, "Bytearray")
      elif n.ident.s == "cuchar" and textAt(n, "cuchar"):
        # C's `unsigned char` is a small integer (Nim's is a `char`)
        edits.add (lineOf(n), colOf(n) - 1, 6, "uint8")
      elif not inType and n.ident.s == "cpuEndian" and textAt(n, "cpuEndian"):
        # a `const`, which Nim folds to the translating host's byte order
        # as soon as it is read: see `pyCpuEndian` in prelude.nim
        edits.add (lineOf(n), colOf(n) - 1, 9, "pyCpuEndian()")
      elif not inType and n.ident.s in classes:
        let (l, c) = (lineOf(n), colOf(n) - 1)
        if l in 1 .. m.lines.len and
            m.lines[l - 1].continuesWith(n.ident.s, c):
          edits.add (l, c + n.ident.s.len, 0, classSuffix)
    of nkAccQuoted:
      # `` `_ Name` `` of a class, as a value
      let (l, c) = (lineOf(n), colOf(n) - 1)
      if not inType and declName(n) in classes and textAt(n, "`"):
        let close = m.lines[l - 1].find('`', c + 1)
        if close > 0: edits.add (l, close, 0, classSuffix)
    of nkTemplateDef, nkMacroDef, nkPragma, nkImportStmt,
        nkFromStmt, nkExportStmt, nkIncludeStmt, nkImportExceptStmt:
      discard
    of nkTypeSection:
      for def in n:
        if def.kind == nkTypeDef:
          for i in 1 ..< def.len: walk(def[i], true)
    of nkIdentDefs, nkConstDef:
      walk(n[^2], true)
      let target = if n[^2].kind != nkEmpty and n[^1].kind == nkBracket and
                    n[^1].len == 0: written(n[^2], n[^1])
               else: ""
      if n[^2].kind == nkBracketExpr and n[^2].len > 0 and n[^2][0].kind == nkIdent and
          n[^2][0].ident.s == "array" and n[^1].kind == nkBracket:
        # (`let a: array[2, T] = [x, y]`: Nim's array, as declared, in a
        # `{.def.}` proc too)
        for c in n[^1]: walk(c, false)
      elif not emptyList(n[^1], target): walk(n[^1], false)
    of nkVarTuple:
      walk(n[^1], false)
    of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef,
        nkLambda, nkDo:
      walk(n[genericParamsPos], true)
      let outer = inDef
      if n.kind notin {nkLambda, nkDo}:   # (a lambda's is its proc's)
        inDef = mentions(n[pragmasPos], ["def", "py"])
      let params = n[paramsPos]
      if params.kind == nkFormalParams:
        walk(params[0], true)
        for i in 1 ..< params.len: walk(params[i], false)
      walk(n[bodyPos], false)
      inDef = outer
    of nkLetSection, nkVarSection:
      # `let x = [a, b]`, of no type, outside a `{.def.}` proc: Nim's seq
      for d in n:
        if not inDef and d.kind == nkIdentDefs and d[^2].kind == nkEmpty and
            d[^1].kind == nkBracket and d[^1].len > 0 and not comprehension(d[^1]) and
            textAt(d[^1], "["):
          edits.add (lineOf(d[^1]), colOf(d[^1]) - 1, 0, "@")
        elif inDef and d.kind == nkIdentDefs and d[^2].kind == nkEmpty and
            d[^1].kind == nkTupleConstr and textAt(d[^1], "(") and
            not d[^1].anyIt(it.kind == nkPrefix and it[0].kind == nkIdent and
                            it[0].ident.s == "*"):
          # (`let t = (a, b)` in a `{.def.}` proc: Python's tuple)
          edits.add (lineOf(d[^1]), colOf(d[^1]) - 1, 0, "@~")
        walk(d, inType)
    of nkPragmaExpr:
      walk(n[0], inType)
    of nkPragmaBlock:
      walk(n[^1], false)
    of nkBracketExpr:
      # `seq[C]` and `PyListOf[C]` name the type; `C[key]` and `d[C]` the
      # class.
      let head = if n[0].kind == nkIdent: n[0].ident.s else: ""
      let ofTypes = head in typeTakers or (head.len > 0 and
        head[0] in {'A' .. 'Z'} and head notin classes)
      if head == "Literal" and textAt(n[0], "Literal["):
        # (see prelude.nim)
        let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
        let stop = closing(m.lines, l, c + 7)
        if stop[0] > 0:
          edits.add (l, c, 0, "typeof(")
          edits.add (stop[0], stop[1] + 1, 0, ")")
      if head == "OrNone" and n.len == 2 and textAt(n[0], "OrNone[") and
          n[1].kind == nkIdent and n[1].ident.s == "PyObject" and
          closing(m.lines, lineOf(n[0]), colOf(n[0]) - 1 + 6)[0] > 0:
        # any object may be none already: see `pyOrNoneObject` in prelude.nim
        let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
        let stop = closing(m.lines, l, c + 6)
        edits.add (l, c, 7, "pyOrNoneObject(")
        edits.add (stop[0], stop[1], 1, ")")
      elif head == "OrNone" and n.len == 2 and textAt(n[0], "OrNone["):
        # `OrNone[T]` is `T`, which may be `nil`: written so, a subclass's
        # goes where its base's is expected. (To Nim, `G[Sub]` is no `G[Base]`.)
        let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
        let stop = closing(m.lines, l, c + 6)
        if stop[0] > 0:
          edits.add (l, c, 7, "(")
          edits.add (stop[0], stop[1], 1, ")")
      if head == "PyUnion" and textAt(n[0], head):
        # (a generic type has a fixed number of parameters)
        edits.add (lineOf(n[0]), colOf(n[0]) - 1 + head.len, 0, $(n.len - 1))
      for i in 0 ..< n.len: walk(n[i], inType or (ofTypes and i > 0))
    of nkInfix:
      let op = if n[0].kind == nkIdent: n[0].ident.s else: ""
      if op == "of" and not inType:
        # `x of C` is `isinstance(x, C)`, of any `x`: `x =?= C` (see
        # `pyIsInstance` in prelude.nim).
        let (l, c) = (lineOf(n[0]), colOf(n[0]) - 1)
        if l in 1 .. m.lines.len and m.lines[l - 1].continuesWith("of ", c):
          edits.add (l, c, 2, "=?=")
      elif op in ["==", "!="] and n.len == 3 and textAt(n[0], op) and
          (n[1].kind == nkNilLit or n[2].kind == nkNilLit):
        # `x == None` of any `x`: a `str` too
        edits.add (lineOf(n[0]), colOf(n[0]) - 1, 2,
          (if op == "==": "=@=" else: "!@="))
      elif op in ["is", "isnot"] and not inType and typeTests == 0 and
          textAt(n[0], op) and (let after = colOf(n[0]) - 1 + op.len;
            after >= m.lines[lineOf(n[0]) - 1].len or
            m.lines[lineOf(n[0]) - 1][after] notin IdentChars):
        # Python's identity, of any two values
        edits.add (lineOf(n[0]), colOf(n[0]) - 1, op.len,
          (if op == "is": "=@=" else: "!@="))
      elif op in ["in", "notin"] and not inType and n.len == 3 and
          n[2].kind == nkCurly and n[2].len > 0 and textAt(n[0], op) and
          textAt(n[2], "{") and n[2].allIt(it.kind in {nkIntLit .. nkInt64Lit} or
            it.kind == nkPrefix and it[0].kind == nkIdent and it[0].ident.s == "-" and
            it[1].kind in {nkIntLit .. nkInt64Lit}):
        # `x in {1, 2}` of int literals: Nim's set of a number, Python's of
        # an object, whose ints are any (see `pyInInts` in prelude.nim)
        var pos = (high(int), high(int))
        firstPos(n[1], pos)
        let (l, c) = (lineOf(n[2]), colOf(n[2]) - 1)
        let stop = closing(m.lines, l, c)
        if pos[0] == l and lineOf(n[0]) == l and stop[0] == l:
          edits.add (l, pos[1] - 1, 0,
            (if op == "in": "pyInInts(" else: "pyNotInInts("))
          edits.add (l, colOf(n[0]) - 1, op.len, ",")
          edits.add (l, stop[1] + 1, 0, ")")
          walk(n[1], inType)
          return
      elif op == "and" and not inType and n.len == 3:
        # `x of C and x.field`: on the right, `x` is a `C` (as the
        # translator reads it), where that side is on one line
        var tests: seq[PNode]
        proc conjuncts(c: PNode) =
          if c.kind == nkPar and c.len == 1: conjuncts(c[0])
          elif c.kind == nkInfix and c[0].kind == nkIdent and
              c[0].ident.s == "and":
            conjuncts(c[1])
            conjuncts(c[2])
          else: tests.add c
        conjuncts(n[1])
        var pos = (high(int), high(int))
        firstPos(n[2], pos)
        for test in tests:
          if test.kind != nkInfix or test.len != 3 or test[0].kind != nkIdent or
              test[0].ident.s != "of" or test[1].kind != nkIdent or
              test[2].kind != nkIdent or test[1].ident.s == "result" or
              test[2].ident.s[0] notin {'A' .. 'Z'} or
              pos[0] notin 1 .. m.lines.len:
            continue
          # (where the right side ends: what binds less than `and` does,
          # or a bracket it is inside of)
          let line = m.lines[pos[0] - 1]
          var stop = pos[1] - 1
          var depth = 0
          var quote = '\0'
          while stop < line.len:
            let ch = line[stop]
            if quote != '\0':
              if ch == '\\': inc stop
              elif ch == quote: quote = '\0'
            elif ch in {'"', '\''}: quote = ch
            elif ch in {'(', '[', '{'}: inc depth
            elif ch in {')', ']', '}'}:
              if depth == 0: break
              dec depth
            elif depth == 0 and (ch in {',', ':', '#', ';'} or
                (line.continuesWith(" and ", stop) or
                 line.continuesWith(" or ", stop))):
              break
            inc stop
          while stop > pos[1] - 1 and line[stop - 1] == ' ': dec stop
          if quote != '\0' or depth != 0 or stop <= pos[1] - 1: continue
          edits.add (pos[0], pos[1] - 1, 0, "pyNarrowIn(" & test[1].ident.s &
            ", " & m.renamed.getOrDefault(test[2].ident.s, test[2].ident.s) &
            ", ")
          edits.add (pos[0], stop, 0, ")")
          break
      if n.len == 3:
        walk(n[1], inType)
        walk(n[2], inType or op in ["of", "as"])
    of nkExceptBranch:
      proc caught(e: PNode) =
        # A class that is no exception type of Nim's (one that the module
        # makes or imports from Python) is caught as any exception: see
        # `pyCaught` in prelude.nim, which still reads the name.
        var pos = (high(int), high(int))
        firstPos(e, pos)
        if pos[0] notin 1 .. m.lines.len: return
        let start = pos[1] - 1
        if e.kind in {nkPar, nkTupleConstr} and
            start < m.lines[pos[0] - 1].len and m.lines[pos[0] - 1][start] == '(':
          # `except (A, B)`
          inc caughtCount
          edits.add (pos[0], start, 1, "pyCaught(" & $caughtCount & ", ")
        elif e.kind == nkIdent and e.ident.s notin knownExceptions and
            textAt(e, e.ident.s):
          inc caughtCount
          edits.add (pos[0], start, 0, "pyCaught(" & $caughtCount & ", ")
          edits.add (pos[0], start + e.ident.s.len, 0, ")")
        elif e.kind == nkDotExpr and e[1].kind == nkIdent:
          let last = colOf(e[1]) - 1 + e[1].ident.s.len
          if pos[0] == lineOf(e[1]) and last > start:
            inc caughtCount
            edits.add (pos[0], start, 0, "pyCaught(" & $caughtCount & ", ")
            edits.add (pos[0], last, 0, ")")
        else: walk(e, true)
      let before = caughtCount
      for i in 0 ..< n.len - 1:
        if n[i].kind == nkInfix and n[i].len == 3: caught(n[i][1])
        else: caught(n[i])
      if caughtCount > before:
        # (and the classes, at the start of its body, where a back end
        # reads them: see `pyCatching` in prelude.nim)
        var at = (high(int), high(int))
        firstPos(n[^1], at)
        if at[0] in 1 .. m.lines.len:
          for k in before + 1 .. caughtCount:
            edits.add (at[0], at[1] - 1, 0, "pyCatching(" & $k & "); ")
      walk(n[^1], false)
    of nkDotExpr:
      if n.len == 2 and n[1].kind == nkAccQuoted and declName(n[1]) == "=name" and
          textAt(n[1], "`=name`"):
        # `` x.`=name` ``: `x.__name__` (see `pyDunderName` in prelude.nim)
        edits.add (lineOf(n[1]), colOf(n[1]) - 1, 7, "pyDunderName")
      walk(n[0], inType)
    of nkExprEqExpr, nkExprColonExpr:
      walk(n[^1], inType)
    of nkObjConstr, nkCast:
      if n.kind == nkCast and textAt(n, "cast[") and
          ((n[0].kind == nkIdent and n[0].ident.s in classes) or
           n[0].kind == nkAccQuoted):
        # `cast[C](x)` of a class: any object is taken for one. (Nim's own
        # cast wants a value of the same size.) See `pyCast` in prelude.nim.
        edits.add (lineOf(n), colOf(n) - 1, 4, "pyCast")
      walk(n[0], true)
      for i in 1 ..< n.len: walk(n[i], false)
    of nkCall, nkCommand:
      let head = if n[0].kind == nkIdent: nimIdentNormalize(n[0].ident.s)
                 else: ""
      case head
      of "isinstance", "issubclass":
        # (their classes are not read: see prelude.nim)
        if n.len > 1: walk(n[1], false)
      of "newException", "sizeof", "default", "typeof":
        if head == "sizeof" and textAt(n[0], "sizeof("):
          # C's `sizeof` is a `size_t` (see `pySizeof` in prelude.nim).
          edits.add (lineOf(n[0]), colOf(n[0]) - 1, 6, "pySizeof")
        if n.len > 1: walk(n[1], true)
        for i in 2 ..< n.len: walk(n[i], false)
      else:
        if n[0].kind == nkBracketExpr and not (n[0][0].kind == nkIdent and
            n[0][0].ident.s in classes):
          # `newSeq[C]()`, `f[C](x)`
          walk(n[0][0], inType)
          for i in 1 ..< n[0].len: walk(n[0][i], true)
        else:
          var spread = false
          for i in 1 ..< n.len:
            if n[i].kind == nkPrefix and n[i][0].kind == nkIdent and
                n[i][0].ident.s in ["*", "**"]:
              spread = true
          let last = if n[0].kind == nkDotExpr: n[0][1] else: n[0]
          if last.kind == nkIdent and last.ident.s in m.structs and
              last.ident.s notin classes and n.len > 1:
            # `T(a = 1, b = 2)` of a C struct: Nim's `T(a: 1, b: 2)`
            var named: seq[Edit]
            for i in 1 ..< n.len:
              if n[i].kind != nkExprEqExpr or n[i][0].kind != nkIdent:
                named.setLen 0
                break
              let (l, c) = (lineOf(n[i][0]), colOf(n[i][0]) - 1)
              if l notin 1 .. m.lines.len: (named.setLen 0; break)
              var eq = c + n[i][0].ident.s.len
              while eq < m.lines[l - 1].len and m.lines[l - 1][eq] == ' ':
                inc eq
              if eq >= m.lines[l - 1].len or m.lines[l - 1][eq] != '=':
                named.setLen 0
                break
              named.add (l, eq, 1, ":")
            if named.len == n.len - 1: edits.add named
          if spread and n.kind == nkCall and last.kind == nkIdent and
              textAt(last, last.ident.s & "("):
            # `f(a, *args, **kwargs)`: what the call takes is known when it
            # runs (see `pySpread` in prelude.nim).
            var pos = (high(int), high(int))
            firstPos(n[0], pos)
            if pos[0] in 1 .. m.lines.len:
              # `pySpread(f, a, *args, **kwargs)`
              edits.add (pos[0], pos[1] - 1, 0, "pySpread(")
              edits.add (lineOf(last), colOf(last) - 1 + last.ident.s.len, 1,
                ", ")
          elif spread and n.kind == nkCall and last.kind == nkAccQuoted and
              lineOf(last) in 1 .. m.lines.len and
              textAt(last, "`"):
            # (a name in backquotes: `` self.`_ make`(a, **kwargs) ``)
            var pos = (high(int), high(int))
            firstPos(n[0], pos)
            let line = m.lines[lineOf(last) - 1]
            var stop = colOf(last)
            while stop < line.len and line[stop] != '`': inc stop
            if pos[0] in 1 .. m.lines.len and stop + 1 < line.len and
                line[stop + 1] == '(':
              edits.add (pos[0], pos[1] - 1, 0, "pySpread(")
              edits.add (lineOf(last), stop + 1, 1, ", ")
          walk(n[0], inType)
        for i in 1 ..< n.len: walk(n[i], inType)
    of nkIfStmt:
      # `if isinstance(x, C):` and `if x of C:`: in the branch, `x` is a
      # `C` (see `pyNarrowed` in prelude.nim).
      for at, branch in n.sons:
        if branch.kind in {nkElifBranch, nkElifExpr}:
          var test = branch[0]
          while test.kind == nkPar and test.len == 1: test = test[0]
          var x, cls: PNode
          if test.kind in {nkCall, nkCommand} and test.len == 3 and
              test[0].kind == nkIdent and test[0].ident.s == "isinstance":
            (x, cls) = (test[1], test[2])
          elif test.kind == nkInfix and test.len == 3 and
              test[0].kind == nkIdent and test[0].ident.s == "of":
            (x, cls) = (test[1], test[2])
          elif test.kind == nkInfix and test.len == 3 and
              test[0].kind == nkIdent and test[0].ident.s == "is" and
              test[1].kind in {nkCall, nkCommand} and test[1].len == 2 and
              test[2].kind == nkIdent and test[2].ident.s in finals:
            # `type(x) is C`, of a class that has no subclass: `x` is a `C`
            var callee = test[1][0]
            if callee.kind == nkDotExpr and callee[0].kind == nkIdent and
                callee[0].ident.s == "builtins":
              callee = callee[1]
            if callee.kind == nkAccQuoted and callee.len == 1:
              callee = callee[0]
            if callee.kind == nkIdent and callee.ident.s == "type":
              (x, cls) = (test[1][1], test[2])
          var pos = (high(int), high(int))
          let body = branch[^1]
          var first = body
          while first.kind == nkStmtList and first.len > 0:
            var k = 0
            while k < first.len - 1 and first[k].kind == nkCommentStmt: inc k
            first = first[k]
          firstPos(first, pos)
          proc assigns(b: PNode; name: string): bool =
            if b.kind in {nkAsgn, nkFastAsgn, nkIdentDefs, nkVarTuple} and
                b.len > 0:
              # (`x = v`, `(x, y) = v`, `let (x, y) = v`)
              let targets = if b.kind == nkAsgn and b[0].kind in
                  {nkPar, nkTupleConstr}: b[0].sons
                elif b.kind in {nkVarTuple, nkIdentDefs}: b.sons[0 ..< ^2]
                else: @[b[0]]
              for t in targets:
                if t.kind == nkIdent and t.ident.s == name: return true
            if b.kind == nkInfix and b.len == 3 and b[0].kind == nkIdent and
                b[0].ident.s.endsWith("=") and
                b[0].ident.s notin ["==", "<=", ">=", "!="] and
                b[1].kind == nkIdent and b[1].ident.s == name:
              return true   # (`x += 1`)
            if b.kind in {nkHiddenAddr, nkAddr, nkCommand, nkCall}:
              for c in b:
                if c.kind == nkAddr: return true
            for c in b:
              if assigns(c, name): return true
          const values = {nkIdent, nkCall, nkDotExpr, nkBracketExpr, nkCast,
            nkPrefix, nkPar, nkObjConstr, nkCharLit .. nkTripleStrLit}
          if branch.kind == nkElifBranch and x != nil and x.kind == nkIdent and
              cls.kind == nkIdent and x.ident.s != "result" and
              cls.ident.s[0] in {'A' .. 'Z'} and pos[0] == lineOf(branch[0]) and
              first.kind in values and pos[0] in 1 .. m.lines.len and
              (at + 1 >= n.len or lineOf(n[at + 1]) > pos[0]) and
              '#' notin m.lines[pos[0] - 1] and
              pos[1] - 1 < m.lines[pos[0] - 1].len:
            # `elif x of C: x`, with the next branch on a line of its own
            edits.add (pos[0], pos[1] - 1, 0, "pyNarrowIn(" & x.ident.s &
              ", " & m.renamed.getOrDefault(cls.ident.s, cls.ident.s) & ", ")
            edits.add (pos[0], m.lines[pos[0] - 1].strip(leading = false).len,
              0, ")")
          elif branch.kind == nkElifExpr:
            # `(if x of C: x.field else: other)`: the branch's value is read
            # with `x` as a `C`.
            if x != nil and x.kind == nkIdent and cls.kind == nkIdent and
                x.ident.s != "result" and cls.ident.s[0] in {'A' .. 'Z'} and
                at + 1 < n.len and lineOf(n[at + 1]) == pos[0] and
                pos[0] in 1 .. m.lines.len and colOf(n[at + 1]) > pos[1] and
                m.lines[pos[0] - 1].continuesWith("el", colOf(n[at + 1]) - 1):
              edits.add (pos[0], pos[1] - 1, 0, "pyNarrowIn(" & x.ident.s &
                ", " & m.renamed.getOrDefault(cls.ident.s, cls.ident.s) & ", ")
              var stop = colOf(n[at + 1]) - 1
              while stop > pos[1] and m.lines[pos[0] - 1][stop - 1] == ' ':
                dec stop
              edits.add (pos[0], stop, 0, ")")
          elif x != nil and x.kind == nkIdent and cls.kind == nkIdent and
              x.ident.s != "result" and
              cls.ident.s[0] in {'A' .. 'Z'} and
              pos[0] in lineOf(branch[0]) + 1 .. m.lines.len and
              m.lines[pos[0] - 1][0 ..< min(pos[1] - 1,
                m.lines[pos[0] - 1].len)].strip.len == 0 and
              not assigns(body, x.ident.s):
            edits.add (pos[0], pos[1] - 1, 0, "var " & x.ident.s &
              " {.used.} = pyNarrowed(" & x.ident.s & ", " &
              m.renamed.getOrDefault(cls.ident.s, cls.ident.s) & "); ")
        for c in branch: walk(c, inType)
    of nkWhenStmt:
      for branch in n:
        if branch.kind == nkElifBranch:
          inc typeTests
          walk(branch[0], inType)
          dec typeTests
        walk(branch[^1], inType)
    of nkPtrTy:
      if textAt(n, "ptr Const[void]"):
        edits.add (lineOf(n), colOf(n) - 1, 15, "ConstPointer")
      else:
        for c in n: walk(c, true)
    of nkRefTy, nkVarTy, nkTupleTy, nkTupleClassTy, nkObjectTy,
        nkProcTy, nkEnumTy, nkDistinctTy, nkOfInherit, nkGenericParams,
        nkTypeClassTy, nkStaticTy, nkIteratorTy:
      for c in n: walk(c, true)
    of nkForStmt:
      walk(n[^2], false)
      walk(n[^1], false)
    else:
      for i in 0 ..< n.safeLen: walk(n[i], inType)
  walk(m.tree, false)
  edits

proc apply(lines: var seq[string]; edits: seq[Edit]) =
  ## (from the last to the first: an insertion moves what follows it)
  var sorted = edits
  # At one place, what is applied first ends up last: what closes or marks a
  # name (`)`, `*`), then `PyClass`, then what renames the name.
  proc rank(e: Edit): int =
    if e.cut > 0 and e.text == "pyCast": 0   # (it replaces: before any other)
    elif e.text.len > 0 and e.text[0] in {')', '*', ','}: 0
    elif e.text == classSuffix or e.text == "pyDotOf(": 1
    elif e.text.endsWith("; "): 4   # (a statement before the line's own)
    elif e.text == "result = ": 3   # (before what wraps the value)
    elif e.text.startsWith("pyUnpack[") or e.text.startsWith("pyEachOf["):
      3   # (it takes the whole value: `@~{...}`)
    else: 2
  sorted.sort(proc (a, b: Edit): int =
    result = cmp((b.line, b.col), (a.line, a.col))
    if result == 0: result = cmp(rank(a), rank(b)))
  for (l, c, cut, text) in sorted:
    if c > lines[l - 1].len: continue
    lines[l - 1] = lines[l - 1][0 ..< c] & text &
      lines[l - 1][min(c + cut, lines[l - 1].len) .. ^1]

proc classesAsValues(mods: var seq[Module]; imports: Imports; root: string) =
  ## Rewrites each module for the classes it uses as values: its own, those
  ## it imports from the others (with their `CPyClass`), and Python's.
  var byFile: Table[string, int]
  for i, m in mods: byFile[m.file] = i
  for i in 0 ..< mods.len:
    # (a module that imports from itself has the names already)
    for (line, target) in imports.getOrDefault(mods[i].file):
      if target == mods[i].file: mods[i].drop.incl line
  # The modules of an import cycle are read as one module, where a name
  # that two of them keep to themselves would be declared twice: each gets
  # its own.
  for cycle in cycles(mods.mapIt(it.file), imports):
    if cycle.len < 2: continue
    var declaredBy: Table[string, seq[int]]
    # (A module of Python's and a proc of one of them may share a name,
    # `import py/time` and a `time` property: the module gets its own.)
    var routines: HashSet[string]
    var pyModules: Table[string, seq[int]]
    for file in cycle:
      let i = byFile[file]
      let lines = mods[i].lines
      for n in mods[i].tree:
        if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef,
                      nkTemplateDef, nkMacroDef, nkConverterDef}:
          routines.incl declName(n[namePos])
        elif n.kind == nkLetSection:
          for def in n:
            let l = lineOf(def)
            if def.kind == nkIdentDefs and l in 1 .. lines.len and
                "= pyImport(" in lines[l - 1] and
                i notin pyModules.getOrDefault(declName(def[0])):
              pyModules.mgetOrPut(declName(def[0]), @[]).add i
    for file in cycle: mods[byFile[file]].cycleRoutines = routines
    var cycleClasses: HashSet[string]
    for file in cycle:
      for (name, _) in mods[byFile[file]].classes: cycleClasses.incl name
    for file in cycle: mods[byFile[file]].cycleClasses = cycleClasses
    for name, owners in pyModules:
      if name notin routines: continue
      for i in owners:
        mods[i].renamed[name] = name & "PyModule"
        mods[i].edits.add renameEdits(mods[i].tree, mods[i].lines, name,
          "PyModule")
    for file in cycle:
      let i = byFile[file]
      let lines = mods[i].lines
      proc declare(n: PNode) =
        if n.kind == nkPostfix: return   # exported: the modules share it
        let l = lineOf(n)
        if l in 1 .. lines.len and
            ("PyClass = PyClassOf[" in lines[l - 1] or
             "= pyImport(" in lines[l - 1]):
          return   # what is imported from Python: one name for them all
        let name = declName(n)
        if name.len > 0 and i notin declaredBy.getOrDefault(name):
          declaredBy.mgetOrPut(name, @[]).add i
      for n in mods[i].tree:
        case n.kind
        of nkTypeSection:
          for def in n:
            if def.kind == nkTypeDef:
              declare(if def[0].kind == nkPragmaExpr: def[0][0] else: def[0])
        of nkLetSection, nkVarSection, nkConstSection:
          for def in n:
            if def.kind in {nkIdentDefs, nkConstDef}:
              for k in 0 ..< def.len - 2:
                declare(if def[k].kind == nkPragmaExpr: def[k][0] else: def[k])
        of nkProcDef, nkFuncDef:
          # (a proc of the module's own, of no class of the cycle: not a
          # method, a special method nor one that Python sees, whose name
          # is its class's)
          let params = n[paramsPos]
          var ofClass = false
          if params.kind == nkFormalParams and params.len > 1 and
              params[1].kind == nkIdentDefs:
            var t = params[1][^2]
            if t.kind == nkVarTy and t.len > 0: t = t[0]
            # (`_: typedesc[C]`, `_: type C`: a static method of `C`)
            if t.kind == nkBracketExpr and t.len == 2 and t[0].kind == nkIdent and
                t[0].ident.s in ["typedesc", "type"]:
              t = t[1]
            elif t.kind in {nkCommand, nkTypeOfExpr} and t.len > 0 and t[^1].kind == nkIdent:
              t = t[^1]
            ofClass = declName(t) in cycleClasses
          # (and one that Python sees as the module's, `=getattr` too: nimext
          # gives it the source's name back; see `sourceName`)
          if n[namePos].kind in {nkIdent, nkPostfix, nkAccQuoted} and not ofClass:
            declare(n[namePos])
        else: discard
    for name, owners in declaredBy:
      if owners.len < 2: continue
      for i in owners:
        let suffix = "In" & $i
        mods[i].renamed[name] = name & suffix
        mods[i].edits.add renameEdits(mods[i].tree, mods[i].lines, name,
          suffix)
  var allEdits: seq[seq[Edit]]
  var finals: HashSet[string]
  for m in mods: finals.incl m.finals
  var methods = newSeq[HashSet[string]](mods.len)
  var everyClass = toHashSet(builtinClasses)
  for m in mods:
    for (name, _) in m.classes: everyClass.incl name
  var methodsOf: Table[string, HashSet[string]]
  let mirror = mods   # (what the procs below read)
  # What each module imports by name (`from m import C`, `C as D`), and the
  # lines of its `import m`.
  var named = newSeq[Table[string, string]](mods.len)
  var plain = newSeq[seq[int]](mods.len)
  for i in 0 ..< mods.len:
    for n in mods[i].tree:
      if n.kind == nkImportStmt: plain[i].add lineOf(n)
      if n.kind != nkFromStmt: continue
      for (at, target) in imports.getOrDefault(mods[i].file):
        if at != lineOf(n) or target notin byFile: continue
        for k in 1 ..< n.len:
          var given, local = n[k]
          if n[k].kind == nkInfix and n[k].len == 3:
            given = n[k][1]
            local = n[k][2]
          if given.kind == nkIdent and local.kind == nkIdent and
              given.ident.s in mods[byFile[target]].members:
            named[i][local.ident.s] = $byFile[target] & ":" & given.ident.s
  proc classKey(i: int; name: string): string =
    ## The class that module `i` means by `name`: its own, one of a module
    ## it imports, or the only one of that name. (Two modules may each have
    ## a class of one name.)
    var owner = -1
    if name in mirror[i].members: owner = i
    elif name in named[i]: return named[i][name]
    else:
      for line in plain[i]:
        for (at, target) in imports.getOrDefault(mirror[i].file):
          if owner < 0 and at == line and target in byFile and
              name in mirror[byFile[target]].members:
            owner = byFile[target]
      if owner < 0:
        for j in 0 ..< mirror.len:
          if name in mirror[j].members:
            if owner >= 0: return ""
            owner = j
    if owner >= 0: result = $owner & ":" & name
  var problems: Table[string, seq[(int, int, string)]]
  for m in mods:
    var classes = toHashSet(m.pyNames) + toHashSet(builtinClasses)
    # (`from py/pkg/member import make`, of a proc that a member of the
    # cycle declares: the proc itself is here, and is no class)
    for name in m.pyNames:
      if name in m.cycleRoutines: classes.excl name
    for (name, _) in m.classes: classes.incl name
    var edits = m.edits
    for n in m.tree:
      if n.kind notin {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef} or
          n[paramsPos].kind != nkFormalParams:
        continue
      let params = n[paramsPos]
      if params.len > 1 and params[1].kind == nkIdentDefs and
          n[bodyPos].kind != nkEmpty:
        # `cls: typedesc[C]`, of a class of the module's: a static or
        # class method, whose class is a value (`PyClassOf[C]`), which a
        # class method may be given a subclass for. So its body is
        # Nim's to check (a proc of a `typedesc` is a generic one), and
        # `C.f(x)` calls it.
        let ty = params[1][^2]
        # (or `[T: C](cls: typedesc[T])`, of a type parameter that is a
        # class: any subclass of `C`, as a value, `PyClassOf[T]` too)
        var ofClass = false
        if ty.kind == nkBracketExpr and ty.len == 2 and ty[1].kind == nkIdent and
            n[genericParamsPos].kind == nkGenericParams:
          for def in n[genericParamsPos]:
            if def.kind != nkIdentDefs or def[^2].kind != nkIdent: continue
            for k in 0 ..< def.len - 2:
              if def[k].kind == nkIdent and def[k].ident.s == ty[1].ident.s and
                  (def[^2].ident.s in classes or def[^2].ident.s in m.cycleClasses or
                   def[^2].ident.s == "PyObject"):
                ofClass = true
        if ty.kind == nkBracketExpr and ty.len == 2 and
            ty[0].kind == nkIdent and ty[0].ident.s == "typedesc" and
            ty[1].kind == nkIdent and (ofClass or m.classes.anyIt(it[0] == ty[1].ident.s)):
          let (l, c) = (lineOf(ty[0]), colOf(ty[0]) - 1)
          if l in 1 .. m.lines.len and m.lines[l - 1].continuesWith("typedesc[", c):
            edits.add (l, c, 8, "PyClassOf")
      if m.topLevelProcs and n[genericParamsPos].kind == nkEmpty and
          n[bodyPos].kind != nkEmpty and n[pragmasPos].kind == nkPragma and
          n[pragmasPos].anyIt((if it.kind in {nkExprColonExpr, nkCall} and it.len > 0:
            it[0] else: it).kind == nkIdent and
            (if it.kind in {nkExprColonExpr, nkCall} and it.len > 0: it[0]
             else: it).ident.s in ["def", "py", "cpdef"]):
        # (for a back end, `auto` in a `def` proc is any Python object, as
        # the translator has it: else the proc is generic, and Nim types
        # its body only as it is called)
        for d in params.sons[1 .. ^1]:
          if d.kind == nkIdentDefs and d[^2].kind == nkIdent and d[^2].ident.s == "auto":
            let (l, c) = (lineOf(d[^2]), colOf(d[^2]) - 1)
            if l in 1 .. m.lines.len and m.lines[l - 1].continuesWith("auto", c):
              edits.add (l, c, 4, "PyObject")
      block sole:
        # A body that is one expression, when Nim finds a mistake in it,
        # ends Nim's reading of the module ("illformed AST"): with a
        # statement before it, Nim reads on.
        var body = n[bodyPos]
        if body.kind == nkStmtList:
          if body.len != 1: break sole
          body = body[0]
        if body.kind notin {nkCall, nkCommand, nkDotExpr, nkPar,
            nkBracketExpr, nkCallStrLit, nkObjConstr, nkInfix, nkPrefix}:
          break sole
        var pos = (high(int), high(int))
        firstPos(body, pos)
        if pos[0] in 1 .. m.lines.len and pos[1] >= 1:
          edits.add (pos[0], pos[1] - 1, 0, soleMark)
      if n[bodyPos].kind == nkEmpty:
        # A C function's array parameter is a pointer to its first item
        # (`int f(const int v[4])`): any array or pointer of the item goes.
        for i in 1 ..< params.len:
          let p = params[i]
          if p.kind != nkIdentDefs: continue
          let ty = p[^2]
          if ty.kind == nkBracketExpr and ty.len == 3 and
              ty[0].kind == nkIdent and ty[0].ident.s == "array":
            var first, item = (high(int), high(int))
            firstPos(ty, first)
            firstPos(ty[2], item)
            if first[0] == item[0] and first[0] in 1 .. m.lines.len and
                m.lines[first[0] - 1].continuesWith("array[", first[1] - 1):
              let (el, ec) = closing(m.lines, first[0], first[1] - 1 + 5)
              if el == first[0] and ec > item[1] - 1:
                edits.add (first[0], first[1] - 1, item[1] - first[1],
                  "ptr (")
                edits.add (el, ec, 1, ")")
      for i in 1 ..< params.len:
        let p = params[i]
        # `x: auto = nil` is no parameter of Nim's (whose `auto` is the type
        # of the argument, and `nil` has none): see `pyAutoNil` in prelude.nim.
        if p.kind == nkIdentDefs and p[^1].kind == nkNilLit and
            p[^2].kind == nkIdent and p[^2].ident.s == "auto" and
            lineOf(p[^2]) in 1 .. m.lines.len and
            m.lines[lineOf(p[^2]) - 1].continuesWith("auto", colOf(p[^2]) - 1):
          edits.add (lineOf(p[^2]), colOf(p[^2]) - 1, 4, "pyAutoNil(auto)")
        # `**kwargs` may be none
        if p.kind == nkIdentDefs and p[^1].kind == nkEmpty and
            p[^2].kind == nkIdent and p[^2].ident.s == "PyKwargs":
          edits.add (lineOf(p[^2]), colOf(p[^2]) - 1 + 8, 0, " = nil")
        # the `/` and `*` of a signature take no argument
        if p.kind == nkIdentDefs and p[^1].kind == nkEmpty and
            p[^2].kind == nkIdent and p[^2].ident.s in ["PosOnly", "KwOnly"]:
          var here, next = (high(int), high(int))
          firstPos(p, here)
          if i + 1 < params.len: firstPos(params[i + 1], next)
          if p[^2].ident.s == "PosOnly" and next[0] == here[0] and
              next[1] > here[1]:
            # (left out, so that what follows it is where a call has it)
            edits.add (here[0], here[1] - 1, next[1] - here[1], "")
          else:
            edits.add (lineOf(p[^2]), colOf(p[^2]) - 1 + p[^2].ident.s.len,
              0, " = " & p[^2].ident.s & "()")
      # A class's methods are its attributes to Python: there for every
      # module that has an instance, exported or not.
      if params.len < 2 or params[1].kind != nkIdentDefs: continue
      var ty = params[1][^2]
      if ty.kind == nkDotExpr: ty = ty[1]
      if ty.kind != nkIdent or ty.ident.s notin everyClass: continue
      let name = n[0]
      let owner = classKey(byFile[m.file], ty.ident.s)
      if owner.len > 0:
        methodsOf.mgetOrPut(owner, initHashSet[string]()).incl declName(name)
      let (l, c) = (lineOf(name), colOf(name) - 1)
      if l notin 1 .. m.lines.len: continue
      if name.kind == nkIdent and m.lines[l - 1].continuesWith(name.ident.s, c):
        edits.add (l, c + name.ident.s.len, 0, "*")
        methods[byFile[m.file]].incl name.ident.s
      elif name.kind == nkAccQuoted and c < m.lines[l - 1].len and
          m.lines[l - 1][c] == '`':
        let close = m.lines[l - 1].find('`', c + 1)
        if close > 0:
          edits.add (l, close + 1, 0, "*")
          methods[byFile[m.file]].incl m.lines[l - 1][c .. close]
      elif name.kind == nkPostfix:
        methods[byFile[m.file]].incl renderTree(name[1])
    var targets: Table[int, int]   # an import statement's line -> its module
    for (line, target) in imports.getOrDefault(m.file):
      if target in byFile: targets[line] = byFile[target]
    for n in m.tree:
      if lineOf(n) notin targets: continue
      let theirs = mods[targets[lineOf(n)]].classes.mapIt(it[0])
      if n.kind == nkImportStmt:
        for name in theirs: classes.incl name
      elif n.kind == nkFromStmt:
        # `from m import C` takes `CPyClass` too
        for i in 1 ..< n.len:
          if n[i].kind == nkIdent and n[i].ident.s in theirs:
            classes.incl n[i].ident.s
            let (l, c) = (lineOf(n[i]), colOf(n[i]) - 1)
            if m.lines[l - 1].continuesWith(n[i].ident.s, c):
              edits.add (l, c + n[i].ident.s.len, 0,
                ", " & n[i].ident.s & classSuffix)
    # A class of another file of the cycle that this one does not import:
    # the files are read as one module, where Nim would know the name.
    block:
      var seen: HashSet[string]
      let theirs = m.cycleClasses
      let known = classes
      var found: seq[(int, int, string)]
      proc unimported(n: PNode) =
        if n.kind in {nkImportStmt, nkFromStmt, nkImportExceptStmt,
                      nkExportStmt}:
          return
        if n.kind == nkIdent and n.ident.s in theirs and
            n.ident.s notin known and n.ident.s[0] in {'A' .. 'Z'} and
            n.ident.s notin seen:
          seen.incl n.ident.s
          found.add (lineOf(n), colOf(n),
            "undeclared identifier: '" & n.ident.s &
            "' (a class of another file, which this one does not import)")
        for i in 0 ..< n.safeLen:
          # (not a field's name, nor a named argument's)
          if i == 1 and n.kind == nkDotExpr: continue
          if i == 0 and n.kind in {nkExprEqExpr, nkExprColonExpr}: continue
          unimported(n[i])
      unimported(m.tree)
      if found.len > 0: problems[m.file] = found
    allEdits.add edits & valueEdits(m, classes, finals)
  for file, found in problems: mods[byFile[file]].problems = found
  # What only a class's subclasses have is there for an instance that the
  # class is declared for: Python looks when it runs. (Not for a class
  # whose root is Python's: that is dynamic already.)
  var baseOf: Table[string, string]
  var membersOf = methodsOf
  var hiddenOf: Table[string, HashSet[string]]
  for i in 0 ..< mods.len:
    for cls, names in mods[i].members:
      membersOf.mgetOrPut($i & ":" & cls, initHashSet[string]()).incl names
    for cls, names in mods[i].hidden:
      hiddenOf[$i & ":" & cls] = names
    for cls, base in mods[i].bases:
      baseOf[$i & ":" & cls] =
        if base == "RootObj": base else: classKey(i, base)
  proc lineage(cls: string): seq[string] =
    ## `cls` and the classes it is of; empty when one of them is not a
    ## class of these modules.
    var at = cls
    while true:
      if at notin membersOf or at in result: return @[]
      result.add at
      if at notin baseOf or baseOf[at] == "RootObj": return
      at = baseOf[at]
  var addedTo: Table[string, HashSet[string]]
  for cls in membersOf.keys.toSeq:
    let line = lineage(cls)
    for k in 1 ..< line.len:
      var own: HashSet[string]
      for above in line[k .. ^1]: own.incl membersOf[above]
      # (not a C field, which Python cannot find on the object: Nim's
      # error, as of any field the class does not have)
      let hidden = hiddenOf.getOrDefault(cls) - methodsOf.getOrDefault(cls)
      for name in membersOf[cls]:
        if name notin own and name.len > 0 and name[0] != '=' and
            name notin hidden:
          addedTo.mgetOrPut(line[k], initHashSet[string]()).incl name
  for i in 0 ..< mods.len:
    for (cls, _) in mods[i].classes:
      let has = methodsOf.getOrDefault($i & ":" & cls)
      # (`iterator items` is `__iter__`, `[]` is `__getitem__`)
      if "[]" in has and "items" notin has: mods[i].iterated.incl cls
      if ("[]" in has or "items" in has) and "contains" notin has:
        mods[i].asked.incl cls
  for i in 0 ..< mods.len:
    for (cls, _) in mods[i].classes:
      let key = $i & ":" & cls
      if key in addedTo and lineage(key).len > 0:
        mods[i].added[cls] = addedTo[key].toSeq.sorted
  # A module that can have an instance of a class can call its methods: it
  # takes those of each module that its imports lead to.
  var reach = newSeq[HashSet[int]](mods.len)
  for i, m in mods:
    for (_, target) in imports.getOrDefault(m.file):
      if target in byFile and byFile[target] != i: reach[i].incl byFile[target]
  var grew = true
  while grew:
    grew = false
    for i in 0 ..< mods.len:
      let before = reach[i].len
      for j in reach[i].toSeq: reach[i].incl reach[j]
      reach[i].excl i
      if reach[i].len != before: grew = true
  # (All of the module but what is no method: that import stands, whatever
  # Nim got to declare of a module with an error.)
  var others = newSeq[HashSet[string]](mods.len)
  for i, m in mods:
    proc other(name: string) =
      if name.len > 0 and name notin methods[i] and
          "`" & name & "`" notin methods[i]:
        others[i].incl name
    for n in m.tree:
      case n.kind
      of nkTypeSection:
        for def in n:
          if def.kind == nkTypeDef:
            other declName(def[0])
            other declName(def[0]) & classSuffix
      of nkConstSection, nkLetSection, nkVarSection:
        for def in n:
          for k in 0 ..< def.safeLen - 2: other declName(def[k])
      of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkTemplateDef,
          nkMacroDef, nkConverterDef:
        other declName(n[0])
      of nkExportStmt:
        for name in n: other declName(name)
      else: discard
  for i in 0 ..< mods.len:
    var seen: HashSet[int]
    for j in reach[i].toSeq.sorted:
      # (not of one that leads back here: they are checked as one module)
      if i in reach[j] or j in seen: continue
      # (The modules of a cycle are one module: one import for them.)
      var names = others[j]
      var any = methods[j].len > 0
      for k in reach[j]:
        if j in reach[k]:
          seen.incl k
          names.incl others[k]
          if methods[k].len > 0: any = true
      if not any: continue
      mods[i].extra.add (mods[j].file, "import " &
        mirrored(root, mods[j].file).changeFileExt("").escape &
        (if names.len > 0: " except " &
          names.toSeq.sorted.mapIt(written(it)).join(", ") else: ""))
  for i in 0 ..< mods.len:
    apply(mods[i].lines, allEdits[i])
    # (Edits keep each line where it is. The forward declarations are of
    # the tree.)
    mods[i].tree = parseNim(mods[i].lines.join("\n"), mods[i].file).tree

const
  topLevelProc* = "nimextTop"
    ## the name of a proc that holds a top-level statement, and then the
    ## index of its file and its line (see `checkFiles`)
  topLevelDeclarations* = {nkEmpty, nkCommentStmt, nkPragma, nkTypeSection,
    nkConstSection, nkProcDef, nkFuncDef, nkTemplateDef, nkMacroDef,
    nkIteratorDef, nkConverterDef, nkMethodDef, nkImportStmt, nkFromStmt,
    nkImportExceptStmt, nkIncludeStmt, nkExportStmt, nkVarSection,
    nkLetSection, nkWhenStmt}
    ## (a `when` holds declarations, to the checker)

proc statementsOnly*(n: PNode): bool =
  ## Whether a top-level `when` holds statements and no declaration: it is
  ## then a statement itself (see `checkFiles`).
  if n.kind != nkWhenStmt: return false
  for b in n:
    let body = b[^1]
    for c in (if body.kind == nkStmtList: body.sons else: @[body]):
      if c.kind in topLevelDeclarations and c.kind notin {nkEmpty,
          nkCommentStmt}:
        return false
  true

proc containerTypes(mods: seq[Module]): HashSet[string] =
  ## Each `PyListOf[X]`, `PySetOf[X]` and `PyTupleOf[X]` the modules write,
  ## as `PyListOf[X]` (of `X`'s last name: `m.X` is `X`): the only ones a
  ## converter to one of a class may give a value of where it is wanted.
  for m in mods:
    for line in m.lines:
      for kind in ["PyListOf", "PySetOf", "PyTupleOf"]:
        var k = line.find(kind & "[")
        while k >= 0:
          let a = k + kind.len + 1
          let b = line.find(']', a)
          if b < 0: break
          var name = line[a ..< b].strip.strip(chars = {'`'})
          let dot = name.rfind('.')
          if dot >= 0: name = name[dot + 1 .. ^1].strip(chars = {'`'})
          result.incl kind & "[" & name & "]"
          k = line.find(kind & "[", b)

proc cycleImport(n: PNode; file, root: string; members: seq[string];
                 sites: seq[(int, string)]): tuple[text: string; changed: bool] =
  ## An import or include statement of `file`, a module of an import
  ## cycle, as the cycle's one file has it: that file is not in `file`'s
  ## folder, so a module of the project is named by the path of its copy,
  ## and another member, which is the file itself, is left out. `text` is
  ## "" where nothing is left; `changed` is false of a statement that
  ## names neither.
  let dir = file.parentDir
  var changed = false
  proc target(path: seq[string]; line: int): string =
    ## The project's file a path names, as the scan of `file` found it.
    if path.len == 0 or path[0] in ["std", "nimext", "py", "compiler"] or
        path == @["cython"]:
      return ""
    let beside = normalizedPath(dir / (path.join($DirSep) & ".nim"))
    for (_, t) in sites:
      if t == beside: return t
    # (else one of a search path)
    let tail = DirSep & path.filterIt(it notin [".", ".."]).join($DirSep) & ".nim"
    for (at, t) in sites:
      if at == line and t.endsWith(tail): return t
    for (_, t) in sites:
      if t.endsWith(tail): return t
  proc module(m: PNode; path: seq[string]; whole: string): string =
    ## The module `m` as the cycle's file names it, or "" of a member.
    let t = target(path, lineOf(m))
    if t.len == 0: return whole
    changed = true
    if t in members: return ""
    mirrored(root, t).changeFileExt("").escape
  proc item(it: PNode): seq[string] =
    let m = importUnaliased(it)
    if m.kind == nkInfix and importIdent(m[0]) == "/" and m[2].kind == nkBracket:
      # (`dir/[a, b]`: each of them)
      for sub in m[2]:
        let inner = importUnaliased(sub)
        var text = module(inner, importPath(m[1]) & importPath(inner),
          renderTree(m[1]) & "/" & renderTree(inner))
        if text.len == 0: continue
        if inner != sub: text.add " as " & renderTree(sub[2])
        result.add text
      return
    var text = module(m, importPath(m), renderTree(m))
    if text.len == 0: return
    if m != it: text.add " as " & renderTree(it[2])
    result.add text
  case n.kind
  of nkImportStmt:
    var parts: seq[string]
    for it in n: parts.add item(it)
    if parts.len > 0: result.text = "import " & parts.join(", ")
  of nkImportExceptStmt, nkFromStmt:
    let head = item(n[0])
    if head.len > 0:
      var names: seq[string]
      for i in 1 ..< n.len: names.add renderTree(n[i])
      result.text =
        if n.kind == nkFromStmt: "from " & head[0] & " import " & names.join(", ")
        else: "import " & head[0] & " except " & names.join(", ")
  of nkIncludeStmt:
    var parts: seq[string]
    for it in n:
      let path = importPath(it)
      let beside = if path.len == 0: ""
                   else: normalizedPath(dir / (path.join($DirSep) & ".nim"))
      if beside.len > 0 and fileExists(beside):
        changed = true
        parts.add mirrored(root, beside).changeFileExt("").escape
      else:
        parts.add renderTree(it)
    result.text = "include " & parts.join(", ")
  else: discard
  result.changed = changed

const routines = {nkProcDef, nkFuncDef, nkMethodDef}

proc signature(n: PNode): string =
  ## A proc's name and parameters, as written.
  declName(n[namePos]) & renderTree(n[paramsPos], {renderNoComments})

proc includedForwards(mods: var seq[Module]) =
  ## A module that declares a proc and then includes the file with its
  ## body, `proc f(x: T): R` before `include parts`: the file, which the
  ## checker lays out alone, gives that proc no declaration of its own.
  ## And a file that declares a proc of the module's, whose body comes
  ## after the `include`: the module's declaration of it, with the
  ## others, is the one.
  var changed = true
  while changed:   # (a file that an included file includes)
    changed = false
    for i in 0 ..< mods.len:
      var files: seq[string]
      for n in mods[i].tree:
        if n.kind == nkIncludeStmt:
          for it in n:
            let path = importPath(it)
            if path.len > 0:
              files.add normalizedPath(mods[i].file.parentDir /
                (path.join($DirSep) & ".nim"))
      if files.len == 0: continue
      var declared = mods[i].declaredBy
      var bodied = mods[i].bodiedBy
      for n in mods[i].tree:
        if n.kind in routines and n[bodyPos].kind == nkEmpty and
            not mentions(n[pragmasPos], ["importc", "importcpp", "importjs",
              "magic", "error", "borrow", "header", "dynlib"]):
          declared.incl signature(n)
        elif n.kind in routines and forwardDecl(n).len > 0:
          bodied.incl signature(n)
      for j in 0 ..< mods.len:
        if j == i or normalizedPath(mods[j].file) notin files: continue
        for d in declared:
          if d notin mods[j].declaredBy:
            mods[j].declaredBy.incl d
            changed = true
        for d in bodied:
          if d notin mods[j].bodiedBy:
            mods[j].bodiedBy.incl d
            changed = true

proc layOut(members: seq[Module]; imports: Imports;
            origins: var seq[Origin]; wanted: HashSet[string];
            root: string): string =
  ## The module the checker reads for `members`: one file, or the files of
  ## an import cycle. In this order: their imports, their types in one type
  ## section (so that they can name each other in any order), the values of
  ## their classes, a forward declaration of each proc (those of two
  ## members may call each other), then the rest of each. `origins` gets
  ## where each of its lines is from.
  var head, late, early, types, values, forward, iters, rest:
    seq[(string, Origin)]
  # A proc that the source declares before its body: Nim takes one
  # declaration, the one each proc is given here.
  var bodied: HashSet[string]
  var forwarded: Table[string, PNode]
  for m in members:
    for n in m.tree:
      if n.kind in routines and forwardDecl(n).len > 0: bodied.incl signature(n)
  for m in members:
    for n in m.tree:
      if n.kind in routines and n[bodyPos].kind == nkEmpty and
          signature(n) in bodied:
        forwarded[signature(n)] = n
  var taken: HashSet[string]   # the members' variables, types and imports
  for m in members:
    for n in m.tree:
      if n.kind in {nkTypeSection, nkLetSection, nkVarSection,
                    nkConstSection}:
        for def in n:
          for k in 0 ..< max(1, def.len - 2):
            if def.kind in {nkTypeDef, nkIdentDefs, nkConstDef, nkVarTuple}:
              let name = declName(def[k])
              if name.len > 0: taken.incl name
              if def.kind == nkTypeDef: break
      elif n.kind in {nkImportStmt, nkFromStmt}:
        proc names(x: PNode) =
          if x.kind == nkIdent: taken.incl x.ident.s
          for c in x: names(c)
        names(n)
  var extras: HashSet[string]
  var pyImports: HashSet[string]
  var declared: HashSet[string]   # the types and procs of the members
  let files = members.mapIt(it.file)
  for m in members:
    for n in m.tree:
      if "PyClass = PyClassOf[" in m.lines[lineOf(n) - 1]:
        continue   # (an import from Python, rewritten)
      if n.kind == nkTypeSection:
        for def in n:
          if def.kind == nkTypeDef: declared.incl declName(def[0])
      elif n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef}:
        declared.incl declName(n[0])
  var methods: seq[(int, (string, Origin))]   # (and how deep each class is)
  var iterChunks: seq[tuple[name: string; uses: HashSet[string];
                            lines: seq[(string, Origin)]]]
  proc depthOf(n: PNode): int =
    ## How many classes of the members' the class of the method `n` is of.
    let params = n[paramsPos]
    if params.kind != nkFormalParams or params.len < 2 or
        params[1].kind != nkIdentDefs:
      return 0
    var t = params[1][^2]
    if t.kind == nkVarTy and t.len > 0: t = t[0]
    var name = declName(t)
    while result < 64:
      var up = ""
      for m in members:
        if name in m.bases: up = m.bases[name]
      if up.len == 0: break
      name = up
      inc result
  # (see `sharedMembers`)
  if members[0].shared: head.add ("import nimext_shared", ("", 0, 0, 0))
  for index in 0 ..< members.len:
    let m = members[index]
    let file = m.file
    var lines = m.lines
    if members.len > 1:
      # (an import below a `when` of a module of a cycle: see `cycleImport`)
      proc nested(n: PNode) =
        if n.kind in {nkImportStmt, nkFromStmt, nkImportExceptStmt, nkIncludeStmt}:
          let (text, changed) = cycleImport(n, file, root, files,
                                            imports.getOrDefault(file))
          if not changed: return
          var last = lineOf(n)
          proc reach(x: PNode) =
            last = max(last, lineOf(x))
            for c in x: reach(c)
          reach(n)
          let first = lineOf(n)
          let line = lines[first - 1]
          lines[first - 1] = line[0 ..< line.len - line.strip(trailing = false).len] &
            (if text.len > 0: text else: "discard")
          for l in first + 1 .. last: lines[l - 1] = ""
        elif n.kind in {nkWhenStmt, nkElifBranch, nkElse, nkStmtList}:
          for c in n: nested(c)
      for n in m.tree:
        if n.kind == nkWhenStmt: nested(n)
    var inside: HashSet[int]
    for (line, target) in imports.getOrDefault(file):
      if target in files and target != file: inside.incl line
    var starts: seq[int]
    for n in m.tree:
      # (A section's position is its first entry's: `type`, `const` and
      # the like are on a line of their own above it.)
      var start = lineOf(n)
      while start > 1 and (lines[start - 1].strip.len == 0 or
          lines[start - 1][0] in {' ', '#'}):
        dec start
      starts.add start
    var pyLines: HashSet[int]
    proc put(part: var seq[(string, Origin)]; first, last: int) =
      for l in first .. last:
        if l notin m.drop:
          # (what narrows a name stands before the line's own text)
          var shift = m.shift.getOrDefault(l)
          let narrowed = lines[l - 1].find(" {.used.} = pyNarrowed(")
          # (on the line of the header too, `proc f(): T = g(x)`)
          let mark = lines[l - 1].find(soleMark) + 1
          if narrowed >= 0 and lines[l - 1].strip.startsWith("var "):
            let ends = lines[l - 1].find("); ", narrowed)
            if ends >= 0:
              shift += ends + 3 - (lines[l - 1].len - lines[l - 1].strip(
                trailing = false).len)
          part.add (lines[l - 1], (file, l, shift, mark))
    if starts.len > 0: put(rest, 1, starts[0] - 1)
    else: put(rest, 1, lines.len)
    for (target, line) in m.extra:
      if target notin files and line notin extras:
        extras.incl line
        late.add (line, ("", 0, 0, 0))
    for (given, line) in m.classes:
      let name = m.renamed.getOrDefault(given, given)
      values.add ("let " & written(name & classSuffix) & "* = PyClassOf[" &
        written(name) & "]()", (file, line, 0, 0))
      # (what a dynamic access gives is taken for the class: see prelude.nim)
      # (`_Name` and `Name` are one name to Nim, after a prefix)
      # (Its name is quoted: Nim's reordering then keeps it before every
      # proc that follows, which it otherwise may read first.)
      values.add ("converter `nimextDyn" & name.replace("_", "U") &
        "`*(x: PyDyn): " &
        written(name) & " = discard", (file, line, 0, 0))
      # (so a list, a set or a tuple of them: what `d.get(key, [])` gives;
      # but only of one the project writes, where one may be wanted: a
      # converter costs each call whose argument is not its parameter's)
      for kind in ["PyListOf", "PySetOf", "PyTupleOf"]:
        if kind & "[" & given & "]" notin wanted and
            kind & "[" & name & "]" notin wanted:
          continue
        values.add ("converter `nimextDyn" & kind & name.replace("_", "U") &
          "`*(x: PyDyn): " & kind & "[" & written(name) & "] = discard",
          (file, line, 0, 0))
      # (and any tuple is a tuple of them, as Cython has a `tuple`: its items
      # unchecked)
      let tupled = "PyTupleOf[" & given & "]" in wanted or
        "PyTupleOf[" & name & "]" in wanted
      for given in (if tupled: @["PyTuple", "tuple[]"] else: @[]):
        values.add ("converter `nimextTupleOf" & name.replace("_", "U") &
          (if given == "PyTuple": "" else: "E") & "`*(x: " & given &
          "): PyTupleOf[" & written(name) & "] = discard", (file, line, 0, 0))
      # A list or set of the class is one of each class it is `of`, as a
      # list of Python's is. (To Nim, `PyListOf[Sub]` is no `PyListOf[Base]`.)
      var base = m.bases.getOrDefault(given)
      var depth = 0
      while base.len > 0 and base notin ["RootObj", "PyObject"] and depth < 8:
        let up = written(m.renamed.getOrDefault(base, base))
        for kind in ["PyListOf", "PySetOf", "PyTupleOf"]:
          if kind & "[" & base & "]" notin wanted and
              kind & "[" & m.renamed.getOrDefault(base, base) & "]" notin wanted:
            continue
          values.add ("when compiles(default(" & kind & "[" & up &
            "])) and " & written(name) & " is " & up & ":", (file, line, 0, 0))
          values.add ("  converter `nimext" & kind &
            name.replace("_", "U") & $depth & "`*(x: " & kind & "[" &
            written(name) & "]): " & kind & "[" & up & "] = discard",
            (file, line, 0, 0))
        var next = ""
        for other in members:
          if base in other.bases: next = other.bases[base]
        base = next
        inc depth
      if given in m.iterated:
        values.add ("iterator items*(a: " & written(name) & "): PyDyn = discard",
          (file, line, 0, 0))
      if given in m.asked:
        values.add ("proc contains*(a: " & written(name) &
          "; b: auto): bool = discard", (file, line, 0, 0))
      for field in m.callables.getOrDefault(given):
        # `self.read(n)` calls what the field `read` holds. (Not where a
        # module has a variable, a type or an import of that name, which
        # a template may not share.)
        if field in taken: continue
        values.add ("template " & written(field) & "*(self: " & written(name) &
          "; args: varargs[untyped]): PyDyn = pyFieldCall(self, " &
          escape(field) & ", args)",
          (file, line, 0, 0))
      # A class with `__getattr__` has whatever that gives: any name.
      var forwards = false
      for n in m.tree:
        if n.kind in {nkProcDef, nkFuncDef, nkMethodDef} and
            declName(n[namePos]) == "=getattr" and
            n[paramsPos].kind == nkFormalParams and n[paramsPos].len > 1 and
            n[paramsPos][1].kind == nkIdentDefs and
            n[paramsPos][1][^2].kind == nkIdent and
            n[paramsPos][1][^2].ident.s == given:
          forwards = true
      if given in m.added or forwards:
        # (see `pySubMember` in prelude.nim)
        let call = "untyped = pySubMember(" & name.escape & ", self, field, "
        let names = ", [" & (m.added.getOrDefault(given) &
          (if forwards: @["*"] else: @[])).mapIt(it.escape).join(", ") & "], "
        values.add ("macro `.`*(self: " & written(name) & "; field: untyped): " &
          call & "nil, nil" & names & "0)", (file, line, 0, 0))
        values.add ("macro `.()`*(self: " & written(name) & "; field: untyped; " &
          "args: varargs[untyped]): " & call & "args, nil" & names & "1)",
          (file, line, 0, 0))
        values.add ("macro `.=`*(self: " & written(name) & "; field: untyped; " &
          "value: untyped): " & call & "nil, value" & names & "2)",
          (file, line, 0, 0))
    var begun = false   # (past the imports: a declaration was read)
    for i, n in m.tree:
      let first = starts[i]
      let last = if i + 1 < starts.len: starts[i + 1] - 1 else: lines.len
      let line = lines[first - 1]
      defer:
        if n.kind in {nkTypeSection, nkProcDef, nkFuncDef, nkMethodDef,
                      nkIteratorDef, nkTemplateDef, nkMacroDef, nkConverterDef}:
          begun = true
      if "= pyImport(" in line or "PyClass = PyClassOf[" in line:
        # (`import py/sys`, rewritten, which may be several statements on
        # its line: once for the whole module)
        if first in pyLines: continue
        pyLines.incl first
        let indent = line[0 ..< line.len - line.strip(trailing = false).len]
        var kept: seq[string]
        for piece in line.strip.split("; "):
          # (`from py/pkg/member import Class` of a class that a member
          # declares: the class itself is here)
          let words = piece.splitWhitespace
          if words.len > 1:
            var name = words[1].strip(chars = {'`'})
            if words[0] == "let" and name.endsWith(classSuffix) and
                "PyClassOf[" in piece:
              name.setLen(name.len - classSuffix.len)
            if name in declared: continue
          if piece notin pyImports:
            pyImports.incl piece
            kept.add piece
        if kept.len > 0:
          head.add (indent & kept.join("; "), (file, first, 0, 0))
        continue
      if last < first: continue   # (two statements on one line)
      case n.kind
      of nkImportStmt, nkFromStmt, nkImportExceptStmt, nkIncludeStmt:
        # A member's import of another is the module itself.
        let (text, changed) =
          if members.len > 1: cycleImport(n, file, root, files, imports.getOrDefault(file))
          else: ("", false)
        if changed:
          if text.len > 0 and first notin m.drop:
            head.add (text, (file, first, 0, 0))
        elif n.kind == nkIncludeStmt and begun:
          # (a file included after what it is written for, the module's
          # types and procs: where it stands)
          put(rest, first, last)
        elif first notin inside: put(head, first, last)
      of nkExportStmt:
        # (What a member declares is the module's own, not to re-export.)
        var own = false
        for name in n:
          if declName(name) in declared: own = true
        if not own or members.len == 1: put(head, first, last)
      of nkTypeSection:
        if line.strip == "type":
          put(types, first + 1, last)
        elif line.startsWith("type "):
          # `type T = object` and its indented fields, two columns in
          types.add ("  " & line[5 .. ^1], (file, first, -3, 0))
          for l in first + 1 .. last:
            if lines[l - 1].strip.len > 0 and l notin m.drop:
              types.add ("  " & lines[l - 1], (file, l, 2, 0))
        else:
          put(rest, first, last)
      of nkIteratorDef:
        # (An iterator has no forward declaration: it goes before the procs
        # that loop over it, whichever file they are in, and after the
        # iterators it loops over: see below.)
        var chunk: seq[(string, Origin)]
        # (It stands before the iterator, which may call itself so.)
        # (Called where no loop is, a generator gives its object:
        # `list(self.each(x))`.)
        if declName(n[namePos]) notin ["items", "pairs"] and
            n[genericParamsPos].kind == nkEmpty and
            n[paramsPos].kind == nkFormalParams:
          let twin = copyTree(n)
          twin[paramsPos][0] = newNode(nkEmpty)
          twin[pragmasPos] = newNode(nkEmpty)
          twin[bodyPos] = newNode(nkEmpty)
          let text = renderTree(twin, {renderNoComments}).replace("\n", " ")
          if text.startsWith("iterator "):
            chunk.add ("proc " & text["iterator ".len .. ^1] &
              ": PyDyn = discard", (file, lineOf(n), 0, 0))
        put(chunk, first, last)
        var uses: HashSet[string]
        proc idents(x: PNode) =
          if x.kind == nkIdent: uses.incl x.ident.s
          elif x.kind == nkAccQuoted: uses.incl declName(x)
          else:
            for k in 0 ..< x.safeLen: idents(x[k])
        idents(n[bodyPos])
        iterChunks.add (declName(n[namePos]), uses, chunk)
      else:
        if n.kind in {nkProcDef, nkFuncDef} and
            n[pragmasPos].kind == nkPragma and
            mentions(n[pragmasPos], ["compileTime"]):
          # (What a type may be made with goes before the types, and so
          # before the converters that every later proc is kept after.)
          put(early, first, last)
          continue
        if m.topLevelProcs and (n.kind notin topLevelDeclarations or
            statementsOnly(n)):
          # (a statement, in a proc of its own that runs where it stands:
          # see `checkFiles`)
          rest.add ("proc " & topLevelProc & $index & "_" & $lineOf(n) &
            "() {.used.} =", (file, lineOf(n), 0, 0))
          var body: seq[(string, Origin)]
          put(body, first, last)
          for (text, o) in body:
            rest.add ("  " & text, (o.file, o.line, o.shift + 2,
                                    (if o.mark > 0: o.mark + 2 else: 0)))
          continue
        if n.kind in routines and n[bodyPos].kind == nkEmpty and
            (signature(n) in bodied or signature(n) in m.bodiedBy):
          # (the source's own forward declaration: its proc is given one
          # with the others, of this one's pragmas too; so is a proc of
          # the module that includes this file)
          continue
        # (none of a proc that the module which includes this file has
        # declared: that declaration is the one)
        let decl = if n.kind in routines and signature(n) notin m.declaredBy:
                     forwardDecl(n, forwarded.getOrDefault(signature(n)))
                   else: ""
        if decl.len > 0 and n.kind == nkMethodDef:
          methods.add (depthOf(n), (decl, (file, lineOf(n), 0, 0)))
        elif decl.len > 0: forward.add (decl, (file, lineOf(n), 0, 0))
        put(rest, first, last)
  # An iterator goes after the others that it names, of any member (its
  # name too: another class's iterator of that name), as Nim reads one
  # before the code that loops over it.
  var placed = newSeq[int](iterChunks.len)   # (0, 1 being placed, 2 placed)
  proc place(i: int; iters: var seq[(string, Origin)]) =
    if placed[i] != 0: return
    placed[i] = 1
    for j in 0 ..< iterChunks.len:
      if j != i and iterChunks[j].name in iterChunks[i].uses: place(j, iters)
    placed[i] = 2
    iters.add iterChunks[i].lines
  for i in 0 ..< iterChunks.len: place(i, iters)
  # Nim attaches a method to the methods of its class's base that are
  # declared before it: a base class's go first, whichever member has it.
  methods.sort(proc (a, b: (int, (string, Origin))): int = cmp(a[0], b[0]))
  for (_, decl) in methods: forward.add decl
  var text = @[reorder & "; " & preludeImport(root)]
  origins = @[("", 0, 0, 0)]
  for part in [head, late, early, @[("type", ("", 0, 0, 0))], types, values,
               forward, iters, rest]:
    if types.len == 0 and part.len == 1 and part[0][0] == "type": continue
    for (line, origin) in part:
      text.add line
      origins.add origin
  text.join("\n") & "\n"

proc checkFiles*(files: seq[string]; modules: seq[string] = @[];
                 extraPaths: seq[string] = @[];
                 defines: seq[string] = @[];
                 imports: Imports = initTable[string, seq[(int, string)]](),
                 runner: CheckRunner;
                 topLevelProcs = false;
                 texts = initTable[string, string]();
                 os = ""; cpu = ""): CheckResult =
  ## Runs one check of Nim's, as `nim check` would, over `files`, with
  ## `runner`. `modules` are the other `.nim` files they import, directly or
  ## not: the checker reads a copy of each file, in which `import py/...` is
  ## rewritten (see `rewritePyImports`), and an imported module that is not
  ## listed is read as it is.
  ##
  ## `imports` says which of the files import which: those of an import
  ## cycle are checked as one module (see `mergeCycle`).
  ##
  ## `os` is the system the check is for, as `--os` names it ("" for the
  ## host).
  ##
  ## `texts` has the text of files already read (by absolute path), which
  ## the check takes as it is.
  ##
  ## With `topLevelProcs`, each top-level statement other than a declaration
  ## is a proc's body (`topLevelProc`), so that Nim's check keeps it typed,
  ## as a top-level statement it does not: for a back end, which runs it
  ## when the module starts.
  let support = supportDir()
  let nim =
    try: nimExe()
    except OSError:
      # (a runner given NIMROOT needs no `nim`)
      if existsEnv("NIMROOT"): getEnv("NIMROOT") / "bin" / "nim"
      else: raise
  let inputs = files.mapIt(absolutePath(it)).deduplicate
  var all = inputs
  for m in modules:
    if absolutePath(m) notin all: all.add absolutePath(m)
  var sources: seq[string]
  for i, f in all:
    let text = if f in texts: texts[f] else: readFile(f)
    result.texts[f] = text
    sources.add rewritePyImports(text)[0]

  # A tree of its own for each run: nothing stale can satisfy an import.
  let root = support / ("run" & $getCurrentProcessId())
  removeDir(root)
  defer:
    # (`NIMEXT_KEEP_CHECK=1` leaves what Nim read, to look at.)
    if getEnv("NIMEXT_KEEP_CHECK").len == 0: removeDir(root)
    else: stderr.writeLine "nimext: the checker's files are in " & root
  # The copy Nim reads of each file, and where each of its lines is from.
  var origins: Table[string, seq[Origin]]
  var merged: Table[string, string]   # the module of a file's cycle
  var mods: seq[Module]
  for i, f in all:
    mods.add prepare(f, sources[i])
    mods[^1].topLevelProcs = topLevelProcs
    fstringEdits(mods[^1])
    bytesLiteralEdits(mods[^1])
    unpackEdits(mods[^1])
    genericDotEdits(mods[^1])
  block:
    # (`type T = object`, with no base: a struct of C)
    var structs: HashSet[string]
    for m in mods:
      for section in m.tree:
        if section.kind != nkTypeSection: continue
        for def in section:
          if def.kind == nkTypeDef and def[^1].kind == nkObjectTy and
              def[^1].len > 1 and def[^1][1].kind == nkEmpty:
            structs.incl declName(def[0])
    for m in mods.mitems: m.structs = structs
  sharedMembers(mods, root)
  callbackEdits(mods)
  kwargsEdits(mods)
  classesAsValues(mods, imports, root)
  let wanted = containerTypes(mods)
  includedForwards(mods)
  for c, members in cycles(all, imports):
    let path = root / ("nimext_cycle" & $c & ".nim")
    var where: seq[Origin]
    createDir(root)
    writeFile(path, layOut(members.mapIt(mods[all.find(it)]), imports, where, wanted, root))
    origins[path] = where
    for f in members: merged[f] = path
  for i, f in all:
    let copy = mirrored(root, f)
    createDir(copy.parentDir)
    if f in merged:
      writeFile(copy, "import " & merged[f].changeFileExt("").escape &
        "\nexport " & merged[f].splitFile.name & "\n")
      origins[copy] = @[(f, 1, 0, 0), (f, 1, 0, 0), (f, 1, 0, 0)]
      continue
    var where: seq[Origin]
    writeFile(copy, layOut(@[mods[i]], imports, where, wanted, root))
    origins[copy] = where
  var umbrella = ""
  for i, f in inputs:
    umbrella.add "import " & mirrored(root, f).changeFileExt("").escape &
      " as nimextChecked" & $i & "\n"
  let target = root / "nimext_check_all.nim"
  writeFile(target, umbrella)

  # `from libav as lib import X`: the translator spells X as `lib.X`, but
  # Nim sees `lib` as unused; that warning is noise here.
  var args = @["check", "--hints:off", "--colors:off",
    "--warning:UnusedImport:off", "--listFullPaths:on",
    # (Nim warns, as a `User` warning, of what `codeReordering` can't do.)
    "--warning:User:off",
    # (Nim deprecates `IndexError` and others, which here are Python's.)
    "--warning:Deprecated:off",
    # (A Python exception class is an `Exception`.)
    "--warning:InheritFromException:off",
    "--warning:ImplicitDefaultValue:off",
    # (a `method` here is one of a Cython class, not of Nim's dispatch)
    "--warning:UseBase:off"]
  # A module is looked for where the translator looks: beside the files,
  # then in the search paths. The copies come first.
  var dirs: seq[string]
  for d in inputs.mapIt(it.parentDir) & extraPaths.mapIt(absolutePath(it)):
    if d notin dirs: dirs.add d
  # (Nim looks in the path given last first.)
  args.add "--path:" & support
  args.add "--path:" & root
  for i in countdown(dirs.high, 0): args.add "--path:" & dirs[i]
  for i in countdown(dirs.high, 0):
    args.add "--path:" & mirrored(root, dirs[i] / "x.nim").parentDir
  for d in defines: args.add "-d:" & d
  if os.len > 0: args.add "--os:" & os   # (the system the C is for)
  if cpu.len > 0: args.add "--cpu:" & cpu   # (and the processor)
  args.add target
  var (output, code) = runner(nim, args)
  if getEnv("NIMEXT_KEEP_CHECK").len > 0:
    writeFile(root / "nim-output.txt", output)   # (as Nim wrote it)
    writeFile(root / "nim-command.txt", quoteShell(nim) & " " &
      args.map(quoteShell).join(" ") & "\n")
  # Back to the files' own paths. (The temp dir may be reached through a
  # symlink; macOS: /var -> /private/var.)
  for copy, where in origins:
    for path in [expandFilename(copy), copy]:
      # `path(line, col)` becomes the position in the file the line is from
      var at = output.find(path & "(")
      while at >= 0:
        let open = at + path.len
        var stop = open + 1
        while stop < output.len and output[stop] in Digits: inc stop
        var fixed = path & "("
        if stop > open + 1 and stop + 1 < output.len and output[stop] == ',':
          let line = parseInt(output[open + 1 ..< stop])
          var colEnd = stop + 2
          while colEnd < output.len and output[colEnd] in Digits: inc colEnd
          let origin = if line in 1 .. where.len: where[line - 1]
                       else: where[^1]
          if origin.file.len > 0 and colEnd > stop + 2:
            var col = parseInt(output[stop + 2 ..< colEnd])
            if origin.mark > 0 and col >= origin.mark:
              # (past the mark the checker wrote before a body, the column
              # of its text; on the mark, the body's)
              col = max(origin.mark, col - soleMark.len)
            col -= origin.shift
            fixed = origin.file & "(" & $origin.line & ", " & $max(col, 1)
            stop = colEnd
          else:
            # A line of the checker's own. What Nim says of one follows
            # from an error it reports elsewhere: a method that a module
            # with an error did not get to declare.
            fixed = generated & "("
            stop = open + 1
        else:
          stop = open + 1
        output = output[0 ..< at] & fixed & output[stop .. ^1]
        at = output.find(path & "(", at + fixed.len)
  for f in all:
    let copy = mirrored(root, f)
    output = output.replace(expandFilename(copy), f).replace(copy, f)
  var failed: HashSet[string]
  var lines: seq[string]
  for line in output.strip.splitLines:
    if "nimext_check_all.nim" in line and " Error: " notin line: continue
    if generated in line: continue
    var line = line
    # (An error of the checker's own says where it is, not where its
    # words are kept; and what is declared twice says it once.)
    let usage = line.find("; usage of '")
    if usage >= 0 and "is an {.error.} defined at" in line:
      line.setLen(usage)
      if line in lines: continue
    lines.add line
    let f = errorFile(line)
    if f.len > 0: failed.incl f
  for m in mods:
    if m.file notin inputs: continue   # (a module that is only imported)
    for (l, c, message) in m.problems:
      lines.add m.file & "(" & $l & ", " & $c & ") Error: " & message
      if code == 0: code = 1
      failed.incl m.file
  result.output = lines.join("\n")
  result.code = code
  for copy, where in origins:
    var m: seq[(string, int)]
    for o in where: m.add (o.file, o.line)
    result.lines[copy] = m
    result.lines[expandFilename(copy)] = m
  for f in all:
    if f in failed: result.failed.add f
  if code != 0 and result.failed.len == 0:
    result.failed = inputs   # an error that names no file of ours
