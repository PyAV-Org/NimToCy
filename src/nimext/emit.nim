## nimext's back end: C for one module, from Nim's typed tree, on its
## runtime (runtime.h).

import std/[os, strutils, tables, sets, algorithm, sequtils]
import compiler/[ast, options, renderer, types, msgs, int128, lineinfos, platform,
                 typeallowed]
import ./check
import ./stdfuncs
from ./platforms import libModules, plainLibModules
from ./parse import parseNim, NimSyntaxError

const runtimeH = staticRead("runtime.h")

type
  NimextError* = object of CatchableError

  UnwindKind = enum
    uHandler   ## an `except` branch (or `finally` after an error)
    uFinally   ## the body of a `try` that has `finally`
    uWith      ## the body of a `with`
    uCritical  ## the body of a `with cython.critical_section(x)`

  Unwind = object
    ## What leaving a block by `return`, `break` or `continue` must do.
    kind: UnwindKind
    old, exc: string   ## uHandler: the exception handled before, and this one
    body: PNode        ## uFinally: the `finally` code
    exit: string       ## uWith: the manager's `__exit__`; uCritical: the lock
    outer: string      ## uFinally, uWith: where an error outside it goes
    loops: int         ## the loops around it

  Fn = object
    lines: seq[string]
    ind: int
    names: Table[int, string]       ## a local's C name, by symbol id
    used: HashSet[string]
    resultSym: PSym
    ret: PType
    tmps: int
    full: bool        ## it may raise, or holds objects: errors and cleanup
    sym: PSym
    decls: seq[string]      ## what the function declares first
    objVars: seq[string]    ## the objects it releases as it ends
    scopes: seq[seq[string]]  ## each statement's temporaries of objects
    freeObj: seq[string]      ## temporaries to use again
    touched: seq[seq[string]] ## the temporaries of each `try`'s body
    errLabel: string
    stmtLine: int           ## the source line of the statement made now
    unwind: seq[Unwind]
    loops: int
    loopScopes: seq[int]    ## how many statements were open as each loop began
    blocks: seq[BlockAt]    ## the blocks around, innermost last
    inl: seq[InlineFor]     ## the inlined iterators whose body is made now
    ucs4: HashSet[int]      ## the `char`s that are a str's, `Py_UCS4`s: see `pyLoop`
    deleted: HashSet[int]   ## the locals that a `del` unbinds, whose reads are checked
    constTuples: Table[int, string]  ## a `let` tuple of literals: its constant tuple
    gen: bool               ## a generator's: its variables are its frame's
    lean: bool              ## its statements' temporaries are released where
                            ## it leaves for its end (see `goTo`), not there
    stmtTemps: HashSet[string]  ## those temporaries (`objTmp`'s own)
    resumes: int            ## (a generator's) its `yield`s so far
    viewBufs: Table[int, string]  ## a memory view's buffer, by its symbol's id
    seqVars: seq[string]    ## the seqs it frees as it ends (see `seqVar`)
    seqTmps: HashSet[string]  ## those of them that hold a value made here
    seqDecl: HashSet[string]  ## the seqs it declares
    setFirst: HashSet[int]    ## its object variables assigned before any read: no default
    narrowed: HashSet[int]    ## its variables that are a parameter narrowed: borrowed
    itemPtrs: HashSet[int]  ## loop variables of objects that point at a seq's item (`mitems`)
    unpacked: Table[int, seq[PSym]]  ## a loop's tuple, and the names it is unpacked into
    cBytes: Table[int, string]  ## loop variables over bytes kept as C bytes
    held: Table[pointer, string]  ## parts of a statement already computed,
                                  ## in Nim's order (see `nkAsgn`)

  BlockAt = object
    ## A `block` a `break` may leave: what was open as it began.
    id: int                 ## its label's symbol id, or 0
    label: string           ## the C label after it
    scopes, unwind, loops: int
    used: bool
    cont: string            ## of an inlined iterator's `for`: the C label
                            ## that its `continue` goes to, or ""
    contScopes, contUnwind: int
    contUsed: bool

  InlineFor = object
    ## A `for` over an iterator of Nim's library, inlined (see `inlineFor`):
    ## what its `yield` runs.
    vars: seq[PSym]
    body: PNode
    blockAt: int            ## its `BlockAt`, in `blocks`
    loops: int

  ClassInfo = ref object
    ## One of the module's classes (see classes.nim).
    t, obj: PType               ## its `ref` type, and its object
    name, mang, tyVar: string   ## its name, as C names it, and its type's
    home: string                ## its module (Python's name for it)
    base: ClassInfo
    fields: seq[PSym]           ## its own fields
    vis: seq[seq[string]]       ## each field's pragmas (`readonly`, `public`)
    cinit, init, destroy: PSym  ## `=cinit`, `=init`, `=destroy`
    mdefs: seq[string]          ## its methods' `PyMethodDef`s
    statics: seq[string]        ## its static methods' names
    slots: seq[PSym]            ## its vtable: the `method` that starts each
    impls: seq[PSym]            ## and the one of each that it calls
    props: seq[tuple[name: string; get, set: PSym]]   ## its properties
    specials: Table[string, PSym]   ## its special methods, by Python's name
    final, noGcClear: bool      ## `{.final.}`, `{.noGcClear.}`
    noPythonNew: bool           ## `{.noPythonNew.}`, its own or a base's

  PyClassInfo = ref object
    ## One of the module's Python classes, `{.pyclass.}` (see classes.nim).
    obj: PType
    name, tyVar: string
    base: PyClassInfo     ## a Python class of the module's, its base
    baseExc: string       ## or one of Python's exceptions
    fields: seq[PSym]     ## its attributes, which its `__init__` may take
    procs: seq[PSym]      ## its methods
    firstBase: string     ## or a class it imports from a Python module
    more: seq[string]     ## its other bases (`{.bases: [A, B].}`)
    deps: seq[PyClassInfo]  ## the module's classes among them
    decorators: seq[string] ## `{.decorator: d.}`, each as C has it
    statics: seq[PSym]    ## its static and class methods
    iter: PSym            ## its `items`, Python's `__iter__`

  Run* = ref object
    ## What the modules of one run know of each other.
    pyStrType*: PType   ## pytypes' `PyStr`: see `exprRaw`
    modules*: Table[string, string]
      ## each file's (by its absolute path) Python module: `av.codec.codec`
    fallible: HashSet[int]          ## the procs that may raise, of them all
    procs: seq[PSym]                ## every proc of theirs
    calls: Table[int, seq[PSym]]    ## and the procs each one calls
    classByObj: Table[int, ClassInfo]   ## their classes, by object type id
    classes: seq[ClassInfo]             ## (each after its base, once linked)
    slotOf: Table[int, (ClassInfo, int)]  ## a method's class's slot, by id
    quiet*: HashSet[int]   ## methods that never raise, as their slot's one says
    proven*: HashSet[int]  ## procs of Python's objects seen to raise nothing: `cantRaise`
    libProcs*: HashSet[int]  ## Nim's library's procs: their `raises: []` counts no Defect
    cpdefs: HashSet[int]   ## methods Python calls too: a cpdef one's overrides
    deps: Table[string, seq[string]]   ## the run's modules each one imports
    methodProcs: seq[PSym]              ## their procs that may be methods
    instArgs*: Table[int, seq[PType]]
      ## a generic proc's instance's type arguments, by its symbol's id
    shared: HashSet[int]
      ## the procs and variables, not exported, that another module's
      ## instance of their module's generic proc uses: exported all the same

  Emitter* = object
    run: Run
    conf: ConfigRef
    module: PSym
    ownFile: string                 ## its source file (an absolute path)
    modName, file: string
    libGlobals: HashSet[int]        ## Nim's library's variables this module declares
    imported: Table[int, string]
      ## another module's proc's C variable, its function, by symbol id
    importInits: seq[string]        ## what fills them, as the module starts
    bundleNames: seq[string]        ## its exported procs' names in a bundle: `bundleSym`
    importedModules: OrderedTable[string, string]
      ## another of the run's modules, by Python name: its C variable
    symbols, procs, starts: seq[PSym]   ## (see `prepare`)
    instances: seq[PSym]
      ## the instances of the run's generic procs that it uses, its own
      ## static functions (see `findInstances`)
    instanceIds: HashSet[int]   ## (theirs, by symbol id)
    inlineIters: seq[PSym]      ## Nim's library's iterators it inlines (see `inlineFor`)
    instanceErrors: seq[(PNode, string)]
      ## the uses of instances that nimext writes no C of, and why
    libUse: Table[int, (PNode, PSym)]
      ## of a proc of Nim's library that it compiles (see `libProc`), the
      ## module's use that it is for: its call, and the proc it calls
    libRoot: (PNode, PSym)   ## that of the proc being written, if any
    headers: seq[string]
    protos, bodies: seq[string]
    exports: seq[(string, string)]   ## (each name, and its row of the table)
    defs: seq[string]               ## what puts each def proc in the module
    consts: OrderedTable[string, string]   ## a constant's C variable, by
                                           ## its kind and text
    strLits: Table[string, string]  ## a Nim string literal's C, by its text
    constDefs: seq[string]
    seqInits: seq[string]   ## what a constant seq's block needs as the module starts
    procNames: Table[int, string]   ## a proc's C name, by symbol id
    typeNames: Table[int, string]   ## a struct's C name, by type id
    typeShapes: Table[string, string]   ## an object's struct by its name and fields
    elemNames: Table[string, string]   ## a seq item's `__ntc_elem`, by its C type
    tupleNames: Table[string, string]  ## a tuple's C struct, by its items'
    oaNames: HashSet[string]   ## the item types of the openArray structs made
    helpers: HashSet[string]        ## the converters made so far
    typeDefs: seq[string]           ## the structs, each after its fields'
    globals: seq[string]            ## the module's variables
    procNameSet: HashSet[string]
    fallible: HashSet[int]          ## the procs that may raise, by id
    classes: seq[ClassInfo]         ## each after its base
    critical: Table[int, PNode]
      ## a `with cython.critical_section(x)`'s manager, by id: `x`
    foreign: TableRef[int, ClassInfo]
      ## the classes of the run's other modules that it uses, by object id
    pyClasses: seq[PyClassInfo]       ## each after its base
    pyImports: Table[string, (string, string)]
    pyModuleVars: Table[string, string]
      ## the C globals of `import py/m`, each its module's name: see `fastCall`
    localPyImports: Table[string, (string, string)]   ## those in a proc: see `findPyImports`
    importedIn: HashSet[(int, string)]   ## those, by their proc's line
    autoTests: seq[string]   ## what fills `__test__`: see `autoTest`
    fmtText: string   ## the f-string part being made, whose nodes are at its literal
    literals: Table[string, seq[string]]
      ## `let T = Literal["a", "b"]`: Python's, which the checker makes a type
    fnTypes: Table[string, string]   ## a C function pointer's signature: its typedef
    pyGlobals: HashSet[int]   ## the module's Python globals: see `emitGlobal`
    declared: HashSet[string]   ## the names its source declares: see `sourceName`
    pyValued: Table[string, seq[PNode]]   ## its Python classes' valued attributes
    orNone: HashSet[(int, string)]   ## its `OrNone[T]` parameters: see `findOrNone`
    sourceLines: Table[string, seq[string]]   ## (see `pushedHeader`)
    verbatims: Table[(string, int), string]   ## a push's C code: see `verbatimOf`
    docs: Table[int, string]        ## each proc's doc comment, by its line
    innerOf: Table[int, PSym]       ## the proc a nested one is defined in
    nestedOf: Table[int, PSym]      ## and of a closure, which takes its env
                                    ## (see closures.nim)
    nested: Table[int, seq[PSym]]   ## each proc's nested procs, of any
                                    ## depth, each after the one it is in
    plainNested: seq[PSym]          ## the nested procs that are no closures
    envVars: Table[int, seq[PSym]]  ## each proc's variables that its
                                    ## closures share (see closures.nim)
    envField: Table[int, string]    ## each one's C name, its env's field
    twinOf: Table[int, PSym]
      ## the checker's twin of a `def` iterator (a proc of its name, which
      ## gives its generator where no loop calls it): the iterator
    classDocs: Table[string, string]  ## each class's, and `Class.field`'s
    moduleDoc: string
      ## `from py/m import x [as y]`: y's module and name
    pyClassByObj: Table[int, PyClassInfo]
    lines: Table[string, seq[(string, int)]]
      ## where each line of a file Nim read is from (see `checkFiles`)
    sources: Table[string, seq[string]]   ## the text of those files
    ruleErrors: seq[(string, int, int, string)]   ## see rules.nim
    fn: Fn

proc srcLine(e: Emitter; info: TLineInfo): int =
  ## The line of the source file, where Nim read the checker's copy of it.
  result = info.line.int
  let path = toFullPath(e.conf, info.fileIndex)
  if path in e.lines and result in 1 .. e.lines[path].len:
    result = e.lines[path][result - 1][1]

proc homeFile(e: Emitter; s: PSym): string =
  ## The source file (an absolute path) that `s` is declared in: of the
  ## checker's copy, whose module may be an import cycle's (see `checkFiles`).
  ## (An instance of a generic proc is the module's that uses it.)
  if s.id in e.instanceIds: return e.ownFile
  let path = toFullPath(e.conf, s.info.fileIndex)
  let line = s.info.line.int
  if path in e.lines and line in 1 .. e.lines[path].len:
    # (of a file that its module includes, `include parts`: the module's,
    # whose text it is)
    var m = s.owner
    while m != nil and m.kind != skModule: m = m.owner
    if m != nil:
      let whole = toFullPath(e.conf, m.info.fileIndex)
      if whole != path and whole in e.lines:
        for (file, _) in e.lines[whole]:
          # (the first line that is the module's own, not the checker's)
          if file.len > 0 and file[0] != '\1': return absPath(file)
    return absPath(e.lines[path][line - 1][0])
  path

proc where(e: Emitter; n: PNode): string =
  ## `file(line, col) `, of the source, where `n` is.
  if n == nil: return ""
  let path = toFullPath(e.conf, n.info.fileIndex)
  let line = n.info.line.int
  result = toFileLineCol(e.conf, n.info) & " "
  if path in e.lines and line in 1 .. e.lines[path].len:
    let (f, l) = e.lines[path][line - 1]
    # (the column in the source's line: the checker's copy of it may have
    # more, `discard nimextSole; ` before a proc's first statement; of a
    # column in what both lines begin or end with, the source's)
    var col = n.info.col.int
    let copy = if path in e.sources and line <= e.sources[path].len: e.sources[path][line - 1]
               else: ""
    let src = try: readFile(f).splitLines[l - 1] except CatchableError: copy
    if copy != src and copy.len > 0:
      var pre = 0
      while pre < min(copy.len, src.len) and copy[pre] == src[pre]: inc pre
      var suf = 0
      while suf < min(copy.len, src.len) - pre and
          copy[copy.len - 1 - suf] == src[src.len - 1 - suf]: inc suf
      if col >= pre and col >= copy.len - suf: col -= copy.len - src.len
    result = f & "(" & $l & ", " & $(col + 1) & ") "

proc fail(e: Emitter; n: PNode; msg: string) {.noreturn.} =
  when compileOption("stacktrace"):
    if existsEnv("NIMEXT_TRACE"): stderr.writeLine getStackTrace()
  let (use, lib) = e.libRoot
  if use != nil and n != nil and toFullPath(e.conf, n.info.fileIndex) notin e.lines:
    # (in a proc of Nim's library that nimext compiles: at the module's use
    # of it, with where in Nim's it is)
    var m = lib.owner
    while m != nil and m.kind != skModule: m = m.owner
    raise newException(NimextError, e.where(use) & "Error: nimext: Nim's `" &
      lib.name.s & "` (of " & m.name.s & ") can't be compiled yet: " & msg &
      " (at " & e.where(n).strip.extractFilename & ")")
  raise newException(NimextError, e.where(n) & "Error: nimext: " & msg)

proc cstr(s: string): string =
  result = "\""
  for ch in s:
    case ch
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    elif ch < ' ' or ch > '~': result.add "\\" & toOct(ord(ch), 3)
    else: result.add ch
  result.add "\""

proc mangle(s: string): string =
  ## A Nim name as a C identifier: its letters and digits, and the code of
  ## anything else.
  for ch in s:
    if ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}: result.add ch
    else: result.add "_" & toHex(ord(ch), 2)

# ---------------------------------------------------------------------------
# types

const cNames = {
  # C's own, as prelude.nim and system name them
  "cint": "int", "cuint": "unsigned int", "clong": "long",
  "culong": "unsigned long", "clonglong": "long long",
  "culonglong": "unsigned long long", "cshort": "short",
  "cushort": "unsigned short", "cchar": "char", "cschar": "signed char",
  "cuchar": "unsigned char", "csize_t": "size_t", "cfloat": "float",
  "cdouble": "double", "clongdouble": "long double",
  "int8": "int8_t", "int16": "int16_t", "int32": "int32_t",
  "int64": "int64_t", "uint8": "uint8_t", "uint16": "uint16_t",
  "uint32": "uint32_t", "uint64": "uint64_t", "byte": "uint8_t",
  "int8_t": "int8_t", "int16_t": "int16_t", "int32_t": "int32_t",
  "int64_t": "int64_t", "uint8_t": "uint8_t", "uint16_t": "uint16_t",
  "uint32_t": "uint32_t", "uint64_t": "uint64_t", "intptr_t": "intptr_t",
  "uintptr_t": "uintptr_t", "intmax_t": "intmax_t", "uintmax_t": "uintmax_t",
  "size_t": "size_t", "ssize_t": "Py_ssize_t", "ptrdiff_t": "ptrdiff_t",
  "Py_ssize_t": "Py_ssize_t",
  # Nim's, as the translator has them: `int` is a Py_ssize_t, `bint` a
  # C int, `bool` C99's
  "int": "Py_ssize_t", "uint": "size_t", "float": "double",
  "float64": "double", "float32": "float", "bool": "bool", "bint": "int",
  "char": "char", "pointer": "void *", "ConstPointer": "const void *"}.toTable

const cKeywords = ["auto", "break", "case", "char", "const", "continue",
  "default", "do", "double", "else", "enum", "extern", "float", "for", "goto",
  "if", "inline", "int", "long", "register", "restrict", "return", "short",
  "signed", "sizeof", "static", "struct", "switch", "typedef", "union",
  "unsigned", "void", "volatile", "while", "bool", "true", "false"]

proc fieldName(s: PSym): string =
  ## A field's C name: its own, unless C has the word.
  result = mangle(s.name.s)
  if result in cKeywords: result.add "_"

proc decl(e: var Emitter; t: PType; name: string; n: PNode = nil): string

proc verbatimOf(e: var Emitter; path: string; at: int): string =
  ## The C code of the `{.push importc, verbatim: """...""".}` whose line
  ## (from 0) of `path` is `at`: its string, as Nim reads it.
  let key = (path, at)
  if key in e.verbatims: return e.verbatims[key]
  let lines = e.sourceLines[path]
  # (the pragma's lines: to the `.}` after its string, which may be of many)
  var last = at
  var after = lines[at].find("verbatim:")
  let open = lines[at].find("\"\"\"", after)
  if open >= 0:
    after = lines[at].find("\"\"\"", open + 3)
    while after < 0 and last + 1 < lines.len:
      inc last
      after = lines[last].find("\"\"\"")
  while after >= 0 and lines[last].find(".}", after) < 0 and last + 1 < lines.len:
    inc last
    after = 0
  proc text(n: PNode): (bool, string) =
    if n.kind == nkExprColonExpr and n[0].kind == nkIdent and
        n[0].ident.s == "verbatim" and n[1].kind in {nkStrLit .. nkTripleStrLit}:
      return (true, n[1].strVal)
    for i in 0 ..< n.safeLen:
      let r = text(n[i])
      if r[0]: return r
    (false, "")
  result = ""
  try:
    result = text(parseNim(lines[at .. last].join("\n").strip(trailing = false),
      path).tree)[1]
  except NimSyntaxError: discard
  result = result.dedent.strip(chars = {'\n', '\r'})
  e.verbatims[key] = result

proc pushedHeader(e: var Emitter; s: PSym): string =
  ## The header of a `{.push header: "h", importc.}` that `s` is declared
  ## in, or "": Nim's `push` marks procs, not types, but a type there is C's.
  ## One with `verbatim: "code"` has its C code too, after a '\1': what
  ## Cython's `cdef extern from *` has in its string, with or without a
  ## header. (A file the check did not read, as the check read it: one of
  ## Nim's.)
  var path = toFullPath(e.conf, s.info.fileIndex)
  var line = s.info.line.int
  if path in e.lines and line in 1 .. e.lines[path].len:
    (path, line) = e.lines[path][line - 1]   # (the source, not the checker's copy)
  if path notin e.sourceLines:
    e.sourceLines[path] = (try: readFile(path).splitLines except IOError: @[])
  let lines = e.sourceLines[path]
  var i = min(line - 2, lines.len - 1)
  while i >= 0:
    let l = lines[i].strip
    if l.startsWith("{.pop") : return ""
    if l.startsWith("{.push") and "importc" in l and
        ("header:" in l or "verbatim:" in l):
      let code = l.find("verbatim:")
      # (a header named before the code, not a word of the code)
      let named = l.find("header:")
      if named >= 0 and (code < 0 or named < code):
        let a = l.find('"', named)
        let b = if a >= 0: l.find('"', a + 1) else: -1
        if b > a: result = l[a + 1 ..< b]
      if code >= 0: result.add "\1" & e.verbatimOf(path, i)
      return
    dec i
  ""

proc sourceLine(e: var Emitter; info: TLineInfo): int =
  ## The line of the source that `info`, of the checker's copy, is from.
  let path = toFullPath(e.conf, info.fileIndex)
  result = info.line.int
  if path in e.lines and result in 1 .. e.lines[path].len:
    result = e.lines[path][result - 1][1]

proc orNoneParam(e: var Emitter; s: PSym; name: string): bool =
  ## Whether the source declares the parameter `name` of `s` `OrNone[T]`,
  ## which Nim's type no longer tells.
  (e.sourceLine(s.info), name) in e.orNone

proc branchField(f: PSym): bool =
  ## Whether `f` is a field of a branch of its object's `case`: one the
  ## object has only while it is of that branch, and nil otherwise.
  proc holds(n: PNode; f: PSym; inCase: bool): bool =
    if n == nil: return false
    case n.kind
    of nkSym: return inCase and n.sym.id == f.id
    of nkRecCase:
      for i in 1 ..< n.len:
        if n[i].len > 0 and holds(n[i][^1], f, true): return true
    else:
      for i in 0 ..< n.safeLen:
        if holds(n[i], f, inCase): return true
    false
  var t = if f.owner != nil: f.owner.typ else: nil
  if t != nil: t = t.skipTypes({tyGenericInst, tyAlias, tyRef, tyPtr, tyOwned})
  t != nil and t.kind == tyObject and holds(t.n, f, false)

proc orNoneField(e: var Emitter; f: PSym): bool =
  ## Whether the source declares the field `f` `OrNone[T]`, which Nim's
  ## type no longer tells: the type on its line, after its name (true where
  ## the line can't be read, as of a field that may be None). A field of an
  ## object's `case` may be None too, as that of a branch it is not of.
  if branchField(f): return true
  var path = toFullPath(e.conf, f.info.fileIndex)
  var line = f.info.line.int
  if path in e.lines and line in 1 .. e.lines[path].len:
    (path, line) = e.lines[path][line - 1]   # (the source, not the checker's copy)
  if path notin e.sourceLines:
    e.sourceLines[path] = (try: readFile(path).splitLines except IOError: @[])
  let lines = e.sourceLines[path]
  if line notin 1 .. lines.len: return true
  var text = lines[line - 1]
  let hash = text.find('#')
  if hash >= 0: text = text[0 ..< hash]
  # (without its pragmas, whose arguments have colons of their own)
  var at = text.find("{.")
  while at >= 0:
    let shut = text.find(".}", at + 2)
    if shut < 0: break
    text = text[0 ..< at] & text[shut + 2 .. ^1]
    at = text.find("{.")
  let colon = text.find(':')
  if colon < 0: return true
  text[colon + 1 .. ^1].strip.startsWith("OrNone[")

proc findOrNone(e: var Emitter; source: PNode) =
  ## The parameters the source declares `OrNone[T]`, by their proc's line
  ## (and its result, as "result").
  if source == nil: return
  case source.kind
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef:
    let line = source[namePos].info.line.int
    if source.len > paramsPos and source[paramsPos].kind == nkFormalParams:
      let r = source[paramsPos][0]
      if r.kind == nkBracketExpr and r[0].kind == nkIdent and r[0].ident.s == "OrNone":
        e.orNone.incl (line, "result")
      for d in source[paramsPos].sons[1 .. ^1]:
        if d.kind != nkIdentDefs: continue
        let t = d[^2]
        if t.kind == nkBracketExpr and t[0].kind == nkIdent and t[0].ident.s == "OrNone":
          for k in 0 ..< d.len - 2:
            var n = d[k]
            while n.kind in {nkPragmaExpr, nkPostfix, nkAccQuoted} and n.len > 0:
              n = if n.kind == nkPostfix: n[1] else: n[0]
            if n.kind == nkIdent: e.orNone.incl (line, n.ident.s)
    if source.len > bodyPos: e.findOrNone(source[bodyPos])
  else:
    for i in 0 ..< source.safeLen: e.findOrNone(source[i])

proc addHeader(e: var Emitter; s: PSym) =
  ## The header that declares an `importc` symbol, included once (as Nim
  ## includes it: a name in "" or <> is used as it is), or the header of
  ## the `{.push header: h.}` it is in.
  var h = ""
  if s.annex != nil and s.annex.path != nil and
      s.annex.path.kind in {nkStrLit .. nkTripleStrLit}:
    h = s.annex.path.strVal
    if s.annex.kind == libDynamic:
      # (`dynlib: "kernel32"`, Windows' own library, which C links: the
      # functions are `<windows.h>`'s; any other is no header)
      let lib = h.toLowerAscii.replace(".dll", "")
      h = if lib in ["kernel32", "user32", "advapi32", "ws2_32", "shell32",
                     "ole32", "ntdll", "bcrypt"]: "<windows.h>"
          else: ""
      if h.len > 0 and lib != "kernel32" and "winlib " & lib notin e.helpers:
        # (not one a C compiler links by default: named for Microsoft's
        # linker, as its own headers name theirs)
        e.helpers.incl "winlib " & lib
        e.globals.add "#if defined(_MSC_VER)\n#pragma comment(lib, \"" & lib & ".lib\")\n#endif"
  else: h = e.pushedHeader(s)
  if h.len == 0 and s.loc.snippet in ["sysctl", "sysctlbyname"]:
    # (`std/cpuinfo`'s, whose headers it names in an `emit`: in this order)
    h = "#include <sys/types.h>\n#include <sys/param.h>\n#include <sys/sysctl.h>"
  # (a `verbatim` push's C code: after its header, as Cython has it; kept
  # among the headers, in the order the module first uses them)
  var code = ""
  var cut = h.find('\1')
  if cut < 0 and h.len > 0 and (s.annex == nil or s.annex.kind != libDynamic):
    # (one that Nim gave its push's header: the push's code)
    let pushed = e.pushedHeader(s)
    cut = pushed.find('\1')
    if cut >= 0: code = pushed[cut .. ^1]
  elif cut >= 0:
    code = h[cut .. ^1]
    h = h[0 ..< cut]
  if h.strip.startsWith("#include"):
    # (C's own lines, as Nim takes a header too: each of them)
    for line in h.splitLines:
      let inc = line.strip
      if inc.startsWith("#include"):
        let name = inc["#include".len .. ^1].strip
        if name notin e.headers: e.headers.add name
  elif h.len > 0 and h != "*":
    let inc = if h[0] in {'"', '<'}: h else: "\"" & h & "\""
    if inc notin e.headers: e.headers.add inc
  if code.len > 1 and code notin e.headers: e.headers.add code

proc fnRaises(t: PType): bool =
  ## Whether a call through the C function pointer type `t` may raise: one
  ## of Nim's own calling convention (no C's, a callback's), unless it says
  ## `{.raises: [].}`. Its function says so as a proc of the module does:
  ## by an `int` where it gives nothing.
  if t == nil: return false
  let t = t.skipTypes(abstractInst + {tyAlias})
  if t.kind != tyProc or t.callConv != ccNimCall: return false
  if t.n != nil and t.n.len > 0 and t.n[0].kind == nkEffectList and t.n[0].len > 0:
    let r = t.n[0][0]   # (the exceptions it lists)
    if r != nil and r.kind != nkEmpty and r.len == 0: return false
  true

proc isImported(t: PType): bool =
  ## A C struct that a header declares.
  let t = t.skipTypes(abstractVar + {tyGenericInst, tyAlias})
  t.sym != nil and sfImportc in t.sym.flags

proc memberName(t: PType; f: PSym): string =
  ## A field's C name, in the struct `t` (a tuple's, a header's or ours).
  let t = t.skipTypes(abstractVar + {tyGenericInst, tyAlias, tyPtr, tyRef})
  if t.kind == tyTuple: "f" & $f.position
  elif t.isImported:
    if sfImportc in f.flags and f.loc.snippet.len > 0: f.loc.snippet
    else: f.name.s
  else: fieldName(f)

proc cType(e: var Emitter; t: PType; n: PNode = nil): string

proc isNimException(t: PType): bool
proc isPy(t: PType): bool
proc fromSystem(s: PSym): bool
proc isByteArray(t: PType): bool
proc byteArrayOf(n: PNode): PNode
proc isNStr(t: PType): bool
proc isCSeq(t: PType): bool
proc holdsObjs(t: PType): bool
proc itemDecl(e: var Emitter; t: PType; name: string; n: PNode): string =
  ## A tuple's or an object's item: a Nim string in one is Nim's, its own.
  e.decl(t, name, n)

proc tupleName(e: var Emitter; t: PType; n: PNode): string =
  ## The C struct of a tuple type: one for each list of item types.
  proc seqKey(e: var Emitter; t: PType): string =
    # (a string and a seq are each a `__ntc_seq`, boxed unalike: a seq by
    # its items' C type, `seq[float]` and `seq[float64]` alike)
    if isNStr(t): "string"
    elif isCSeq(t): "seq[" & e.seqKey(t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyDistinct}).elementType) & "]"
    else: e.itemDecl(t, "", n).strip
  var items: seq[string]
  for it in t.kids:
    items.add e.itemDecl(it, "", n).strip
    if isCSeq(it): items[^1].add " " & e.seqKey(it)
  let key = items.join(", ")
  if key in e.tupleNames: return e.tupleNames[key]
  result = "__ntc_tuple" & $e.tupleNames.len & "_" & mangle(e.modName)
  e.tupleNames[key] = result
  var fields: seq[string]
  for i in 0 ..< t.kidsLen:
    fields.add "  " & e.itemDecl(t[i], "f" & $i, n) & ";"
  # (`()`: C has no struct of no member, as MSVC says, though GCC and Clang
  # let it be)
  if fields.len == 0: fields.add "  char __ntc_unused;"
  e.typeDefs.add "typedef struct " & result & " {\n" & fields.join("\n") &
    "\n} " & result & ";"

proc stubOf(file: string): string
proc mirrorGlobal(e: var Emitter; s: PSym; n: PNode)
proc moduleOf(s: PSym): PSym

proc isNewOSError(s: PSym): bool =
  ## Whether `s` is `newOSError` of Nim's `std/oserrors`, whose exception
  ## nimext makes as it is raised (see `raiseStmt`).
  s.kind in {skProc, skFunc} and s.name.s == "newOSError" and
    moduleOf(s) != nil and moduleOf(s).name.s == "oserrors"

proc osErrorMsgOf(s: PSym): PSym =
  ## `osErrorMsg`, which `newOSError` (`s`) calls.
  proc find(n: PNode): PSym =
    if n.kind == nkSym and n.sym.name.s == "osErrorMsg": return n.sym
    for i in 0 ..< n.safeLen:
      let r = find(n[i])
      if r != nil: return r
  find(s.ast[bodyPos])

proc moduleOf(s: PSym): PSym =
  result = s.owner
  while result != nil and result.kind != skModule: result = result.owner
proc nimSourced(e: Emitter; m: PSym): bool =
  ## Whether nimext compiles the module `m`'s procs from their Nim, as the
  ## module's own that uses them: one of `libModules` or `plainLibModules`,
  ## or a module that is neither of Nim's library nor one the checker
  ## wrote (Nim's compiler's, `import compiler/ast`, and what those import).
  if m.name.s in libModules or m.name.s in plainLibModules: return true
  let path = toFullPath(e.conf, m.info.fileIndex)
  "nimext-check-" notin path and e.conf.libpath.string.len > 0 and
    not path.startsWith(e.conf.libpath.string)

proc recFields(n: PNode; into: var seq[PSym]) =
  ## The fields of an object's record, in turn: a list's (and a list in
  ## it, of a `when`), and of a `case` what it is by, then each branch's.
  ## Every field has a place of its own in the struct, whatever the branch
  ## (no union, as Nim's C has: one that its branch does not have is as it
  ## began, empty, so the whole is copied, freed and visited as any other).
  if n == nil: return
  case n.kind
  of nkSym: into.add n.sym
  of nkRecList:
    for x in n: recFields(x, into)
  of nkRecCase:
    recFields(n[0], into)
    for i in 1 ..< n.len:
      if n[i].kind in {nkOfBranch, nkElse} and n[i].len > 0: recFields(n[i][^1], into)
  else: discard

proc recFields(n: PNode): seq[PSym] =
  recFields(n, result)

proc dropFieldChecks(n: PNode) =
  ## `n.sons`, of an object's `case`, read as a field: without Nim's check
  ## that its branch is the one (as a seq's item is read by no check).
  ## And `Node(kind: k)` without the fields of its branch that Nim gives
  ## it, each a `zeroDefault(T)`: they are not given, and so as they begin.
  if n == nil: return
  if n.kind == nkObjConstr:
    var i = 1
    while i < n.len:
      let f = n[i]
      if f.kind == nkExprColonExpr and f.len == 2 and f[1].kind in nkCallKinds and
          f[1].len > 0 and f[1][0].kind == nkSym and f[1][0].sym.magic == mZeroDefault:
        n.sons.delete(i)
      else: inc i
  for i in 0 ..< n.safeLen:
    while n[i] != nil and n[i].kind == nkCheckedFieldExpr and n[i].len > 0:
      n[i] = n[i][0]
    dropFieldChecks(n[i])

proc objChain(t: PType): seq[PType] =
  ## An object type and those it inherits from, the first of them first
  ## (`FileStreamObj`: `RootObj`, `StreamObj`, itself). Its struct has the
  ## fields of each in turn, so that one of a base's type reads its own
  ## where they are.
  var t = t
  while t != nil:
    t = t.skipTypes(abstractInst + {tyAlias, tyRef, tyPtr, tyOwned})
    if t.kind != tyObject: break
    result.insert(t, 0)
    t = t.baseClass

proc structName(e: var Emitter; t: PType; n: PNode): string =
  ## The C struct of an object, defined (after its fields' types) the first
  ## time it is asked for.
  if t.sym != nil and sfImportc in t.sym.flags:
    e.addHeader(t.sym)
    return t.sym.loc.snippet
  if t.sym != nil and e.pushedHeader(t.sym).len > 0:
    e.addHeader(t.sym)
    return t.sym.name.s   # (the header's, by its name)
  if t.sym != nil and stubOf(e.homeFile(t.sym)).len > 0:
    return t.sym.name.s   # (one of Cython's own modules': `Py_buffer`)
  let id = t.id
  if id in e.typeNames: return e.typeNames[id]
  # (one that inherits, `DateTime` of `RootObj`, `FileStreamObj` of
  # `StreamObj`: its bases' fields and its own; no type is asked of it as
  # it runs)
  # (by its own module's name: one that another module's procs take or
  # give is the same type there, by name too, as their signatures say)
  let home = if t.sym != nil: e.homeFile(t.sym) else: ""
  let lib = if t.sym != nil: moduleOf(t.sym) else: nil
  let owner = if home in e.run.modules: e.run.modules[home]
              elif lib != nil and e.nimSourced(lib): "std." & lib.name.s
                # (one of Nim's library's, which each module defines alike)
              else: e.modName
  let plain = "__ntc_t_" & mangle(owner) & "_" &
    mangle(if t.sym != nil: t.sym.name.s else: "anon" & $id)
  var name = plain
  if toSeq(e.typeNames.values).contains(name):
    name.add "_" & $id   # (another instance of a generic object)
  e.typeNames[id] = name
  # (its name first: a field may point at it, through a function's type)
  let at = e.typeDefs.len
  var fields: seq[string]
  for b in objChain(t):
    # (a list in a list, of a `when` in the object, `Option[T]`'s: its
    # fields; and those of each branch of a `case`, see `recFields`)
    for f in recFields(b.n):
      fields.add "  " & e.itemDecl(f.typ, fieldName(f), n) & ";"
  if fields.len == 0: fields.add "  char __ntc_empty;"
  # (an instance of a generic object that Nim made twice, `Option[int]` of
  # two procs: one struct, the first's)
  let shape = plain & "\n" & fields.join("\n")
  if t.sym != nil and shape in e.typeShapes:
    e.typeNames[id] = e.typeShapes[shape]
    return e.typeShapes[shape]
  e.typeShapes[shape] = name
  e.typeDefs.insert("typedef struct " & name & " " & name & ";", at)
  e.typeDefs.add "struct " & name & " {\n" & fields.join("\n") & "\n};"
  name

proc isPyClassOf(t: PType): bool =
  ## `PyClassOf[C]`: a class, as a value.
  let s = if t == nil: nil else: t.skipTypes({tyAlias, tyVar, tySink, tyLent})
  s != nil and s.kind == tyGenericInst and s.genericHead.sym != nil and
    s.genericHead.sym.name.s == "PyClassOf"

proc isPyItem(t: PType): bool
proc isPy(t: PType): bool =
  ## A Python object's type: a `str`, a `PyObject` or a class (or a class
  ## as a value); or the `varargs[PyObject]` of a `def` proc, Python's
  ## `*args`, a tuple.
  if t == nil: return false
  if isPyClassOf(t): return true
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind == tyVarargs: return isPy(s.elementType)
    # (`*args`, and a slice of it: Python's tuple; of Nim strings, Nim's)
  # (a seq is Nim's, of any items: of objects, a reference each; and an
  # openArray, a view of one's)
  # (a Nim closure is an object of the runtime's: see closures.nim)
  s.kind in {tyRef, tyNil} or s.kind == tyProc and s.callConv == ccClosure

proc isNStr(t: PType): bool =
  ## Nim's `string`: a `__ntc_seq` of its UTF-8 bytes (see runtime.h), a
  ## value, as a seq of C values is. (Python's `str` is `PyStr`.)
  t != nil and t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned,
    tyDistinct}).kind == tyString

proc isPyItem(t: PType): bool =
  ## Whether a tuple or Python's container holds an item of `t` as an
  ## object: one of Python's, and a Nim string too, Python's str of it
  ## (converted as it is read and stored). A `seq[string]` is Nim's.
  isPy(t) or isNStr(t)


proc isOutVar(t: PType): bool =
  ## A `var` parameter of a Python type (of a module's proc): the caller's
  ## variable, a `PyObject **`, which owns its reference.
  t != nil and t.kind == tyVar and isPy(t.elementType)

const arrayItemsMax = 64
  ## The most items an array that holds objects may have: each is a path
  ## of its own (see `pyItemTypes`), copied and released one by one.

proc foreignStruct(e: var Emitter; t: PType): bool =
  ## Whether an object type is C's struct, not ours: a header's, or one of
  ## Cython's own modules' (`Py_buffer`, whose object its owner manages).
  t.sym != nil and (sfImportc in t.sym.flags or e.pushedHeader(t.sym).len > 0 or
    stubOf(e.homeFile(t.sym)).len > 0)

proc pyItemTypes(e: var Emitter; t: PType; at = ""): seq[(string, PType)] =
  ## The objects and the seqs of C values of a C tuple, object or array of
  ## type `t`, by their paths in it (`.f0`, `.f1.f0`, `.name`, `[1].f0`),
  ## with their types. A variable that holds one owns them; one that an expression gives (a
  ## call's, an object's converted) is held until the statement ends; a
  ## literal lends its items.
  if t == nil or isPy(t): return
  let tt = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  proc add(e: var Emitter; r: var seq[(string, PType)]; p: string; it: PType) =
    if isPyItem(it) or isCSeq(it): r.add (p, it)
    else: r.add e.pyItemTypes(it, p)
  case tt.kind
  of tyTuple:
    for i in 0 ..< tt.kidsLen: e.add(result, at & ".f" & $i, tt[i])
  of tyObject:
    if e.foreignStruct(tt) or e.run.classByObj.hasKey(tt.id) or isNimException(tt):
      return
    # (an object's, ours, by its fields and its bases': as a tuple's, its own)
    for b in objChain(tt):
      for f in recFields(b.n): e.add(result, at & "." & fieldName(f), f.typ)
  of tyArray:
    let each = e.pyItemTypes(tt.elementType)
    if each.len == 0 and not isPyItem(tt.elementType) and not isCSeq(tt.elementType):
      return
    # (more than `arrayItemsMax` is an error: see `decl`)
    for i in 0 ..< min(lengthOrd(nil, tt).toInt, arrayItemsMax):
      e.add(result, at & "[" & $i & "]", tt.elementType)
  else: discard

proc isSeqItem(p: string; t: PType): bool =
  ## Whether an item `pyItemTypes` gives, at the path `p`, is a seq of C
  ## values (a Nim string too: a tuple's, an object's and an array's are
  ## Nim's own, as a seq's are).
  isCSeq(t)

proc pyItems(e: var Emitter; t: PType; at = ""): seq[string] =
  ## The paths of `pyItemTypes`' objects.
  for (p, it) in e.pyItemTypes(t, at):
    if not isSeqItem(p, it): result.add p

proc seqItems(e: var Emitter; t: PType): seq[(string, PType)] =
  ## The paths of `pyItemTypes`' seqs, and their types.
  for (p, it) in e.pyItemTypes(t):
    if isSeqItem(p, it): result.add (p, it)

proc ownsItems(e: var Emitter; t: PType): bool =
  ## Whether a tuple, an object or an array holds objects or seqs of its
  ## own, which a variable of it owns (see `pyItemTypes`).
  e.pyItemTypes(t).len > 0

proc isCSeq(t: PType): bool =
  ## Whether `t` is Nim's `seq` of C values (past `var`): a `__ntc_seq`.
  if t == nil or isPy(t): return false
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyDistinct})
  # (not `@[]`'s, of no items yet, which prelude.nim makes a list)
  s.kind == tyString or s.kind == tySequence and s.elementType.kind != tyEmpty

var unlented: HashSet[int]   ## procs whose `lent T` result is a `T`: see `unlent`

proc unlent(s: PSym) =
  ## A proc of Nim's library that gives a `lent T`, no seq and no object of
  ## Python's, gives a `T` here: what it lends may be a parameter's, which
  ## C passes by value, and no address of that outlives the call.
  let rt = s.typ.returnType
  if rt == nil or rt.kind != tyLent or isCSeq(rt) or isPy(rt.elementType): return
  unlented.incl s.id
  s.typ.setReturnType rt.elementType
  if s.ast != nil and s.ast.len > resultPos and s.ast[resultPos].kind == nkSym:
    s.ast[resultPos].sym.typ = rt.elementType

proc isLentSeq(t: PType): bool =
  ## A `lent` seq or string: Nim's view of one, a `__ntc_seq` that borrows
  ## its items (a proc's result that is a parameter's, or a field's).
  t != nil and t.kind == tyLent and isCSeq(t)

proc seqItem(t: PType): PType =
  t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyDistinct}).elementType

proc isOpenArray(t: PType): bool =
  ## Whether `t` is Nim's `openArray` (or `varargs`) of C values, or a `var`
  ## one: a `__ntc_oa_*` (see `oaName`). (One of Python objects is `isPy`.)
  if t == nil or isPy(t): return false
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent})
  s.kind in {tyOpenArray, tyVarargs} and s.elementType.kind != tyEmpty

proc isClass(t: PType): bool =
  ## A class of the program's (`ref object`), whose procs are its methods,
  ## not one of Python's that prelude.nim declares.
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent, tyOwned})
  if s.kind != tyRef: return false
  var o = s.elementType
  if o != nil: o = o.skipTypes({tyGenericInst, tyAlias})
  let sym = if s.sym != nil: s.sym elif o != nil: o.sym else: nil
  if sym == nil: return false
  var m = sym.owner
  while m != nil and m.kind != skModule: m = m.owner
  m != nil and m.name.s notin ["prelude", "pytypes"]   # (prelude.nim's own types)

proc isMarker(t: PType): bool =
  ## `KwOnly` and `PosOnly`, which mark where a `def` proc's parameters
  ## are taken by keyword only, or by position only: they are no C.
  # (and a `static[T]` parameter of a generic proc's instance, a value of
  # the compiler's: what the body makes of it is constants)
  t.kind in {tyStatic, tyTypeDesc} or
    t.skipTypes({tyGenericInst, tyAlias}).kind == tyObject and
    typeToString(t) in ["KwOnly", "PosOnly"]

const builtinNames = {"PyStr": "str", "PyList": "list", "PyListOf": "list", "PyDict": "dict",
  "PyDictOf": "dict", "PyKwargs": "dict", "PyTuple": "tuple",
  "PyTupleOf": "tuple", "PySet": "set", "PySetOf": "set",
  "PyBytes": "bytes"}.toTable
const builtinTypes = {"str": "PyUnicode_Type", "list": "PyList_Type",
  "dict": "PyDict_Type", "tuple": "PyTuple_Type", "set": "PySet_Type",
  "bytes": "PyBytes_Type"}.toTable

proc builtinOf(t: PType): string =
  ## The builtin type a Python object of `t` is (as Cython checks it: "" for
  ## any object).
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent})
  if s.kind == tyVarargs: return "tuple"
  var name = typeToString(t.skipTypes({tyVar, tyLent, tySink}))
  name = name.split('[')[0]
  result = builtinNames.getOrDefault(name, "")
  if result.len == 0 and s.kind == tyRef and s.elementType != nil and
      s.elementType.sym != nil and s.elementType.sym.name.s == "PyStr:ObjectType":
    result = "str"   # (`PyStr` by another name, as the checker gives a branch's type)

proc typeObj(b: string): string = "(PyObject *)&" & builtinTypes[b]

proc strAsPy(t: PType): string =
  ## The builtin that an object of `t` is, a Nim string's its str's.
  if isNStr(t): "str" else: builtinOf(t)

const pyExceptions = ["BaseException", "Exception", "ArithmeticError",
  "AssertionError", "AttributeError", "BufferError", "EOFError",
  "FloatingPointError", "GeneratorExit", "ImportError", "IndexError",
  "KeyError", "KeyboardInterrupt", "LookupError", "MemoryError",
  "ModuleNotFoundError", "NameError", "NotImplementedError", "OSError",
  "OverflowError", "RecursionError", "ReferenceError", "RuntimeError",
  "StopAsyncIteration", "StopIteration", "SystemError", "SystemExit",
  "TypeError", "UnicodeDecodeError", "UnicodeEncodeError", "UnicodeError",
  "ValueError", "ZeroDivisionError", "IOError", "BlockingIOError",
  "ChildProcessError", "ConnectionError", "BrokenPipeError",
  "ConnectionAbortedError", "ConnectionRefusedError",
  "ConnectionResetError", "FileExistsError", "FileNotFoundError",
  "InterruptedError", "IsADirectoryError", "NotADirectoryError",
  "PermissionError", "ProcessLookupError", "TimeoutError", "Warning",
  "UserWarning", "DeprecationWarning", "PendingDeprecationWarning",
  "RuntimeWarning", "SyntaxWarning", "FutureWarning", "ImportWarning",
  "UnicodeWarning", "BytesWarning", "ResourceWarning"]

const classValues = {"PyObject": "PyBaseObject_Type", "PyInt": "PyLong_Type",
  "PyBool": "PyBool_Type", "PyFloat": "PyFloat_Type",
  "PyStr": "PyUnicode_Type", "PyByteArray": "PyByteArray_Type",
  "PyFrozenSet": "PyFrozenSet_Type", "PyComplex": "PyComplex_Type",
  "PySlice": "PySlice_Type", "PyRange": "PyRange_Type"}.toTable
  ## Python's classes that are values (`isinstance(x, int)`), not types
  ## checked exactly (see `builtinOf`)

proc oaName(e: var Emitter; t: PType; n: PNode): string
proc seqOfArrays(e: var Emitter; t: PType; n: PNode) =
  ## A seq of arrays is an error: C can't assign an array, as a seq's item
  ## would be (its `add`, its literal, its copy, each read).
  if isCSeq(t) and not isNStr(t) and
      seqItem(t).skipTypes({tyGenericInst, tyAlias, tyDistinct}).kind == tyArray:
    e.fail(n, "a seq of arrays is not done yet")

proc cType(e: var Emitter; t: PType; n: PNode = nil): string =
  ## The C type of `t` (an array's is its item's: see `decl`).
  if t == nil: return "void"
  if isPy(t):
    let g = t.skipTypes({tyVar, tyLent, tySink, tyAlias})
    if g.kind == tyGenericInst and g.genericHead != nil and g.genericHead.sym != nil and
        g.genericHead.sym.name.s in ["PyListOf", "PyTupleOf"] and g.kidsLen > 1 and
        not isPy(g[1]):
      # (prelude.nim can't say so of the type: a class declared after it is not
      # one yet where Nim would check)
      e.fail(n, "`" & typeToString(g) & "`: a `" & g.genericHead.sym.name.s &
        "[T]` holds Python objects or classes only")
    return "PyObject *"
  if isOpenArray(t): return e.oaName(t, n)   # (a `var` one too: see `oaOf`)
  if t.sym != nil and t.sym.name.s in cNames and
      t.kind notin {tyGenericInst, tyGenericBody}:
    return cNames[t.sym.name.s]
  case t.kind
  of tyVoid: "void"
  of tyGenericInst:
    let head = t.genericHead
    if head != nil and head.sym != nil and head.sym.name.s in ["Const", "Cconst"]:
      "const " & e.cType(t.skipModifier, n)
    else: e.cType(t.skipModifier, n)
  of tyAlias, tySink, tyDistinct, tyTypeDesc: e.cType(t.skipModifier, n)
  of tyPtr, tyVar, tyLent:
    if t.kind == tyLent and isCSeq(t): return "__ntc_seq"   # (see `isLentSeq`)
    let item = t.elementType
    if item.skipTypes({tyGenericInst, tyAlias}).kind == tyUncheckedArray:
      e.cType(item.skipTypes({tyGenericInst, tyAlias}).elementType, n) & " *"
    else: e.cType(item, n) & " *"
  of tyPointer: "void *"
  of tyCstring: "char *"
  of tyBool: "bool"
  of tyChar: "char"
  of tyInt: "Py_ssize_t"
  of tyInt8: "int8_t"
  of tyInt16: "int16_t"
  of tyInt32: "int32_t"
  of tyInt64: "int64_t"
  of tyUInt: "size_t"
  of tyUInt8: "uint8_t"
  of tyUInt16: "uint16_t"
  of tyUInt32: "uint32_t"
  of tyUInt64: "uint64_t"
  of tyFloat, tyFloat64: "double"
  of tyFloat32: "float"
  of tyArray, tyUncheckedArray: e.cType(t.elementType, n)
  of tyRange: e.cType(t.elementType, n)
  of tyEnum:
    if t.sym != nil and sfImportc in t.sym.flags:
      e.addHeader(t.sym)
      return t.sym.loc.snippet   # (C's own: `enum AVPixelFormat`)
    # (as Nim's C has them: the size Nim gives the enum)
    let signed = firstOrd(e.conf, t) < Zero
    let size = getSize(e.conf, t)
    (if signed: "int" else: "uint") & $(size * 8) & "_t"
  of tyObject: e.structName(t, n)
  of tyTuple: e.tupleName(t, n)
  of tySequence, tyString:
    e.seqOfArrays(t, n)
    "__ntc_seq"   # (of C values: see runtime.h)
  of tyProc:
    if t.callConv == ccClosure: return "PyObject *"
    # (a C function's pointer: a typedef of its signature, made once)
    var params: seq[string]
    for i in 1 ..< t.len: params.add e.cType(t[i], n)
    let sig = (if fnRaises(t) and (t.returnType == nil or t.returnType.kind == tyVoid): "int"
               else: e.cType(t.returnType, n)) &
      " (*@)(" &
      (if params.len == 0: "void" else: params.join(", ")) & ")"
    if sig notin e.fnTypes:
      let name = "__ntc_fn" & $(e.fnTypes.len + 1) & "_" & mangle(e.modName)
      e.fnTypes[sig] = name
      e.typeDefs.add "typedef " & sig.replace("@", name) & ";"
    e.fnTypes[sig]
  of tySet:
    # (as Nim's C has a small set: its bits, the first of the first value;
    # a bigger one, a `set[char]`, its bytes, in a struct, a value)
    let size = getSize(e.conf, t)
    if size notin [1'i64, 2, 4, 8]:
      let name = "__ntc_set" & $size
      let def = "typedef struct { uint8_t b[" & $size & "]; } " & name & ";"
      if def notin e.typeDefs: e.typeDefs.add def
      return name
    "uint" & $(size * 8) & "_t"
  else: e.fail(n, "no C type yet for `" & typeToString(t) & "` (" & $t.kind & ")")

proc noAlias(s: PSym; d, name: string): string =
  ## `d`, the C declaration of `s` named `name` (or of no name), as
  ## `{.noalias.}` makes it: C's `restrict` pointer (`T *__restrict p`), as
  ## Nim's C has it. One that is not a pointer is as it is.
  let ty = d[0 ..< d.len - name.len].strip(leading = false)
  if sfNoalias notin s.flags or not d.endsWith(name) or not ty.endsWith("*"): d
  else: ty & "__restrict" & (if name.len > 0: " " & name else: "")

proc enumValue(e: var Emitter; t: PType; position: int; n: PNode): string
proc cEnumLen(e: var Emitter; a: PType; n: PNode): string =
  ## The length of an array sized by a member of C's enum, `array[X_NB, T]`:
  ## C's name of it, whose value Nim does not know; or "" of any other.
  ## (One indexed by all of C's enum is an error: its values are C's too.)
  let idx = a.indexType.skipTypes({tyGenericInst, tyAlias})
  proc cEnum(e: var Emitter; t: PType): bool =
    let t = t.skipTypes({tyGenericInst, tyAlias, tyDistinct})
    t.kind == tyEnum and t.sym != nil and
      (sfImportc in t.sym.flags or e.pushedHeader(t.sym).len > 0)
  if e.cEnum(idx):
    e.fail(n, "an array indexed by C's enum `" & typeToString(idx) & "` is not " &
      "done yet: its values are C's, not Nim's; size it by its last member")
  if idx.kind != tyRange or not e.cEnum(idx.elementType): return ""
  if firstOrd(e.conf, idx) != Zero: e.fail(n, "an array of C's enum's range")
  let last = toInt64(lastOrd(e.conf, idx)).int
  result = e.enumValue(idx.elementType, last + 1, n)
  if result == $(last + 1): e.fail(n, "an array sized by no member of C's enum")

proc arrayLen(e: var Emitter; a: PType; n: PNode): int64 =
  ## An array's length, as a number: not one that C's enum sizes (see
  ## `cEnumLen`), whose length only C knows.
  if e.cEnumLen(a, n).len > 0:
    e.fail(n, "reading all the items of an array sized by a member of C's enum (a " &
      "`for`, `@`, Python's list) is not done yet: its length is C's, not Nim's")
  toInt64(lengthOrd(e.conf, a))

proc decl(e: var Emitter; t: PType; name: string; n: PNode = nil): string =
  ## `t name`, as C declares it (`uint8_t four[4]`).
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink})
  if s.kind == tyArray:
    let ce = e.cEnumLen(s, n)
    if ce.len > 0: return e.decl(s.elementType, name & "[" & ce & "]", n)
    let len = toInt64(lengthOrd(e.conf, s))
    if len > arrayItemsMax and e.ownsItems(s):
      e.fail(n, "an array of more than " & $arrayItemsMax &
        " items that hold Python objects or seqs is not done yet")
    e.decl(s.elementType, name & "[" & $len & "]", n)
  elif s.kind in {tyPtr, tyVar} and s.elementType.skipTypes({tyGenericInst,
      tyAlias}).kind == tyArray:
    # (a pointer to an array, or a `var` one: C's `T (*p)[n]`)
    let a = s.elementType.skipTypes({tyGenericInst, tyAlias})
    e.decl(a.elementType, "(*" & name & ")[" &
      $toInt64(lengthOrd(e.conf, a)) & "]", n)
  else:
    let c = e.cType(t, n)
    if c.endsWith("*"): c & name else: c & " " & name

proc oaName(e: var Emitter; t: PType; n: PNode): string =
  ## The C struct of an openArray of `t`'s items, as Nim passes one: a
  ## pointer to the first, and their number. One for each item type, of a
  ## name that another module's is the same as (its procs' signatures
  ## match).
  let item = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent}).elementType
  let key = e.decl(item, "", n).strip
  result = "__ntc_oa_" & mangle(key)
  if key in e.oaNames: return
  e.oaNames.incl key
  let p = if item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray: e.decl(item, "(*p)", n)
          else: e.decl(item, "*p", n)
  e.typeDefs.add "typedef struct " & result & " {\n  " & p & ";\n  Py_ssize_t len;\n} " &
    result & ";"

proc isVoid(t: PType): bool = t == nil or t.kind == tyVoid

proc cIntLit(v: int64): string =
  ## C's literal of `v`. (`-2147483648` is `-` of a number too big for a
  ## 32-bit `long`, as MSVC's is: unsigned there, of which it warns.)
  if v == low(int64): "(-9223372036854775807LL - 1)"
  elif v > int32.high or v <= int32.low: $v & "LL"
  else: $v

proc konst(e: var Emitter; kind: char; s: string): string =
  ## The C variable of a constant made when the module starts (see
  ## `__ntc_make_consts`): 'n' an interned name, 's' a str.
  let key = kind & s
  if key in e.consts: return e.consts[key]
  result =
    if kind == 'n' and s.len < 60 and s.allCharsInSet({'a'..'z', 'A'..'Z',
        '0'..'9', '_'}): "__ntc_n_" & s
    else: "__ntc_k" & $e.consts.len
  e.consts[key] = result
  e.constDefs.add "{&" & result & ", '" & kind & "', " & cstr(s) & ", " &
    $s.len & "},"

proc constTuple(e: var Emitter; n: PNode): string =
  ## `("a", 1)`, of literals (`nil` an object's None): a tuple made once,
  ## as the module starts (and as Cython makes one); else "".
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and n.len == 2: n = n[1]
  if n.kind notin {nkTupleConstr, nkPar} or n.len == 0: return ""
  var items: seq[string]
  for it0 in n:
    var it = if it0.kind == nkExprColonExpr: it0[1] else: it0
    while it.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and it.len == 2: it = it[1]
    case it.kind
    of nkStrLit .. nkTripleStrLit:
      if it.typ == nil or it.typ.skipTypes(abstractRange).kind notin {tyString, tyObject, tyRef}:
        return ""
      if it.typ.skipTypes(abstractRange).kind == tyString or builtinOf(it.typ) == "str":
        items.add e.konst('s', it.strVal)
      else: return ""
    of nkIntLit .. nkInt64Lit:
      if it.typ == nil or it.typ.skipTypes(abstractRange).kind notin {tyInt .. tyInt64}:
        return ""
      items.add e.konst('i', $it.intVal)
    of nkTupleConstr, nkPar:
      let inner = e.constTuple(it)
      if inner.len == 0: return ""
      items.add inner
    of nkNilLit:
      # (`nil` of an object: None, which `__ntc_start` reads first)
      if it0.typ == nil or not (isPy(it0.typ) or it0.kind == nkExprColonExpr and
          isPy(it0[1].typ)):
        return ""
      items.add "__ntc_none"
    else: return ""
  let key = 'T' & items.join(",")
  if key in e.consts: return e.consts[key]
  result = "__ntc_k" & $e.consts.len
  e.consts[key] = result
  var ptrs: seq[string]
  for x in items: ptrs.add "&" & x
  e.constDefs.add "{&" & result & ", 'T', (const char *)(PyObject **[]){" &
    ptrs.join(", ") & "}, " & $items.len & "},"

proc constSet(e: var Emitter; n: PNode): string =
  ## `{"a", "b"}` of str or int literals, where `x in` it asks: a frozenset
  ## made once, as the module starts (as Cython makes one), whose members
  ## are the same; else "".
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
      n.len == 2: n = n[1]
  if n.kind notin nkCallKinds or n.len != 3 or n[0].kind != nkSym or
      n[0].sym.name.s != "pyLit" or builtinOf(n.typ) != "set":
    return ""
  var b = n[2]
  while b.kind in {nkHiddenStdConv, nkHiddenSubConv} and b.len == 2: b = b[1]
  if b.kind != nkBracket or b.len == 0: return ""
  var items: seq[string]
  for it0 in b:
    var it = it0
    while it.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
        it.len == 2: it = it[1]
    if it.kind in nkCallKinds and it.len == 2 and it[0].kind == nkSym and
        it[0].sym.name.s in ["pyArg", "toPy"]:
      it = it[1]
      while it.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and it.len == 2: it = it[1]
    case it.kind
    of nkStrLit .. nkTripleStrLit:
      if it.typ == nil or not (it.typ.skipTypes(abstractRange).kind == tyString or
          builtinOf(it.typ) == "str"):
        return ""
      items.add e.konst('s', it.strVal)
    of nkIntLit .. nkInt64Lit:
      if it.typ == nil or it.typ.skipTypes(abstractRange).kind notin {tyInt .. tyInt64}:
        return ""
      items.add e.konst('i', $it.intVal)
    else: return ""
  let key = 'F' & items.join(",")
  if key in e.consts: return e.consts[key]
  result = "__ntc_k" & $e.consts.len
  e.consts[key] = result
  var ptrs: seq[string]
  for x in items: ptrs.add "&" & x
  e.constDefs.add "{&" & result & ", 'F', (const char *)(PyObject **[]){" &
    ptrs.join(", ") & "}, " & $items.len & "},"

# ---------------------------------------------------------------------------
# names

proc typeTag(conf: ConfigRef; t: PType): string =
  ## A short C identifier of a type argument (`u16`, `pu8`, `a4_f64`, an
  ## object's name), which names an instance of a generic proc.
  if t == nil: return "v"
  if t.kind == tyStatic and t.n != nil:
    return "s" & mangle(renderTree(t.n)).replace("_2D", "m")
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink, tyTypeDesc, tyOwned})
  case s.kind
  of tyBool: "b"
  of tyChar: "c"
  of tyInt: "int"
  of tyInt8 .. tyInt64: "i" & $(8 shl (s.kind.ord - tyInt8.ord))
  of tyUInt: "uint"
  of tyUInt8 .. tyUInt64: "u" & $(8 shl (s.kind.ord - tyUInt8.ord))
  of tyFloat, tyFloat64: "f64"
  of tyFloat32: "f32"
  of tyPointer: "pv"
  of tyCstring: "cs"
  of tyPtr: "p" & typeTag(conf, s.elementType)
  of tyVar: "v" & typeTag(conf, s.elementType)
  of tyUncheckedArray: "ua" & typeTag(conf, s.elementType)
  of tyArray: "a" & $toInt64(lengthOrd(conf, s)) & "_" & typeTag(conf, s.elementType)
  of tyRange:
    if s.n != nil and s.n.len == 2 and s.n[0].kind in nkIntLit .. nkUInt64Lit and
        s.n[1].kind in nkIntLit .. nkUInt64Lit:
      ("r" & $s.n[0].intVal & "_" & $s.n[1].intVal).replace("-", "m")
    else: typeTag(conf, s.elementType)
  of tyTuple:
    var items: seq[string]
    for i in 0 ..< s.kidsLen: items.add typeTag(conf, s[i])
    "t" & $items.len & "_" & items.join("_")
  else:
    if s.sym != nil: mangle(s.sym.name.s) else: mangle(typeToString(s))

proc isArrayResult(t: PType): bool =
  ## Whether a proc's result of `t` is an array: C returns it in a struct
  ## of it (see `arrayRet`).
  t != nil and t.skipTypes({tyGenericInst, tyAlias, tyDistinct}).kind == tyArray

proc arrayRet(e: var Emitter; t: PType; n: PNode): string =
  ## The struct a proc's array result of type `t` is returned in, its one
  ## member `a` (C returns no array): one of each C type of array.
  let d = e.decl(t, "a", n).strip
  # (named by its items' type and its lengths: `__ntc_ret_double_3`)
  result = "__ntc_ret_" & mangle(d.replace(" a[", "_").replace("][", "_").replace("]", ""))
  if "ret " & result notin e.helpers:
    e.helpers.incl "ret " & result
    e.typeDefs.add "typedef struct " & result & " { " & d & "; } " & result & ";"

proc retExpr(e: var Emitter; t: PType; r: string; n: PNode): string =
  ## What a function returns of its result `r`: of an array, the struct of
  ## it (whose type C lets read the array's items, its member's).
  if isArrayResult(t): "(*(" & e.arrayRet(t, n) & " *)" & r & ")" else: r

proc signature(e: var Emitter; s: PSym; name: string; names = true): string
proc procName(e: var Emitter; s: PSym): string =
  if sfImportc in s.flags:
    e.addHeader(s)   # (C's, which its header declares)
    if s.annex != nil and s.annex.kind == libDynamic:
      # (a `dynlib` one, which no header of Nim's declares: called as Nim
      # declares it, `var uint64` a `uint64_t *` where Windows' is a
      # `LARGE_INTEGER *`)
      let conv = if s.typ.callConv == ccStdCall: "__stdcall " else: ""
      return "((" & e.signature(s, "(" & conv & "*)", names = false) & ")" &
        s.loc.snippet & ")"
    return s.loc.snippet
  if s.id in e.procNames: return e.procNames[s.id]
  result = "__ntc_f_" & mangle(e.modName) & "_" & mangle(s.name.s)
  if s.id in e.instanceIds:
    # (an instance of a generic proc: its type arguments too)
    var args: seq[string]
    for t in e.run.instArgs.getOrDefault(s.id): args.add typeTag(e.conf, t)
    result.add "__" & args.join("_")
  var k = 1
  let base = result
  while result in e.procNameSet:
    inc k
    result = base & "_" & $k
  e.procNameSet.incl result
  e.procNames[s.id] = result

proc globalName(e: var Emitter; s: PSym): string =
  if sfImportc in s.flags:
    e.addHeader(s)   # (C's: its header's)
    return s.loc.snippet
  if e.pushedHeader(s).len > 0:
    e.addHeader(s)
    return s.name.s
  "__ntc_g_" & mangle(e.modName) & "_" & mangle(s.name.s)

proc tmp(e: var Emitter): string =
  inc e.fn.tmps
  "__ntc_t" & $e.fn.tmps

proc localName(e: var Emitter; s: PSym): string =
  let id = s.id
  if id in e.fn.names: return e.fn.names[id]
  result = "v_" & mangle(s.name.s)
  var k = 1
  let base = result
  while result in e.fn.used:
    inc k
    result = base & "_" & $k
  e.fn.used.incl result
  e.fn.names[id] = result

proc declName(d: string): string =
  ## The name that a C declaration declares (`int *v_x[3]` is `v_x`).
  var s = d
  let eq = s.find(" = ")
  if eq >= 0: s = s[0 ..< eq]
  s = s.strip(chars = {';', ' '})
  let br = s.find('[')
  if br >= 0: s = s[0 ..< br]
  if s.endsWith(")"): s = s[0 ..< ^1]   # (`T (*p)[n]`)
  var i = s.high
  while i >= 0 and s[i] in IdentChars: dec i
  s[i + 1 .. ^1]

proc hoist(e: var Emitter; decl, init: string): string =
  ## The C that declares a variable, with `init` ("{0}": zeroed). In a
  ## generator, where it outlives a `yield`, the frame has it, and this
  ## gives it its value.
  if not e.fn.gen:
    return decl & (if init.len > 0: " = " & init else: "") & ";"
  e.fn.decls.add decl & ";"
  let name = declName(decl)
  if init == "{0}": "memset(&" & name & ", 0, sizeof(" & name & "));"
  elif init.len > 0: name & " = " & init & ";"
  else: ";"

proc forInit(e: var Emitter; ctype: string; vars: openArray[(string, string)]): string =
  ## A `for`'s first part, which declares `vars` (the frame's, in a
  ## generator).
  var parts: seq[string]
  for (v, init) in vars:
    parts.add v & " = " & init
    if e.fn.gen: e.fn.decls.add ctype & " " & v & ";"
  (if e.fn.gen: "" else: ctype & " ") & parts.join(", ")

# ---------------------------------------------------------------------------
# expressions

proc ln(e: var Emitter; s: string) = e.fn.lines.add "  ".repeat(e.fn.ind) & s

# Objects. A Python object that an expression gives is a `PyObject *` that
# is good until its statement ends: a parameter's or a variable's (which
# hold their own references), or a temporary's, which the statement gives
# back (`push`, `pop`). What keeps one takes a reference of its own. Every
# object of the function is declared first, NULL, and released as it ends,
# so that an error may leave from anywhere.

proc goTo(e: Emitter; label: string): string =
  ## `goto label;`. To the function's end (`__ntc_Lerr`, `__ntc_Lend`) of a
  ## lean one, the statements' temporaries still held are released first:
  ## the end releases only its variables, and so the compiler need not
  ## keep each temporary's value for it at every place that leaves (a
  ## NULL written for each, before each jump).
  # (An error's way out releases them itself, once, at `__ntc_Lerr`: each
  # is NULL where it holds nothing. See `epilogue`.)
  if e.fn.lean and label == "__ntc_Lend":
    for sc in e.fn.scopes:
      for t in sc:
        if t in e.fn.stmtTemps: result.add "Py_CLEAR(" & t & "); "
  result.add "goto " & label & ";"

proc failGoto(e: Emitter; n: PNode): string =
  ## C that leaves for the place errors are handled: at `n`'s line, or at
  ## its statement's where `n` is of prelude.nim's templates (another file's).
  let line =
    if toFullPath(e.conf, n.info.fileIndex) in e.lines or e.fn.stmtLine == 0: e.srcLine(n.info)
    else: e.fn.stmtLine
  "{ __ntc_ln = " & $line & "; " & e.goTo(e.fn.errLabel) & " }"

proc chk(e: var Emitter; cond: string; n: PNode) =
  e.ln "if (__ntc_unlikely(" & cond & ")) " & e.failGoto(n)

proc objVar(e: var Emitter): string =
  ## A variable of the function that holds an object, released as it ends.
  inc e.fn.tmps
  result = "__ntc_o" & $e.fn.tmps
  e.fn.decls.add "PyObject *" & result & " = NULL;"
  e.fn.objVars.add result

proc cVar(e: var Emitter; ctype: string): string =
  ## A variable of the function, of a C type.
  inc e.fn.tmps
  result = "__ntc_c" & $e.fn.tmps
  e.fn.decls.add ctype & " " & result & ";"

proc hasCall(n: PNode): bool =
  ## Whether `n` calls a proc (not a magic of Nim's or a conversion).
  case n.kind
  of nkCallKinds:
    if n[0].kind != nkSym: return true   # (a proc as a value)
    if n[0].sym.kind != skType and n[0].sym.magic == mNone: return true
    for i in 1 ..< n.len:
      if hasCall(n[i]): return true
    false
  of nkCharLit .. nkNilLit, nkSym, nkType, nkEmpty: false
  else:
    for c in n:
      if hasCall(c): return true
    false

proc ordered(e: var Emitter; nodes: openArray[PNode]; codes: var seq[string];
             marks: openArray[int]) =
  ## Nim's order, left to right, of the parts of one C expression: `codes`
  ## of `nodes`, the statements of each made from `marks[i]` on. A part
  ## that calls a proc is held first, after its own statements, where a
  ## later part calls one too or has statements of its own: C leaves the
  ## order of an expression's parts to the compiler. (As Nim's C does.)
  var later = false
  for i in countdown(nodes.high, 0):
    let stop = if i < nodes.high: marks[i + 1] else: e.fn.lines.len
    let t = nodes[i].typ
    if later and hasCall(nodes[i]) and '(' in codes[i] and t != nil and
        t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
          {tyBool, tyChar, tyEnum, tyInt .. tyUInt64, tyFloat .. tyFloat128,
           tyPtr, tyPointer, tyCstring, tyRef} + (if isPy(t): {t.kind} else: {}):
      let v = e.cVar(e.cType(t, nodes[i]))
      e.fn.lines.insert("  ".repeat(e.fn.ind) & v & " = " & codes[i] & ";", stop)
      codes[i] = v
    if hasCall(nodes[i]) or stop > marks[i]: later = true

proc push(e: var Emitter) = e.fn.scopes.add @[]

proc pop(e: var Emitter) =
  ## The end of a statement: its temporaries' objects are given back.
  for t in e.fn.scopes.pop:
    e.ln "Py_CLEAR(" & t & ");"
    if '.' notin t: e.fn.freeObj.add t   # (not a tuple's item: see `tupleTmp`)

proc objTmp(e: var Emitter; code: string; n: PNode): string =
  ## A new reference that `code` gives (NULL when it raised), held until the
  ## statement ends.
  if e.fn.freeObj.len > 0: result = e.fn.freeObj.pop()
  else:
    result = e.objVar
    e.fn.stmtTemps.incl result
  e.ln result & " = " & code & ";"
  # (`True` or `False`, and a reference to an object there is: never NULL)
  if not (code.startsWith("PyBool_FromLong(") or code.startsWith("Py_NewRef(")):
    e.chk("!" & result, n)
  e.fn.scopes[^1].add result
  for t in e.fn.touched.mitems: t.add result

proc setNew(e: var Emitter; made, into: string; i: int; v: string) =
  ## `v`, an object, stored as item `i` of the tuple or list `into` that
  ## `made` ("PyTuple" or "PyList") has just made, of more items than `i`:
  ## a store that can't fail, as no one else has the container yet.
  e.ln made & "_SetItem(" & into & ", " & $i & ", Py_NewRef(" & v & "));"

proc heldTmp(e: var Emitter; r: string): string =
  ## `r`, a variable of the function that holds the expression's object,
  ## held as a temporary of the statement is: released as it ends, and so
  ## an assignment may take it over (see `assignInto`).
  e.fn.scopes[^1].add r
  for t in e.fn.touched.mitems: t.add r
  r

proc tupleTmp(e: var Emitter; t: PType; code: string; n: PNode): string =
  ## A tuple of objects that `code` gives, new references (a call's
  ## result): held until the statement ends, as `objTmp`'s object is.
  inc e.fn.tmps
  result = "__ntc_tt" & $e.fn.tmps
  e.fn.decls.add e.cType(t, n) & " " & result & " = {0};"
  for (p, _) in e.seqItems(t):
    # (its seqs: freed as the function ends; a loop's last ones first)
    e.fn.seqVars.add result & p
    if code.len > 0: e.ln "__ntc_seq_free(&" & result & p & ");"
  if code.len > 0: e.ln result & " = " & code & ";"
  for p in e.pyItems(t):
    e.fn.objVars.add result & p   # (and as the function ends, if it raised)
    e.fn.scopes[^1].add result & p
    for x in e.fn.touched.mitems: x.add result & p

proc tupleLocal(e: var Emitter; name: string; t: PType; n: PNode; owns = true) =
  ## A variable of a tuple of objects, declared first, zeroed: it owns them,
  ## and gives them back as the function ends (but the result, which its
  ## caller takes).
  if name & "#owned" in e.fn.seqDecl: return
  if name notin e.fn.seqDecl:
    e.fn.seqDecl.incl name
    e.fn.decls.add e.decl(t, name, n) & " = {0};"
  if owns:
    e.fn.seqDecl.incl name & "#owned"
    for p in e.pyItems(t): e.fn.objVars.add name & p
    for (p, _) in e.seqItems(t): e.fn.seqVars.add name & p

proc itemSize(e: var Emitter; t: PType; n: PNode): string
proc copyTuple(e: var Emitter; dst, src: string; t: PType; n: PNode) =
  ## `dst = src`, of a tuple, object or array that holds objects or seqs:
  ## `dst` takes references and copies of its own, then gives back its old
  ## ones. One the statement holds (see `tupleTmp`) is taken over instead.
  let ps = e.pyItems(t)
  let ss = e.seqItems(t)
  let arr = t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyArray
  var held = not arr and src.startsWith("__ntc_tt") and src != dst
  for p in ps:
    if e.fn.scopes[^1].find(src & p) < 0: held = false
  # (the new value, its seqs copied first: if that fails, `dst` is as it was)
  let tn = if arr: src else: "__ntc_tn"
  e.ln "{"
  if not arr: e.ln "  " & e.cType(t, n) & " __ntc_tn = " & src & ";"
  if ss.len > 0 and not held:
    e.ln "  __ntc_seq __ntc_ns[" & $ss.len & "];"
    e.ln "  memset(__ntc_ns, 0, sizeof(__ntc_ns));"
    for i, (p, it) in ss:
      e.chk("__ntc_seq_assign(&__ntc_ns[" & $i & "], " & src & p & ", " &
        e.itemSize(it, n) & ") < 0", n)
  if ps.len > 0: e.ln "  PyObject *__ntc_to[" & $ps.len & "] = {" & ps.mapIt(dst & it).join(", ") & "};"
  if ss.len > 0: e.ln "  __ntc_seq __ntc_ts[" & $ss.len & "] = {" & ss.mapIt(dst & it[0]).join(", ") & "};"
  if held:
    for p in ps:
      e.fn.scopes[^1].delete e.fn.scopes[^1].find(src & p)
      e.ln "  " & src & p & " = NULL;"
    for (p, _) in ss: e.ln "  " & src & p & " = (__ntc_seq){0};"
  else:
    for p in ps: e.ln "  Py_XINCREF(" & tn & p & ");"
  if arr: e.ln "  memmove(" & dst & ", " & src & ", sizeof(" & dst & "));"
  else: e.ln "  " & dst & " = __ntc_tn;"
  if not held:
    for i, (p, _) in ss: e.ln "  " & dst & p & " = __ntc_ns[" & $i & "];"
  for i in 0 ..< ps.len: e.ln "  Py_XDECREF(__ntc_to[" & $i & "]);"
  for i in 0 ..< ss.len: e.ln "  __ntc_seq_free(&__ntc_ts[" & $i & "]);"
  e.ln "}"

proc unboxTuple(e: var Emitter; t: PType; o, dst, fail: string; n: PNode): string
proc itemDefault(e: var Emitter; t: PType; n: PNode): string
proc clearTuple(e: var Emitter; dst: string; t: PType; n: PNode) =
  ## `dst`, a tuple, object or array of objects, made Nim's default: its
  ## C values zeroed, its objects as a variable's start (see
  ## `itemDefault`), its old ones given back.
  var its: seq[(string, PType)]
  for (p, it) in e.pyItemTypes(t):
    if not isSeqItem(p, it): its.add (p, it)
  let ss = e.seqItems(t)
  var defaults: seq[string]
  for (_, it) in its: defaults.add e.itemDefault(it, n)
  e.ln "{"
  if its.len > 0:
    e.ln "  PyObject *__ntc_to[" & $its.len & "] = {" & its.mapIt(dst & it[0]).join(", ") & "};"
  if ss.len > 0:
    e.ln "  __ntc_seq __ntc_ts[" & $ss.len & "] = {" & ss.mapIt(dst & it[0]).join(", ") & "};"
  e.ln "  memset(&" & dst & ", 0, sizeof(" & dst & "));"
  for i, (p, _) in its: e.ln "  " & dst & p & " = Py_NewRef(" & defaults[i] & ");"
  for i in 0 ..< its.len: e.ln "  Py_XDECREF(__ntc_to[" & $i & "]);"
  for i in 0 ..< ss.len: e.ln "  __ntc_seq_free(&__ntc_ts[" & $i & "]);"
  e.ln "}"

proc boxDefaults(e: var Emitter; o: string; item: PType; n: PNode) =
  ## The objects of a box of an `item` just made, zeroed: each as a
  ## variable's starts (a `ref` is None, which `x.f == nil` asks of it).
  let ict = e.cType(item, n)
  for (p, it) in e.pyItemTypes(item):
    if not isSeqItem(p, it):
      e.ln "(*__NTC_REF(" & ict & ", " & o & "))" & p & " = Py_NewRef(" &
        e.itemDefault(it, n) & ");"

proc capture(e: var Emitter; body: proc (e: var Emitter): string):
    (seq[string], string) =
  ## The C lines that working out a value takes, and the value, kept aside.
  let saved = e.fn.lines
  e.fn.lines = @[]
  let v = body(e)
  result = (e.fn.lines, v)
  e.fn.lines = saved

proc expr(e: var Emitter; n: PNode): string
proc exprRaw(e: var Emitter; n: PNode): string
proc closureValue(e: var Emitter; s: PSym; n: PNode): string
proc stmt(e: var Emitter; n: PNode)
proc seqVar(e: var Emitter): string
proc strLit(e: var Emitter; text: string): string
proc strOf(e: var Emitter; o: string; n: PNode): string
proc objMade(e: Emitter; n: PNode): bool
proc varArg(n: PNode; i: int): PNode
proc stored(e: var Emitter; value: PNode; dest: PType): string
proc assignInto(e: var Emitter; dst: string; t: PType; src: PNode)
proc tryStmt(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode) = nil)
proc finallyStmt(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode) = nil)
proc assignValue(e: var Emitter; dst: string; t: PType; src: PNode)

proc box(e: var Emitter; t: PType; c: string; n: PNode): string
proc setText(e: var Emitter; n: PNode): string
proc unbox(e: var Emitter; t: PType; o, dst, fail: string; n: PNode): string

proc packTuple(e: var Emitter; vals: seq[string]; n: PNode): string =
  ## A new tuple of the objects `vals`.
  result = e.objTmp("PyTuple_New(" & $vals.len & ")", n)
  for i, v in vals:
    if v in e.fn.scopes[^1] and vals.count(v) == 1:
      # (a temporary of the statement, which the tuple takes over, as
      # Cython's does: it is not wanted again)
      e.ln "PyTuple_SetItem(" & result & ", " & $i & ", " & v & "); " & v & " = NULL;"
    else:
      e.setNew("PyTuple", result, i, v)

proc indexKey(e: var Emitter; n: PNode): string

proc constItems(n: PNode): PNode =
  ## The literal of the constant array or seq that `n` reads (`primes`,
  ## through Nim's conversions), or `n` itself, a literal of C values (a
  ## `seq` Nim made at compile time, `sorted([3, 1, 2])`); else nil.
  var x = n
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenDeref} and
      x.len >= 1:
    x = x[^1]
  if x.kind == nkSym and x.sym.kind == skConst and x.sym.astdef != nil and
      not isPy(x.sym.typ):
    x = x.sym.astdef
    while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and x.len == 2: x = x[1]
  if x.kind == nkBracket and x.typ != nil and not isPy(x.typ) and
      x.typ.skipTypes({tyGenericInst, tyAlias}).kind in {tyArray, tySequence}:
    return x
  nil

proc arrayBounds(e: var Emitter; n: PNode): (int64, int64) =
  ## The first and last index of the array (or constant seq) `n` reads,
  ## through Nim's conversions to an `openArray`; (0, -2) if it is none.
  let items = constItems(n)
  var x = n
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenDeref} and
      x.len >= 1:
    x = x[^1]
  let t = if x.typ == nil: nil else: x.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
  if t != nil and t.kind == tyArray:
    discard e.arrayLen(t, n)   # (not one that C's enum sizes)
    return (toInt64(firstOrd(e.conf, t.indexType)), toInt64(lastOrd(e.conf, t.indexType)))
  if items != nil: return (0'i64, int64(items.len) - 1)
  (0'i64, -2'i64)

proc isBackwards(n: PNode): bool =
  n.typ != nil and typeToString(n.typ.skipTypes({tyAlias, tyGenericInst})) == "BackwardsIndex"

proc backwardsOf(n: PNode): PNode =
  ## `k` of `^k`.
  result = n
  while result.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and result.len == 2:
    result = result[1]
  if result.kind in nkCallKinds and result.len == 2 and isBackwards(result):
    result = result[1]

proc dotBefore(e: Emitter; n: PNode): bool
proc sliceKey(e: Emitter; key: PNode): PNode
proc nimSlice(e: var Emitter; key: PNode; len: string): (string, string)
proc obj(e: var Emitter; n: PNode): string
proc classObj(e: var Emitter; t: PType; n: PNode): string
proc localDefault(e: var Emitter; t: PType; n: PNode): string
proc setObj(e: var Emitter; dst, c: string)
proc branches(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode))
proc sourceName(e: Emitter; name: string): string

proc typeAttr(e: var Emitter; n: PNode): string =
  ## `np.uint8`, which Nim reads as a conversion of `np` to its `uint8`
  ## (by prelude.nim's converter): Python's attribute of the object, or "" of
  ## any other node.
  if n.kind notin {nkConv, nkHiddenCallConv} or n.len != 2 or n.typ == nil or
      isPy(n.typ) or n.typ.skipTypes(abstractRange).kind notin
        {tyInt .. tyInt64, tyUInt .. tyUInt64, tyFloat .. tyFloat64, tyBool, tyChar}:
    return ""
  var o = n[1]
  while o.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv} and o.len == 2:
    o = o[1]
  if not isPy(o.typ) or o.kind != nkSym: return ""
  # (the source at the node: `np.uint8`, the object's name, a `.` and the
  # attribute's)
  let info = n.info
  let path = toFullPath(e.conf, info.fileIndex)
  if path notin e.sources or info.line.int notin 1 .. e.sources[path].len: return ""
  let text = e.sources[path][info.line.int - 1]
  proc word(c: var int): string =
    while c < text.len and text[c] in IdentChars:
      result.add text[c]
      inc c
  var c = info.col.int
  if word(c) != e.sourceName(o.sym.name.s) or c >= text.len or text[c] != '.': return ""
  inc c
  let name = word(c)
  if name.len == 0: return ""   # (any of the type's names: `np.int32` is a `cint`)
  e.objTmp("PyObject_GetAttr(" & e.obj(o) & ", " & e.konst('n', name) & ")", n)

proc boxedAttr(e: var Emitter; n: PNode): string =
  ## `np.uint8` as an object, which Nim boxes as its number though it is
  ## none (see `typeAttr`), or "".
  var probe = n
  while true:
    let attr = e.typeAttr(probe)
    if attr.len > 0: return attr
    if probe.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} and
        probe.len == 2:
      probe = probe[1]
    elif probe.kind in nkCallKinds and probe.len == 2 and probe[0].kind == nkSym and
        probe[0].sym.kind == skConverter:
      probe = probe[1]
    elif probe.kind == nkStmtListExpr and probe.len > 0 and
        (block: (var bare = true; (for i in 0 ..< probe.len - 1:
          if probe[i].kind notin {nkEmpty, nkCommentStmt}: bare = false); bare)):
      probe = probe[^1]   # (a value with only comments before it)
    else: return ""

proc nilBranch(n: PNode): bool =
  ## Whether a branch of the `if` expression `n` is a `nil` Nim converts.
  for br in n:
    var v = br[^1]
    while v.kind == nkStmtListExpr and v.len > 0: v = v[^1]
    while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} and
        v.len == 2:
      v = v[1]
    if v.kind == nkNilLit: return true
  false

proc convWritten(e: Emitter; conv: PNode): bool =
  ## Whether the source writes the conversion of the object `conv` converts,
  ## `float(x)` or `int(a)`, which Nim's tree does not tell from its own.
  var x = conv[1]
  while true:   # (the expression's first token: `a` of `a div 7`)
    if x.kind in {nkHiddenSubConv, nkHiddenStdConv, nkHiddenCallConv} and x.len == 2: x = x[1]
    elif x.kind == nkInfix and x.len == 3: x = x[1]
    elif x.kind in {nkCall, nkCommand, nkDotExpr, nkBracketExpr, nkCallStrLit} and
        x.len > 0 and x[0].kind != nkSym:
      x = x[0]
    elif x.kind in {nkCall, nkCommand} and x.len > 1 and x[0].kind == nkSym and
        x[0].info.line == x[1].info.line and x[1].info.col < x[0].info.col:
      x = x[1]   # (a method call's object, `s.f()`, or an operator's left side)
    elif x.kind in {nkCall, nkCommand} and x.len > 0: x = x[0]
    else: break
  if e.fmtText.len > 0 or x.kind notin {nkSym, nkIdent}: return false
  let info = x.info
  let path = toFullPath(e.conf, info.fileIndex)
  let line = info.line.int
  if path notin e.sources or line notin 1 .. e.sources[path].len: return false
  let text = e.sources[path][line - 1]
  var c = min(info.col.int, text.len) - 1
  while c >= 0 and text[c] == ' ': dec c
  if c < 0 or text[c] != '(': return false
  dec c
  let stop = c
  while c >= 0 and text[c] in IdentChars: dec c
  text[c + 1 .. stop] in ["int", "float", "cint", "cdouble", "cfloat", "clong",
    "clonglong", "cuint", "culong", "float32", "float64", "int8", "int16",
    "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "csize_t"]

proc pyArith(e: Emitter; n: PNode): string =
  ## Python's operation (`PyNumber_Add`) for Nim's `a + b` of numbers where
  ## Nim converted an object to one: the translator's, Python's (which a
  ## big int does not overflow); else "". (Where the source converts each
  ## object, `float(x) * 0.5`, the translator's casts and C's operation.)
  if n.kind notin nkCallKinds or n.len != 3 or n[0].kind != nkSym: return ""
  let op = case n[0].sym.magic
    of mAddI, mAddF64: "PyNumber_Add"
    of mSubI, mSubF64: "PyNumber_Subtract"
    of mMulI, mMulF64: "PyNumber_Multiply"
    of mDivI: "PyNumber_FloorDivide"   # (`div`: the translator's `//`)
    of mModI: "PyNumber_Remainder"     # (`mod`: its `%`)
    of mDivF64: "PyNumber_TrueDivide"
    else: ""
  if op.len == 0: return ""
  var converted, written = 0
  for i in 1 .. 2:
    if n[i].kind == nkHiddenCallConv and n[i].len == 2 and isPy(n[i][1].typ):
      inc converted
      if e.convWritten(n[i]): inc written
  if converted > 0 and written < converted: op else: ""

proc isAsciiCase(s: PSym): bool
proc fromPrelude(s: PSym): bool

proc isPyModule*(s: PSym): bool =
  ## Whether `s` is a module's variable of `import py/m`, which the checker
  ## declares as `let m = pyImport("m")`.
  s.ast != nil and s.ast.kind == nkIdentDefs and s.kind == skLet and
    s.ast[^1].kind in nkCallKinds and s.ast[^1].len == 2 and
    s.ast[^1][0].kind == nkSym and s.ast[^1][0].sym.name.s == "pyImport" and
    fromPrelude(s.ast[^1][0].sym) and s.ast[^1][1].kind in {nkStrLit .. nkTripleStrLit}

proc ucs4(e: Emitter; x: PNode): bool =
  ## Whether `x`, a character, is a str's `Py_UCS4`: a variable that holds
  ## one, `s[i]` of a str, or strutils' `toUpperAscii` of one.
  if x.kind == nkSym: return x.sym.id in e.fn.ucs4
  if x.kind == nkBracketExpr:
    return x.len == 2 and isPy(x[0].typ) and builtinOf(x[0].typ) == "str"
  if x.kind in nkCallKinds and x.len == 3 and x[0].kind == nkSym and
      x[0].sym.name.s == "[]" and fromPrelude(x[0].sym) and builtinOf(x[1].typ) == "str" and
      x.typ != nil and x.typ.skipTypes(abstractRange).kind == tyChar:
    return true   # (prelude.nim's `s[i]` of a `PyStr`)
  x.kind in nkCallKinds and x.len == 2 and x[0].kind == nkSym and
    isAsciiCase(x[0].sym) and e.ucs4(x[1])

proc strChar(n: PNode): PNode =
  ## `s[i]` of a str or a Nim string (Python's str, as the translator
  ## writes one), where Nim boxes the character as an object: Python's
  ## str of one character, as `s[i]` is; else nil.
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and n.len == 2: n = n[1]
  if n.kind == nkHiddenCallConv and n.len == 2 and n[0].kind == nkSym and
      n[0].sym.name.s == "toPy" and fromPrelude(n[0].sym):
    n = n[1]   # (prelude.nim's `toPy` of a character)
  let src = if n.kind == nkBracketExpr and n.len == 2: n[0]
            elif n.kind in nkCallKinds and n.len == 3 and n[0].kind == nkSym and
                n[0].sym.name.s == "[]": n[1]   # (`s[^k]`, system's call)
            else: nil
  if src != nil and n.typ != nil and n.typ.skipTypes(abstractRange).kind == tyChar and
      (isPy(src.typ) and builtinOf(src.typ) == "str" or
       src.typ.skipTypes(abstractVarRange).kind == tyString):
    return n
  nil

proc itemIndex(e: var Emitter; n: PNode): string

proc strAt(e: var Emitter; src, key, n: PNode): string =
  ## `s[i]` of a str by a C index (`^k` from its end): the character, a
  ## `Py_UCS4`, as Cython reads it.
  let i = e.itemIndex(key)
  if i.len == 0: e.fail(n, "a str's character by no C index")
  let c = e.cVar("Py_UCS4")
  e.ln c & " = __ntc_str_at(" & e.obj(src) & ", " & i & ");"
  e.chk(c & " == (Py_UCS4)-1 && PyErr_Occurred()", n)
  c

proc obj(e: var Emitter; n: PNode): string =
  ## `n` as a Python object, a C value boxed. (An object that Nim converts
  ## to C for a parameter, wanted as an object, is the object: Python passes
  ## it as it is.)
  var n = n
  let attr = e.boxedAttr(n)
  if attr.len > 0: return attr
  if n.kind == nkSym and n.sym.id in e.fn.ucs4:
    # (a str's character, as an object: Cython's str of it)
    return e.objTmp("PyUnicode_FromOrdinal(" & e.localName(n.sym) & ")", n)
  let sc = strChar(n)
  if sc != nil:
    # (`s[i]` of a str, as an object: its str of the character, as Python's
    # and Cython's; of a Nim string, its byte's)
    let src = if sc.kind == nkBracketExpr: sc[0] else: sc[1]
    let c = e.expr(sc)
    return e.objTmp("PyUnicode_FromOrdinal(" & (if isPy(src.typ): c
      else: "(unsigned char)(" & c & ")") & ")", n)
  block:
    # (Python's `n + o`, wanted as an object, where Nim makes it a number
    # and that an object again: the object Python's `+` makes, as the
    # translator's, never a C number, which a big one would overflow)
    var a = n
    while true:
      if a.kind == nkHiddenCallConv and a.len == 2 and a[0].kind == nkSym and
          a[0].sym.name.s == "toPy" and fromPrelude(a[0].sym): a = a[1]
      elif a.kind == nkStmtListExpr and a.len > 0 and
          a.sons[0 ..< a.len - 1].allIt(it.kind == nkEmpty or
            it.kind == nkDiscardStmt and (it.len == 0 or it[0].kind in nkLiterals + {nkEmpty})):
        a = a[^1]
      else: break
    if e.pyArith(a).len > 0:
      return e.objTmp(e.pyArith(a) & "(" & e.obj(a[1]) & ", " & e.obj(a[2]) & ")", n)
  if n.kind == nkBracket and n.typ != nil and n.typ.skipTypes(abstractInst).kind == tyArray:
    var mixed = false
    for it in n:
      if it.kind in {nkHiddenStdConv, nkHiddenCallConv} and it.len == 2 and
          isPy(it[1].typ):
        mixed = true
    if mixed:
      # (`[n, o]` of a number and an object: the translator's list of them,
      # where Nim converts the object)
      var vals: seq[string]
      for it in n: vals.add e.obj(it)
      result = e.objTmp("PyList_New(" & $vals.len & ")", n)
      for i, v in vals:
        e.setNew("PyList", result, i, v)
      return
  while true:
    if n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} and
        n.len == 2 and isPyItem(n[1].typ):
      n = n[1]   # (and a Nim string's, which is its str here)
    elif n.kind in nkCallKinds and n.len == 2 and n[0].kind == nkSym and
        n[0].sym.kind == skConverter and isPyItem(n[1].typ):
      n = n[1]
    elif n.kind in nkCallKinds and n.len == 2 and n[0].kind == nkSym and
        n[0].sym.magic == mStrToStr:
      n = n[1]   # (`$s` of a string, or of a str: itself)
    else: break
  var lit = n
  while true:
    if isBackwards(lit): return e.indexKey(lit)   # (`^k`: `-k`)
    if lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2:
      lit = lit[1]
    elif lit.kind == nkStmtListExpr and lit.len > 0 and
        (block: (var empty = true; (for i in 0 ..< lit.len - 1:
          if lit[i].kind notin {nkEmpty, nkCommentStmt}: empty = false); empty)):
      lit = lit[^1]   # (a value with nothing before it)
    else: break
  if lit.kind in {nkStrLit .. nkTripleStrLit} and isNStr(lit.typ):
    return e.konst('s', lit.strVal)   # (a Nim string literal: its str, made once)
  if lit.kind == nkSym and lit.sym.kind == skConst and isNStr(lit.typ) and
      lit.sym.astdef != nil and lit.sym.astdef.kind in {nkStrLit .. nkTripleStrLit}:
    return e.konst('s', lit.sym.astdef.strVal)
  if lit.kind in {nkIntLit .. nkInt64Lit} and not isPy(n.typ):
    return e.konst('i', $lit.intVal)   # (made once, as the module starts)
  if lit.kind in {nkFloatLit, nkFloat64Lit} and not isPy(n.typ) and lit.typ != nil and
      lit.typ.skipTypes(abstractRange).kind in {tyFloat, tyFloat64}:
    return e.konst('f', $lit.floatVal)   # (too; `$` of it is its value again)
  if lit.kind == nkSym and lit.sym.kind == skType:
    # (a class as a value: `(ValueError,)`)
    return e.objTmp("Py_NewRef(" & e.classObj(lit.sym.typ, n) & ")", n)
  if lit.kind == nkSym and lit.sym.kind in {skProc, skFunc} and
      lit.sym.name.s == "cmp" and fromSystem(lit.sym):
    # (Nim's own `cmp`, as a value: a function of the runtime's)
    return e.objTmp("__ntc_cmp_func()", n)
  if lit.kind == nkSym and lit.sym.kind in {skProc, skFunc} and lit.sym.id in e.nestedOf:
    return e.closureValue(lit.sym, n)   # (a closure, by its name: see closures.nim)
  if lit.kind == nkSym and lit.sym.kind in {skProc, skFunc} and
      sfImportc notin lit.sym.flags:
    # (a `def` proc as a value: the module's function, as Python looks it up)
    return e.objTmp("__ntc_global(" & e.konst('n', lit.sym.name.s) & ")", n)
  var ife = lit   # (after the prelude's `type branch = ...`, which is no C)
  while ife.kind == nkStmtListExpr and ife.len > 0 and
      (block: (var only = true; (for i in 0 ..< ife.len - 1:
        if ife[i].kind notin {nkEmpty, nkCommentStmt, nkTypeSection}: only = false); only)):
    ife = ife[^1]
  if ife.kind in {nkIfExpr, nkIfStmt, nkCaseStmt} and isNStr(ife.typ):
    # (a Nim string that statements make, wanted as an object: each
    # branch's str, a literal's made once)
    let t = e.objVar
    e.branches(ife, proc (e: var Emitter; b: PNode) =
      if b.typ.isVoid or b.kind in {nkReturnStmt, nkRaiseStmt}: e.stmt(b)
      else: e.setObj(t, e.obj(b)))
    return t
  if ife.kind == nkIfExpr and not isPy(ife.typ) and nilBranch(ife):
    let lit = ife
    # (`if c: nil else: n`, which Nim types as `n`'s, with `nil` converted:
    # Python's `None if c else n`, an object)
    let t = e.objVar
    e.branches(lit, proc (e: var Emitter; b: PNode) =
      if b.typ.isVoid or b.kind in {nkReturnStmt, nkRaiseStmt}: e.stmt(b)
      else: e.setObj(t, e.obj(b)))
    return t
  if lit.kind == nkSym and lit.sym.id in e.fn.constTuples:
    return e.fn.constTuples[lit.sym.id]   # (a `let` of literals: its constant)
  if lit.kind == nkTupleConstr and not isPy(lit.typ):
    let k = e.constTuple(lit)
    if k.len > 0: return k
  if lit.kind == nkTupleConstr and not isPy(lit.typ):
    # (`(a, b)`: Python's tuple of its items)
    var vals: seq[string]
    for it in lit:
      let v = if it.kind == nkExprColonExpr: it[1] else: it
      # (a seq read into it is copied, as Nim's is)
      vals.add(if isPy(v.typ): e.stored(v, nil) else: e.obj(v))
    return e.packTuple(vals, n)
  if lit.kind in nkCallKinds and lit.len == 3 and
      lit[0].kind == nkSym and lit[0].sym.name.s in ["..", "..<"]:
    return e.indexKey(lit)   # (a key: Python's slice, or `-k`)
  if isNStr(n.typ) and e.objMade(n):
    return e.exprRaw(n)   # (Python's str already)
  let c = e.expr(n)
  if isPy(n.typ) or n.typ == nil: c
  elif n.typ.skipTypes({tyGenericInst, tyAlias}).kind == tyCstring or
      n.typ.skipTypes({tyGenericInst, tyAlias}).kind == tyPtr and
      n.typ.skipTypes({tyGenericInst, tyAlias}).elementType.skipTypes(
        {tyGenericInst, tyAlias}).kind == tyChar:
    e.objTmp("PyUnicode_FromString((const char *)" & c & ")", n)
  else: e.objTmp(e.box(n.typ, c, n), n)

proc unboxed(e: var Emitter; t: PType; o: string; n: PNode): string =
  ## The object `o` as a C value of `t`, converted as Cython converts it.
  ## (A tuple's objects are `o`'s items, lent by it.)
  result = if isCSeq(t): e.seqVar else: e.cVar(e.cType(t, n))
  e.ln e.unbox(t, o, result, e.failGoto(n), n)

proc rangeChecked(n: PNode): bool =
  ## Whether `n`, a conversion into an integer range, is checked: where
  ## the value's own type may be past it, as Nim checks it.
  if n.kind notin {nkConv, nkHiddenStdConv} or n.len != 2 or n.typ == nil or
      n[1].typ == nil or n[1].kind in {nkCharLit .. nkUInt64Lit}: return false
  let rt = n.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  let st = n[1].typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar})
  const ints = {tyInt .. tyInt64, tyUInt8 .. tyUInt32}
  rt.kind == tyRange and rt.skipTypes({tyRange}).kind in ints and
    st.skipTypes({tyRange}).kind in ints and
    (firstOrd(nil, st) < firstOrd(nil, rt) or lastOrd(nil, st) > lastOrd(nil, rt))

proc castTo(e: var Emitter; t: PType; c: string; n: PNode): string =
  # (a struct, a tuple's: C has no cast of one, as MSVC holds, but Nim's
  # conversions of one are to its own type)
  if t != nil and t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyTuple:
    return c
  let ct = e.cType(t, n)
  if ct == "__ntc_seq": return c   # (a string or a seq, a `distinct` one's)
  if t != nil and t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyObject and
      n.kind in {nkConv, nkHiddenStdConv, nkHiddenSubConv, nkCast} and
      n[^1].typ != nil and not isPy(t):
    # (nor of a struct or union, a C type of fields, which ISO C and MSVC
    # hold too: of its own type, none; of another's, its bytes, through
    # a variable of it)
    let src = n[^1].typ.skipTypes({tyVar, tyLent, tySink})
    if e.cType(src, n) == ct: return c
    let v = e.cVar(e.cType(src, n))
    e.ln v & " = " & c & ";"
    return "(*(" & ct & " *)&" & v & ")"
  "((" & ct & ")(" & c & "))"

proc isUnsigned(t: PType): bool =
  t.skipTypes(abstractRange).kind in {tyUInt .. tyUInt64, tyChar}

type Kind = enum kInt, kFloat, kBool, kTuple, kOther

proc kindOf(t: PType): Kind =
  case t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
  of tyInt .. tyInt64, tyUInt .. tyUInt64, tyChar, tyEnum: kInt
  of tyFloat .. tyFloat64: kFloat
  of tyBool: kBool
  of tyTuple: kTuple
  else: kOther

proc excClass(e: Emitter; t: PType; n: PNode): string

proc fromSystem(s: PSym): bool =
  var m = s.owner
  while m != nil and m.kind != skModule: m = m.owner
  m != nil and m.name.s == "system"

proc hasPragma(s: PSym; names: openArray[string]): bool

proc importedModule(e: var Emitter; name: string): string

proc noRaise(s: PSym): bool
proc autoTest(e: var Emitter; name, doc: string; s: PSym) =
  ## The module's `__test__` entry for the docstring `doc` of `name`
  ## (`C.prop.__get__`), if it has an example: doctest finds a function's
  ## and a method's itself, but not a property's of an extension type (a
  ## getset descriptor, not a `property`), which only this gives it.
  if ">>>" notin doc: return
  e.autoTests.add "if (PyDict_SetItem(t, " &
    e.konst('s', name & " (line " & $e.srcLine(s.info) & ")") & ", " & e.konst('s', doc) &
    ") < 0) { Py_DECREF(t); return -1; }"

include classes
proc importedProc(e: var Emitter; s: PSym; home: string): string
include closures

proc made(e: var Emitter; n: PNode; t: PType = nil): string
proc parenAfter(e: Emitter; n: PNode): bool

proc enumValue(e: var Emitter; t: PType; position: int; n: PNode): string =
  ## An enum's value: C's own name of it, of C's enum (whose values Nim does
  ## not know, as the translator writes it), or its number.
  let et = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  if et.sym != nil and (sfImportc in et.sym.flags or e.pushedHeader(et.sym).len > 0):
    for f in et.n:
      if f.kind == nkSym and f.sym.position == position:
        e.addHeader(et.sym)
        return f.sym.name.s
  $position


proc truthOf(e: var Emitter; n: PNode): string =
  ## Whether `n` is true, as Python has it of an object: 1 or 0 (an error
  ## leaves).
  if not isPy(n.typ): return "((" & e.expr(n) & ") != 0)"   # (not `? 1 : 0`, of a constant clang finds a branch unreached)
  let o = e.obj(n)
  result = e.cVar("int")
  e.ln result & " = PyObject_IsTrue(" & o & ");"
  e.chk(result & " < 0", n)

proc deletedLocals(n: PNode; into: var HashSet[int]) =
  ## The locals that a `del` (the prelude's `pyDelName`) in `n` unbinds.
  if n == nil: return
  if n.kind in nkCallKinds and n.len == 2 and n[0].kind == nkSym and
      n[0].sym.name.s == "pyDelName":
    var x = n[1]
    while x.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr} and x.len == 1: x = x[0]
    if x.kind == nkSym: into.incl x.sym.id
  if n.kind notin nkLambdaKinds + {nkProcDef, nkFuncDef, nkIteratorDef}:
    if n.safeLen > 0:
      for c in n: deletedLocals(c, into)

proc bracketItems(n: PNode): seq[PNode] =
  ## The items of a `varargs` argument (each without its carrier's
  ## conversions).
  var b = n
  while b.kind in {nkHiddenStdConv, nkHiddenSubConv} and b.len == 2: b = b[1]
  if b.kind != nkBracket: return @[b]
  for it in b: result.add it

proc bigSet(e: Emitter; t: PType): int =
  ## The bytes of a set too big for an integer (a `set[char]`'s 32), or 0.
  if t == nil or isPy(t): return 0
  let st = t.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
  if st.kind != tySet: return 0
  let size = int(getSize(e.conf, st))
  if size in [1, 2, 4, 8]: 0 else: size

proc bigSetIndex(e: var Emitter; st: PType; x: string): string =
  ## The bit of `x` in a big set of type `st`, from its first value.
  let first = firstOrd(e.conf, st.elementType)
  "((Py_ssize_t)(" & x & ") - (" & $toInt64(first) & "))"

proc bigSetVar(e: var Emitter; n: PNode): string =
  ## A big set's value, in a C variable (or the variable that has it).
  var v = n
  while v.kind in {nkHiddenDeref, nkHiddenAddr} and v.len == 1: v = v[0]
  if v.kind == nkSym and v.sym.kind in {skParam, skVar, skLet, skResult, skForVar, skTemp}:
    return e.expr(n)
  result = e.cVar(e.cType(n.typ.skipTypes(abstractVar), n))
  e.ln result & " = " & e.expr(n) & ";"

proc bigSetValue(e: var Emitter; st: PType; n: PNode): string =
  ## A set literal `{A, B .. C}` of a big set: of constant members, a
  ## constant of the module's; else made here, bit by bit.
  let size = e.bigSet(st)
  let ct = e.cType(st, n)
  let first = toInt64(firstOrd(e.conf, st.elementType))
  var on = newSeq[bool](size * 8)
  var known = true
  for it in n:
    let (a, b) = if it.kind == nkRange: (it[0], it[1]) else: (it, it)
    if a.kind notin {nkCharLit .. nkUInt64Lit} or b.kind notin {nkCharLit .. nkUInt64Lit}:
      known = false
      break
    for k in getOrdValue(a).toInt64 .. getOrdValue(b).toInt64: on[int(k - first)] = true
  if known:
    var bytes: seq[string]
    for i in 0 ..< size:
      var x = 0
      for j in 0 ..< 8:
        if on[i * 8 + j]: x = x or (1 shl j)
      bytes.add $x
    let lit = " = {{" & bytes.join(",") & "}};"
    for g in e.globals:
      if g.startsWith("static const " & ct & " __ntc_bs") and g.endsWith(lit):
        return g["static const ".len + ct.len + 1 ..< g.len - lit.len]
    inc e.fn.tmps
    let name = "__ntc_bs" & $e.globals.len & "_" & $e.fn.tmps
    e.globals.add "static const " & ct & " " & name & lit
    return name
  let r = e.cVar(ct)
  e.ln "memset(&" & r & ", 0, sizeof(" & r & "));"
  for it in n:
    if it.kind == nkRange:
      let k = e.cVar("Py_ssize_t")
      let (a, b) = (e.bigSetIndex(st, e.expr(it[0])), e.bigSetIndex(st, e.expr(it[1])))
      e.ln "for (" & k & " = " & a & "; " & k & " <= " & b & "; " & k & "++) " & r &
        ".b[" & k & " >> 3] |= (uint8_t)(1u << (" & k & " & 7));"
    else:
      let k = e.cVar("Py_ssize_t")
      e.ln k & " = " & e.bigSetIndex(st, e.expr(it)) & "; " & r & ".b[" & k & " >> 3] |= " &
        "(uint8_t)(1u << (" & k & " & 7));"
  r

proc rangeTest(e: var Emitter; x: string; r: PNode; t: PType): string =
  ## Whether `x`, of type `t`, is in the range `r` (`a .. b`): of chars,
  ## unsigned, as Nim's `char` is 0 .. 255.
  if t != nil and t.skipTypes(abstractVarRange + {tyGenericInst, tyAlias}).kind == tyChar:
    let u = "(unsigned char)"
    return "(" & u & "(" & x & ") >= " & u & "(" & e.expr(r[0]) & ") && " & u & "(" & x &
      ") <= " & u & "(" & e.expr(r[1]) & "))"
  "(" & x & " >= " & e.expr(r[0]) & " && " & x & " <= " & e.expr(r[1]) & ")"

proc setBit(e: var Emitter; st: PType; x: string; n: PNode): string =
  ## The bit of `x` in a set of type `st` (Nim's: from its first value).
  let first = firstOrd(e.conf, st.elementType)
  "((" & e.cType(st, n) & ")1 << ((" & x & ") - (" & $toInt64(first) & ")))"

proc setValue(e: var Emitter; n: PNode): string =
  ## A set literal `{A, B .. C}`, as its bits.
  let st = n.typ.skipTypes({tyGenericInst, tyAlias})
  if st.kind != tySet: e.fail(n, "a `{...}` that is no set")
  if e.bigSet(st) > 0: return e.bigSetValue(st, n)
  let ct = e.cType(st, n)
  var parts: seq[string]
  for it in n:
    if it.kind == nkRange:
      let (a, b) = (e.expr(it[0]), e.expr(it[1]))
      let first = toInt64(firstOrd(e.conf, st.elementType))
      # (the bits from a to b: those below b+1 and not below a)
      parts.add "((((" & ct & ")2 << ((" & b & ") - (" & $first & "))) - 1) & ~((((" &
        ct & ")1 << ((" & a & ") - (" & $first & "))) - 1)))"
    else: parts.add e.setBit(st, e.expr(it), n)
  "((" & ct & ")(" & (if parts.len == 0: "0" else: parts.join(" | ")) & "))"

proc unwrapArg(n: PNode): PNode =
  ## A carrier's argument (`pyArg(x)`): `x`, without Nim's conversions.
  result = n
  while result.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv} and
      result.len == 2:
    result = result[1]

proc instanceCheck(e: var Emitter; n: PNode): string =
  ## `x of C`, `isinstance(x, C)`: C's check of a class C knows; Python's
  ## of one it imports from Python, which may be an ABC (`numbers.Integral`).
  let o = e.obj(n[1])
  let c = e.classObj(n[2].typ, n)
  if not c.startsWith("__ntc_py_"):
    # (of one of Python's types that has its own check: Python's, which
    # reads the type's flags where a subclass has them, as Cython's)
    const own = {"(PyObject *)&PyLong_Type": "PyLong_Check",
      "(PyObject *)&PyFloat_Type": "PyFloat_Check",
      "(PyObject *)&PyUnicode_Type": "PyUnicode_Check",
      "(PyObject *)&PyBytes_Type": "PyBytes_Check",
      "(PyObject *)&PyList_Type": "PyList_Check",
      "(PyObject *)&PyTuple_Type": "PyTuple_Check",
      "(PyObject *)&PyDict_Type": "PyDict_Check",
      "(PyObject *)&PyType_Type": "PyType_Check"}.toTable
    if c in own: return own[c] & "(" & o & ")"
    return "PyObject_TypeCheck(" & o & ", (PyTypeObject *)" & c & ")"
  let r = e.cVar("int")
  e.ln r & " = PyObject_IsInstance(" & o & ", " & c & ");"
  e.chk(r & " < 0", n)
  r

proc isAsciiCase(s: PSym): bool =
  ## strutils' `toUpperAscii` or `toLowerAscii`, which the translator gives
  ## Python where `std/strutils` is imported.
  s.name.s in ["toUpperAscii", "toLowerAscii"] and s.owner != nil and
    s.owner.kind == skModule and s.owner.name.s == "strutils"

# Nim's seq of C values: a `__ntc_seq` (runtime.h), a value each variable
# owns. A function's seqs are declared first, empty, and freed as it ends,
# as its objects are released; a parameter's are its caller's. Storing one
# that a variable holds copies it, unless it is read there for the last
# time: then, as a value made here, it is moved.

proc lastRead(e: Emitter; n: PNode; s: PSym): bool

proc seqVar(e: var Emitter): string =
  ## A seq of the function, for a value an expression makes: freed as it
  ## ends (or taken over by what stores it).
  inc e.fn.tmps
  result = "__ntc_q" & $e.fn.tmps
  e.fn.decls.add "__ntc_seq " & result & " = {0};"
  e.fn.seqVars.add result
  e.fn.seqTmps.incl result

proc ownsSeqs(t: PType): bool =
  ## Whether `t`, a seq, is one of seqs or strings, each its own (see
  ## runtime.h's `__NTC_OWNS`).
  not isNStr(t) and isCSeq(seqItem(t))

proc ownsObjs(t: PType): bool =
  ## Whether `t`, a seq, is one of Python objects, a reference each (see
  ## runtime.h's `__NTC_OBJS`).
  not isNStr(t) and isPy(seqItem(t))

proc holdsObjs(t: PType): bool =
  ## Whether `t`, a seq, holds Python objects, or seqs that do.
  proc inside(t: PType; depth = 0): bool =
    # (an item's: its own, a seq's items', a tuple's or an object's fields')
    if t == nil or depth > 16: return false
    if isPy(t): return true
    let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias, tySink, tyVar, tyLent})
    case s.kind
    of tySequence, tyArray: inside(s.elementType, depth + 1)
    of tyTuple:
      for i in 0 ..< s.kidsLen:
        if inside(s[i], depth + 1): return true
      false
    of tyObject:
      proc fields(n: PNode): bool =
        if n == nil: return false
        if n.kind == nkSym: return inside(n.sym.typ, depth + 1)
        for x in n:
          if fields(x): return true
      fields(s.n)
    else: false
  not isNStr(t) and inside(seqItem(t))

proc elemOps(e: var Emitter; t: PType; n: PNode): string =
  ## What frees, copies and visits a seq's item of type `t`, a tuple or an
  ## object that holds objects, strings or seqs (runtime.h's `__ntc_elem`):
  ## made once for each C type, after it.
  let ct = e.cType(t, n)
  if ct in e.elemNames: return e.elemNames[ct]
  result = "__ntc_el" & $e.elemNames.len & "_" & mangle(e.modName)
  e.elemNames[ct] = result
  let ps = e.pyItems(t)
  let ss = e.seqItems(t)
  var d = @["static void " & result & "_drop(void *p) {", "  " & ct & " *x = (" & ct & " *)p;"]
  for p in ps: d.add "  Py_CLEAR((*x)" & p & ");"
  for (p, _) in ss: d.add "  __ntc_seq_free(&(*x)" & p & ");"
  d.add "}"
  d.add "static int " & result & "_dup(void *p, const void *q) {"
  d.add "  " & ct & " *x = (" & ct & " *)p;"
  d.add "  const " & ct & " *y = (const " & ct & " *)q;"
  d.add "  *x = *y;"
  for p in ps: d.add "  Py_XINCREF((*x)" & p & ");"
  for (p, _) in ss: d.add "  (*x)" & p & ".p = NULL; (*x)" & p & ".len = 0;"
  for (p, _) in ss:
    d.add "  if (__ntc_seq_dup(&(*x)" & p & ", (*y)" & p & ") < 0) { " & result &
      "_drop(p); return -1; }"
  d.add "  return 0;"
  d.add "}"
  d.add "static int " & result & "_visit(const void *p, visitproc visit, void *arg) {"
  d.add "  const " & ct & " *x = (const " & ct & " *)p;"
  d.add "  int r;"
  for p in ps: d.add "  Py_VISIT((*x)" & p & ");"
  for (p, _) in ss:
    d.add "  if ((r = __ntc_seq_visit((*x)" & p & ", visit, arg))) return r;"
  d.add "  (void)r; (void)x; (void)visit; (void)arg;"
  d.add "  return 0;"
  d.add "}"
  d.add "static const __ntc_elem " & result & " = {sizeof(" & ct & "), " & result &
    "_drop, " & result & "_dup, " & result & "_visit};"
  e.typeDefs.add d.join("\n")

proc refBoxed(e: var Emitter; t: PType): bool =
  ## Whether `t` is Nim's `ref` of a tuple or an object that is no class
  ## (`TableRef`): a box of the runtime's (`__ntc_ref_new`).
  if t == nil: return false
  let s = t.skipTypes(abstractInst + {tyAlias, tyVar, tyLent, tySink})
  if s.kind != tyRef or isPyClassOf(t): return false
  let it = s.elementType.skipTypes(abstractInst + {tyAlias})
  if it.kind == tyObject:
    # (not one of Python's, a `PyList` or a class of it: an object of
    # `PyObject`; nor an exception of Nim's, which is Python's too)
    for b in objChain(it):
      if b.sym == nil: continue
      var o = b.sym.owner
      while o != nil and o.kind != skModule: o = o.owner
      # (`PyObject = ref object`: its object is `PyObject:ObjectType`)
      if b.sym.name.s.split(':')[0] == "PyObject" and o != nil and
          o.name.s in ["prelude", "pytypes"] or
          b.sym.name.s == "Exception" and fromSystem(b.sym):
        return false
  it.kind in {tyObject, tyTuple} and e.classOfType(s) == nil and e.pyClassOf(s) == nil

proc itemSize(e: var Emitter; t: PType; n: PNode): string =
  e.seqOfArrays(t, n)
  if isNStr(t): "1"
  elif ownsSeqs(t): "__NTC_SEQS"
  elif ownsObjs(t): "__NTC_PYS"
  elif e.ownsItems(seqItem(t)): "__NTC_ELEM_OF(&" & e.elemOps(seqItem(t), n) & ")"
  else: "sizeof(" & e.cType(seqItem(t), n) & ")"

proc seqValue(e: var Emitter; src: PNode): (string, bool)
proc putItem(e: var Emitter; at: string; t: PType; x: PNode) =
  ## `at`, an item of a seq of `t` that holds nothing, made `x`: a seq's
  ## or a string's own copy, or the value made here that it takes over; an
  ## object's reference of its own.
  if ownsObjs(t):
    e.ln at & " = Py_XNewRef(" & e.obj(x) & ");"
    return
  if not ownsSeqs(t):
    e.ln at & " = " & e.expr(x) & ";"
    return
  let (c, own) = e.seqValue(x)
  if own: e.ln at & " = " & c & "; " & c & ".p = NULL; " & c & ".len = 0;"
  else: e.chk("__ntc_seq_dup(&" & at & ", " & c & ") < 0", x)

proc seqArg(n: PNode): PNode =
  ## The seq that `n`, an argument, passes, without Nim's conversions to an
  ## `openArray` and its `var` address.
  result = n
  while true:
    if result.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and result.len == 2:
      result = result[1]
    elif result.kind in {nkHiddenAddr, nkAddr} and result.len == 1:
      result = result[0]
    else: break

proc seqLv(e: var Emitter; n: PNode): string =
  ## The C variable (a `__ntc_seq`) of the seq that `n` is, as Nim passes
  ## it to a `var` or `openArray` parameter.
  let n = seqArg(n)
  if n.typ != nil and n.typ.kind == tyVar: return "(*" & e.expr(n) & ")"
  e.expr(n)

proc seqAt(e: var Emitter; s, i: string; t: PType; n: PNode): string =
  ## Item `i` of the seq `s` (a C variable), checked against its length:
  ## C's location of it.
  let k = e.cVar("Py_ssize_t")
  e.ln k & " = __ntc_ix(" & i & ", " & s & ".len);"
  e.chk(k & " < 0", n)
  "__NTC_ITEMS(" & e.cType(seqItem(t), n) & ", " & s & ")[" & k & "]"

proc seqHelpers(e: var Emitter; t: PType; n: PNode): string =
  ## The C functions of a seq of `t`'s items: a list of them for Python and
  ## one back, `==`, `contains` and `$`, as Nim's. Their names' end.
  let item = seqItem(t)
  let ct = e.cType(item, n)
  let owns = ownsSeqs(t)
  let objs = ownsObjs(t)
  result = if owns: "s_" & typeTag(e.conf, item)
           elif objs: "o_" & typeTag(e.conf, item)
           else: mangle(ct)
  if "seq " & result in e.helpers: return
  e.helpers.incl "seq " & result
  let at = "__NTC_ITEMS(" & ct & ", s)[i]"
  # (an item's `==`, and `$`: of a string, or a seq, its helpers'; of an
  # object, Python's, which may fail: -1)
  let inner = if owns and not isNStr(item): e.seqHelpers(item, n) else: ""
  let fallible = holdsObjs(t)
  proc cEq(a, b: string; t: PType): string =
    # (C's `==`; of a tuple, each field's, as Nim's `==` of tuples)
    let tt = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if tt.kind != tyTuple: return a & " == " & b
    var parts: seq[string]
    for i in 0 ..< tt.kidsLen:
      parts.add "(" & cEq(a & ".f" & $i, b & ".f" & $i, tt[i]) & ")"
    if parts.len == 0: "1" else: parts.join(" && ")
  proc same(a, b: string): string =
    if objs: "__ntc_cmp_bool(" & a & ", " & b & ", Py_EQ)"
    elif not owns: cEq(a, b, item)
    elif isNStr(item): "__ntc_nstr_eq(" & a & ", " & b & ")"
    else: "__ntc_seqeq_" & inner & "(" & a & ", " & b & ")"
  proc test(c: string; yes: string): string =
    # (an item's test: of objects, its -1 handed on)
    if fallible: "{ int __c = " & c & "; if (__c != 0) return __c < 0 ? -1 : " & yes & "; }"
    else: "if (" & c & ") return " & yes & ";"
  let boxed = if objs: "Py_NewRef(" & at & " ? " & at & " : __ntc_none)"
              else: e.box(item, at, n)
  var b = @["static PyObject *__ntc_seqbox_" & result & "(__ntc_seq s) {",
    "  Py_ssize_t i;",
    "  PyObject *r = PyList_New(s.len);",
    "  for (i = 0; r && i < s.len; i++) {",
    "    PyObject *x = " & boxed & ";",
    "    if (!x || PyList_SetItem(r, i, x) < 0) Py_CLEAR(r);",
    "  }",
    "  return r;\n}"]
  var u = if owns: @["static int __ntc_sequnbox_" & result & "(PyObject *o, __ntc_seq *out) {",
    "  __ntc_seq s = {0}, v = {0};",
    "  PyObject *it = PyObject_GetIter(o), *x;",
    "  if (!it) return -1;",
    "  while ((x = PyIter_Next(it))) {",
    "    " & e.unbox(item, "x", "v", "{ Py_DECREF(x); goto bad; }", n),
    "    Py_DECREF(x);",
    "    if (__ntc_seq_reserve(&s, s.len + 1, __NTC_SEQS) < 0) goto bad;",
    "    __NTC_ITEMS(__ntc_seq, s)[s.len++] = v;",
    "    v.p = NULL; v.len = 0;",
    "  }",
    "  if (PyErr_Occurred()) goto bad;",
    "  Py_DECREF(it);",
    "  __ntc_seq_move(out, &s);",
    "  return 0;",
    "  bad:",
    "  Py_DECREF(it);",
    "  __ntc_seq_free(&v);",
    "  __ntc_seq_free(&s);",
    "  return -1;\n}"]
  elif objs: @["static int __ntc_sequnbox_" & result & "(PyObject *o, __ntc_seq *out) {",
    "  __ntc_seq s = {0};",
    "  PyObject *it = PyObject_GetIter(o), *x, *v;",
    "  if (!it) return -1;",
    "  while ((x = PyIter_Next(it))) {",
    "    v = x;",
    (block:
      # (each of the item's type, or None, as an argument of it is)
      let (tp, exact) = e.typeTest(item)
      if tp.len == 0: "    (void)v;"
      else: "    if (__ntc_argtest(v, " & tp & ", " & $ord(exact) &
        ", 1, \"item\") < 0) { Py_DECREF(x); goto bad; }"),
    "    if (__ntc_seq_reserve(&s, s.len + 1, __NTC_PYS) < 0) { Py_DECREF(x); goto bad; }",
    "    __NTC_ITEMS(PyObject *, s)[s.len++] = x;   /* (the iterator's reference) */",
    "  }",
    "  if (PyErr_Occurred()) goto bad;",
    "  Py_DECREF(it);",
    "  __ntc_seq_move(out, &s);",
    "  return 0;",
    "  bad:",
    "  Py_DECREF(it);",
    "  __ntc_seq_free(&s);",
    "  return -1;\n}"]
  else: @["static int __ntc_sequnbox_" & result & "(PyObject *o, __ntc_seq *out) {",
    "  __ntc_seq s = {0};",
    "  PyObject *it = PyObject_GetIter(o), *x;",
    "  " & ct & " v;",
    "  if (!it) return -1;",
    "  while ((x = PyIter_Next(it))) {",
    "    " & e.unbox(item, "x", "v", "{ Py_DECREF(x); goto bad; }", n),
    "    Py_DECREF(x);",
    "    if (__ntc_seq_reserve(&s, s.len + 1, sizeof(" & ct & ")) < 0) goto bad;",
    "    __NTC_ITEMS(" & ct & ", s)[s.len++] = v;",
    "  }",
    "  if (PyErr_Occurred()) goto bad;",
    "  Py_DECREF(it);",
    "  __ntc_seq_move(out, &s);",
    "  return 0;",
    "  bad:",
    "  Py_DECREF(it);",
    "  __ntc_seq_free(&s);",
    "  return -1;\n}"]
  let eq = @["static int __ntc_seqeq_" & result & "(__ntc_seq s, __ntc_seq o) {",
    "  Py_ssize_t i;",
    "  if (s.len != o.len) return 0;",
    "  for (i = 0; i < s.len; i++)",
    "    " & (if fallible:
      "{ int __c = " & same(at, "__NTC_ITEMS(" & ct & ", o)[i]") & "; if (__c <= 0) return __c; }"
      else: "if (!(" & same(at, "__NTC_ITEMS(" & ct & ", o)[i]") & ")) return 0;"),
    "  return 1;\n}"]
  let has = @["static int __ntc_seqhas_" & result & "(__ntc_seq s, " & ct & " v) {",
    "  Py_ssize_t i;",
    "  for (i = 0; i < s.len; i++)",
    "    " & test(same(at, "v"), "1"),
    "  return 0;\n}"]
  # `$`: "@[1, 2]", each item as Nim writes it
  let k = item.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
  let one =
    if owns and isNStr(item): "__ntc_nstr_quoted(" & at & ")"
    elif owns: "__ntc_seqstr_" & inner & "(" & at & ")"
    elif objs: "__ntc_seq_str(" & boxed & ")"
    else:
      case k
      of tyBool: "PyUnicode_FromString(" & at & " ? \"true\" : \"false\")"
      of tyChar: "PyUnicode_FromFormat(\"'%c'\", (int)(unsigned char)" & at & ")"
      of tyFloat .. tyFloat128:
        "__ntc_seq_repr(" & e.box(item, at, n) & ")"
      else: "__ntc_seq_str(" & e.box(item, at, n) & ")"
  let str = @["static PyObject *__ntc_seqstr_" & result & "(__ntc_seq s) {",
    "  Py_ssize_t i;",
    "  PyObject *parts = PyList_New(s.len), *sep = NULL, *body = NULL, *r = NULL;",
    "  if (!parts) return NULL;",
    "  for (i = 0; i < s.len; i++) {",
    "    PyObject *x = " & one & ";",
    "    if (!x) goto done;",
    "    PyList_SetItem(parts, i, x);",
    "  }",
    "  if (!(sep = PyUnicode_FromString(\", \"))) goto done;",
    "  if (!(body = PyUnicode_Join(sep, parts))) goto done;",
    "  r = PyUnicode_FromFormat(\"@[%U]\", body);",
    "  done:",
    "  Py_XDECREF(parts); Py_XDECREF(sep); Py_XDECREF(body);",
    "  return r;\n}"]
  for (name, code) in [("PyObject *__ntc_seqbox_", b), ("int __ntc_sequnbox_", u),
                       ("int __ntc_seqeq_", eq), ("int __ntc_seqhas_", has),
                       ("PyObject *__ntc_seqstr_", str)]:
    e.protos.add "static " & code[0][7 .. ^3] & ";"
    e.bodies.add code.join("\n")

proc seqValue(e: var Emitter; src: PNode): (string, bool) =
  ## The seq `src` gives, and whether it is the function's own to take
  ## over: a value made here, or its variable read for the last time.
  let c = e.expr(src)
  if c in e.fn.seqTmps: return (c, true)
  var v = src
  while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2: v = v[1]
  if v.kind == nkSym and v.sym.kind in {skVar, skLet, skTemp} and
      sfGlobal notin v.sym.flags and sfCursor notin v.sym.flags and
      v.sym.typ.kind notin {tyVar, tyLent} and e.lastRead(v, v.sym):
    return (c, true)   # (moved)
  (c, false)

proc seqAssign(e: var Emitter; dst: string; t: PType; src: PNode) =
  ## `dst = src` of seqs: `dst` takes `src`'s items over, or a copy of them.
  let (c, own) = e.seqValue(src)
  if c == dst: return
  if own: e.ln "__ntc_seq_move(&" & dst & ", &" & c & ");"
  else: e.chk("__ntc_seq_assign(&" & dst & ", " & c & ", " & e.itemSize(t, src) & ") < 0", src)

proc seqOne(e: var Emitter; t: PType; x: PNode): string =
  ## A new seq of the one item `x`.
  let r = e.seqVar
  if ownsSeqs(t) or ownsObjs(t):
    e.chk("__ntc_seq_new(&" & r & ", 1, " & e.itemSize(t, x) & ") < 0", x)
    e.putItem("__NTC_ITEMS(" & e.cType(seqItem(t), x) & ", " & r & ")[0]", t, x)
    return r
  let v = e.expr(x)
  e.chk("__ntc_seq_new(&" & r & ", 1, " & e.itemSize(t, x) & ") < 0", x)
  e.ln "__NTC_ITEMS(" & e.cType(seqItem(t), x) & ", " & r & ")[0] = " & v & ";"
  r

proc seqIndex(e: var Emitter; s: string; key: PNode): string =
  ## C's index of `key` in the seq `s`: `^k` counts from its end.
  if isBackwards(key): "(" & s & ".len - (Py_ssize_t)(" & e.expr(backwardsOf(key)) & "))"
  else: "(Py_ssize_t)(" & e.expr(key) & ")"

# Nim's openArray of C values: a view of the items of an array, a seq or a
# string (or of a run of them), passed by value as Nim passes it, a pointer
# to the first and their number (a `__ntc_oa_*`: see `oaName`). Nothing is
# copied: a `var` one writes into the caller's items. As in Nim, it is a
# parameter's type only.

proc oaArg(n: PNode): PNode =
  ## What `n` (an openArray, or what one is made of) reads: past Nim's
  ## conversions to it, and the address and dereference of a `var` one.
  result = n
  while true:
    if result.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and result.len == 2:
      result = result[1]
    elif result.kind in {nkHiddenAddr, nkHiddenDeref} and result.len == 1:
      result = result[0]
    else: break

proc isOaSlice(n: PNode): bool =
  ## `toOpenArray(x, a, b)` (or `toOpenArrayByte`).
  n.kind in nkCallKinds and n[0].kind == nkSym and n[0].sym.magic == mSlice and n.len == 4

proc oaSlice(e: var Emitter; n: PNode): string
proc oaOf(e: var Emitter; n: PNode): string

proc oaFill(e: var Emitter; dst: string; x: PNode; t: PType; n: PNode) =
  ## `dst`, a struct of the openArray type `t`, made the view of `x`'s
  ## items: another openArray's, a literal's (in an array of the
  ## function's), a seq's or a string's, or an array's.
  let item = t.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent}).elementType
  let lit = if x.kind == nkBracket: x else: constItems(x)
  if lit == nil and (isOpenArray(x.typ) or isOaSlice(x)):
    # (of another item type's struct: `toOpenArrayByte` of a string's)
    let o = e.oaOf(x)
    e.ln dst & ".p = (void *)" & o & ".p; " & dst & ".len = " & o & ".len;"
  elif lit != nil:
    if lit.len == 0:
      e.ln dst & ".p = NULL; " & dst & ".len = 0;"
      return
    inc e.fn.tmps
    let a = "__ntc_l" & $e.fn.tmps
    e.fn.decls.add e.decl(item, a & "[" & $lit.len & "]", n) & ";"
    for i, it in lit:
      if item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray:
        e.ln "memcpy(" & a & "[" & $i & "], " & e.expr(it) & ", sizeof(" & a & "[0]));"
      else: e.ln a & "[" & $i & "] = " & e.expr(it) & ";"
    e.ln dst & ".p = " & a & "; " & dst & ".len = " & $lit.len & ";"
  elif isCSeq(x.typ):
    let sv = e.seqLv(x)
    e.ln dst & ".p = __NTC_OAP(" & sv & "); " & dst & ".len = " & sv & ".len;"
  elif x.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyArray:
    let (lo, hi) = e.arrayBounds(x)
    # (a `var` array's pointer to it: the array)
    let a = if x.typ.kind == tyVar: "(*" & e.expr(x) & ")" else: e.expr(x)
    # (where it is an item of a loop's, a pointer to the array: its address)
    e.ln dst & ".p = (void *)" & a & "; " & dst & ".len = " & $(hi - lo + 1) & ";"
  else: e.fail(n, "an openArray of a `" & typeToString(x.typ) & "` is not done yet")

proc oaOf(e: var Emitter; n: PNode): string =
  ## The openArray, a C struct, that `n` passes: of a parameter passed on,
  ## the parameter itself; else one made here.
  let x = oaArg(n)
  if isOaSlice(x): return e.oaSlice(x)
  let t = if isOpenArray(n.typ): n.typ else: x.typ
  if not isOpenArray(t): e.fail(n, "no openArray of a `" & typeToString(t) & "`")
  if isOpenArray(x.typ) and x.kind != nkBracket and e.cType(x.typ, n) == e.cType(t, n):
    return e.expr(x)
  result = e.cVar(e.cType(t, n))
  e.oaFill(result, x, t, n)

proc oaSlice(e: var Emitter; n: PNode): string =
  ## `toOpenArray(x, a, b)`: a view of `x`'s items `a .. b`, checked as
  ## Nim's are (an IndexError, unless it is empty, `b == a - 1`); of a C
  ## pointer or a `cstring`, which has no length, unchecked.
  let src = oaArg(n[1])
  let st = src.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
  let base = e.cVar(e.cType(n.typ, n))
  let unchecked = st.kind in {tyPtr, tyCstring, tyUncheckedArray}
  if unchecked: e.ln base & ".p = (void *)" & e.expr(src) & ";"
  else: e.oaFill(base, src, n.typ, n)
  # (an array's indexes from its first, which C's are from 0)
  let first = if st.kind == tyArray: toInt64(firstOrd(e.conf, st.indexType)) else: 0'i64
  let (a, b) = (e.cVar("Py_ssize_t"), e.cVar("Py_ssize_t"))
  e.ln a & " = (Py_ssize_t)(" & e.expr(n[2]) & ")" & (if first != 0: " - " & $first else: "") &
    "; " & b & " = (Py_ssize_t)(" & e.expr(n[3]) & ")" &
    (if first != 0: " - " & $first else: "") & ";"
  if not unchecked: e.chk("__ntc_oa_check(" & a & ", " & b & ", " & base & ".len) < 0", n)
  result = e.cVar(e.cType(n.typ, n))
  e.ln result & ".p = " & base & ".p + " & a & "; " & result & ".len = " & b & " - " & a & " + 1;"

proc oaAt(e: var Emitter; o, i: string; n: PNode): string =
  ## Item `i` of the openArray `o`, checked against its length as Nim's
  ## `[]` is (an IndexError): C's location of it.
  let k = e.cVar("Py_ssize_t")
  e.ln k & " = __ntc_ix(" & i & ", " & o & ".len);"
  e.chk(k & " < 0", n)
  o & ".p[" & k & "]"

proc oaCopy(e: var Emitter; o, a, b: string; n: PNode): string =
  ## A seq of the openArray `o`'s items `a ..< b`, a copy (empty where `b`
  ## is before `a`; an IndexError of an item it does not have).
  result = e.seqVar
  e.chk("__ntc_seq_of(&" & result & ", " & o & ".p, " & o & ".len, " & a & ", " & b &
    ", sizeof(*" & o & ".p)) < 0", n)

proc oaCall(e: var Emitter; n: PNode; s: PSym): (bool, string) =
  ## A call of system's procs of an openArray of C values: `xs[^k]` and its
  ## `[]=`, and a slice, `xs[a .. b]` (a seq, a copy, as Nim's).
  if n.len notin 3..4 or not isOpenArray(oaArg(n[1]).typ) or
      s.name.s notin ["[]", "[]="]:
    return (false, "")
  let o = e.oaOf(n[1])
  var key = unwrapArg(n[2])
  while key.kind == nkStmtListExpr and key.len > 0: key = key[^1]   # (`..<`'s)
  if s.name.s == "[]" and key.kind in nkCallKinds and key[0].kind == nkSym and
      key[0].sym.name.s in ["..", "..<", "..^", "..<^"]:
    let op = key[0].sym.name.s
    let a = e.seqIndex(o, key[1])
    var b = e.seqIndex(o, key[2])
    if op in ["..", "..^"]: b = "(" & b & " + 1)"
    if op in ["..^", "..<^"]: b = "(" & o & ".len - (Py_ssize_t)(" & e.expr(key[2]) & "))" &
      (if op == "..^": " + 1" else: "")
    return (true, e.oaCopy(o, a, b, n))
  if isBackwards(key) or key.typ != nil and
      key.typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64}:
    let at = e.oaAt(o, e.seqIndex(o, key), n)
    if s.name.s == "[]=":
      e.ln at & " = " & e.expr(n[3]) & ";"
      return (true, "")
    return (true, if n.typ != nil and n.typ.kind == tyVar and not isPy(n.typ): "(&" & at & ")"
                  else: at)
  (false, "")

proc noOpenArrays(e: var Emitter; s: PSym) =
  ## An openArray parameter where nimext has none: of a `def` or `cpdef`
  ## proc's, which Python calls (Nim's is a view of its caller's items, a
  ## parameter's type only), or of Python objects.
  if s.typ == nil or s.typ.n == nil: return
  for i in 1 ..< s.typ.n.len:
    if s.typ.n[i].kind != nkSym: continue
    let pt = s.typ.n[i].sym.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar})
    if pt.kind != tyOpenArray: continue
    if s.hasPragma(["def", "cpdef"]):
      e.fail(s.typ.n[i], "an `openArray` parameter of a `def` or `cpdef` proc, which " &
        "Python calls: take a `seq`")
    if isPy(pt):
      e.fail(s.typ.n[i], "an openArray of Python objects is not done yet")

# Nim's string is a seq of its UTF-8 bytes (`char`s), with a NUL after the
# last (see runtime.h): what a seq has, it has. Python's str of it, and it
# of a str, are of UTF-8 and "surrogateescape", both ways (`box`, `unbox`).

proc strLit(e: var Emitter; text: string): string =
  ## A Nim string literal: a seq of the module's, which no one owns (one
  ## that a variable holds is a copy, as of any value it does not own).
  if text.len == 0: return "((__ntc_seq){0, NULL})"
  if text in e.strLits: return e.strLits[text]
  let name = "__ntc_s" & $(e.strLits.len + 1)
  e.globals.add "__NTC_STRLIT(" & name & ", " & $text.len & ", " & cstr(text) & ");"
  result = "__NTC_LIT(" & name & ", " & $text.len & ")"
  e.strLits[text] = result

proc constSeq(e: var Emitter; lit: PNode; n: PNode): string
proc constInit(e: var Emitter; n: PNode): string =
  ## What a static of C starts with, for a value Nim made when compiling
  ## (`("a", @[1, 2])` of a `const`): braces and constants, with no
  ## compound literal, which a static's initializer may not hold. "" of
  ## what has no such text: an object of Python's.
  var v = n
  while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2: v = v[1]
  if v.kind == nkExprColonExpr and v.len == 2: return e.constInit(v[1])
  if v.typ == nil or n.typ == nil or isPy(v.typ) or isPy(n.typ): return ""
  let t = v.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  case v.kind
  of nkCharLit .. nkFloat128Lit, nkNilLit: e.expr(n)
  of nkSym:
    if v.sym.kind == skEnumField: e.expr(n)
    elif v.sym.kind == skConst and v.sym.astdef != nil: e.constInit(v.sym.astdef)
    else: ""
  of nkStrLit .. nkTripleStrLit:
    if not isNStr(n.typ): return ""
    if v.strVal.len == 0: return "{0, NULL}"
    # (`__NTC_LIT(name, len)`: the seq it is, in braces)
    let made = e.strLit(v.strVal)
    let parts = made["__NTC_LIT(".len ..< made.len - 1].split(", ")
    "{" & parts[1] & ", &" & parts[0] & ".h}"
  of nkTupleConstr, nkPar:
    if t.kind != tyTuple: return ""
    var items: seq[string]
    for it in v:
      let c = e.constInit(it)
      if c.len == 0: return ""
      items.add c
    "{" & (if items.len == 0: "0" else: items.join(", ")) & "}"
  of nkObjConstr:
    if t.kind != tyObject: return ""
    var fields: seq[string]
    for i in 1 ..< v.len:
      if v[i].kind != nkExprColonExpr or v[i][0].kind != nkSym: return ""
      let c = e.constInit(v[i][1])
      if c.len == 0: return ""
      fields.add "." & memberName(v.typ, v[i][0].sym) & " = " & c
    "{" & (if fields.len == 0: "0" else: fields.join(", ")) & "}"
  of nkBracket:
    if t.kind == tySequence: return e.constSeq(v, n)
    if t.kind != tyArray: return ""
    var items: seq[string]
    for it in v:
      let c = e.constInit(it)
      if c.len == 0: return ""
      items.add c
    "{" & (if items.len == 0: "0" else: items.join(", ")) & "}"
  else: ""

proc constSeq(e: var Emitter; lit: PNode; n: PNode): string =
  ## `{len, &name.h}`, a seq that Nim made when compiling, `lit`: a seq of
  ## the module's, which no one owns, as a string literal is (a variable
  ## that holds one has a copy). "" where an item has no constant text.
  if lit.len == 0: return "{0, NULL}"
  var items: seq[string]
  for it in lit:
    let c = e.constInit(it)
    if c.len == 0: return ""
    items.add c
  let ct = e.cType(seqItem(lit.typ), n)
  # (its items' size, which a copy of it keeps: see `__ntc_seq_dup`)
  let isz = e.itemSize(lit.typ, n)
  let name = "__ntc_cs" & $e.globals.len & "_" & mangle(e.modName)
  let late = isz.startsWith("__NTC_ELEM_OF(")
  e.globals.add "static struct { __ntc_seqp h; " & ct & " d[" & $lit.len & "]; } " & name &
    " = {{{" & $lit.len & ", " & (if late: "0" else: isz) & "}}, {" & items.join(", ") & "}};"
  if late:
    # (an address with a flag is no constant of C's: set as the module starts)
    e.seqInits.add name & ".h.h.isz = " & isz & ";"
  "{" & $lit.len & ", &" & name & ".h}"

proc isConstSeq(lit: PNode): bool =
  ## Whether `lit` is a seq of C values that Nim made when compiling.
  # (an empty one's items may have no type yet, `@[]`: it has no block)
  lit.kind == nkBracket and lit.typ != nil and
    lit.typ.skipTypes({tyGenericInst, tyAlias}).kind == tySequence and
    (lit.len == 0 or
      lit.typ.skipTypes({tyGenericInst, tyAlias}).elementType.kind != tyEmpty and
      not isPy(lit.typ.skipTypes({tyGenericInst, tyAlias}).elementType))

proc strOf(e: var Emitter; o: string; n: PNode): string =
  ## A Nim string of the str `o`: its UTF-8 (a TypeError of another object).
  result = e.seqVar
  e.chk("__ntc_nstr_unbox(" & o & ", &" & result & ") < 0", n)

proc fromLibrary(e: Emitter; s: PSym): bool =
  ## Whether `s` is of Nim's library, which `callProc` gives what Python has.
  var m = s.owner
  while m != nil and m.kind != skModule: m = m.owner
  let home = e.homeFile(s)
  sfImportc notin s.flags and m != nil and home != e.ownFile and
    home notin e.run.modules and stubOf(home).len == 0

proc objMade(e: Emitter; n: PNode): bool =
  ## Whether `n`, a Nim string, is made as Python's str, an object: by
  ## prelude.nim's procs and Nim's library that it gives Python (`$x` of an
  ## object, `repr`), and in a tuple, a Nim object or a Python container,
  ## which holds it as one (see `isPyItem`).
  case n.kind
  of nkCallKinds:
    if n[0].kind != nkSym: return false
    let s = n[0].sym
    case s.magic
    of mEnumToStr: return true
    of mCharToStr: return e.ucs4(n[1])   # (a str's character, a code point)
    of mConStrStr:
      # (`o & "x"` of a Python object, which Nim converts: Python's `+`, as
      # the translator writes it)
      for i in 1 ..< n.len:
        var a = n[i]
        while a.kind in {nkHiddenStdConv, nkHiddenSubConv} and a.len == 2: a = a[1]
        if a.kind in {nkHiddenCallConv} + nkCallKinds and a.len == 2 and
            a[0].kind == nkSym and a[0].sym.kind == skConverter and isPy(a[1].typ):
          return true
      return false
    of mNone: discard
    else: return false
    if s.kind == skConverter: return false
    if fromPrelude(s): return true
    if s.name.s in ["toUpperAscii", "toLowerAscii"] and n.len == 2 and e.fromLibrary(s):
      return isPy(unwrapArg(n[1]).typ)   # (of a str: Python's, see `callProc`)
    return s.name.s in ["$", "repr"] and e.fromLibrary(s) and
      not (n.len == 2 and n[1].typ != nil and
           n[1].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias}).kind in
             {tyInt .. tyInt64, tyUInt .. tyUInt64, tyChar, tyBool, tyString, tyCstring})
  of nkBracketExpr:
    return isPy(n[0].typ)
  of nkHiddenDeref, nkDerefExpr:
    return n[0].typ != nil and n[0].typ.skipTypes({tyGenericInst, tyAlias}).kind in
      {tyVar, tyLent, tyPtr} and e.objMade(n[0])
  else: return false

proc nimvmElse(n: PNode): PNode =
  ## Of `when nimvm: ... else: b`, which Nim leaves to the code it makes,
  ## `b`, what runs; else nil.
  let c = if n.kind == nkWhenStmt and n.len == 2 and n[0].kind == nkElifBranch: n[0][0]
          else: nil
  if c != nil and (c.kind == nkIdent and c.ident.s == "nimvm" or
      c.kind == nkSym and c.sym.name.s == "nimvm") and n[1].kind == nkElse:
    n[1][0]
  else: nil

proc seqDepth(t: PType): int =
  ## How many seqs deep `t` is: a string's 1, a `seq[string]`'s 2.
  if not isCSeq(t): 0 elif isNStr(t): 1 else: 1 + seqDepth(seqItem(t))

proc seqCall(e: var Emitter; n: PNode; s: PSym): (bool, string) =
  ## A call of system's procs of seqs of C values (`newSeq[int](n)`, `==`,
  ## `$`, `contains`, `pop`, `s[^1]`, a slice).
  var first: PNode = nil
  if n.len > 1: first = seqArg(n[1])
  let onSeq = first != nil and constItems(first) == nil and isCSeq(first.typ)
  case s.name.s
  of "newSeq", "newSeqUninit":
    if isCSeq(n.typ) and n.len <= 2:
      let r = e.seqVar
      e.chk("__ntc_seq_new(&" & r & ", " & (if n.len == 2: e.expr(n[1]) else: "0") &
        ", " & e.itemSize(n.typ, n) & ") < 0", n)
      return (true, r)
  of "&":
    if isCSeq(n.typ) and n.len == 3:
      # (each a seq, or an item, of a seq of seqs a seq too)
      let d = seqDepth(n.typ)
      let a = if seqDepth(seqArg(n[1]).typ) == d: e.seqLv(n[1]) else: e.seqOne(n.typ, n[1])
      let b = if seqDepth(seqArg(n[2]).typ) == d: e.seqLv(n[2]) else: e.seqOne(n.typ, n[2])
      let r = e.seqVar
      e.chk("__ntc_seq_cat(&" & r & ", " & a & ", " & b & ", " & e.itemSize(n.typ, n) &
        ") < 0", n)
      return (true, r)
  of "==":
    if onSeq and n.len == 3:
      let k = e.seqHelpers(first.typ, n)
      let c = "__ntc_seqeq_" & k & "(" & e.seqLv(n[1]) & ", " & e.seqLv(n[2]) & ")"
      if not holdsObjs(first.typ): return (true, c)
      let r = e.cVar("int")   # (Python's `==` of each item, which may fail)
      e.ln r & " = " & c & ";"
      e.chk(r & " < 0", n)
      return (true, r)
  of "$":
    if onSeq and n.len == 2:
      return (true, e.objTmp("__ntc_seqstr_" & e.seqHelpers(first.typ, n) & "(" &
        e.seqLv(n[1]) & ")", n))
  of "contains":
    if onSeq and n.len == 3:
      let st = first.typ
      let c = "__ntc_seqhas_" & e.seqHelpers(st, n) & "(" & e.seqLv(n[1]) & ", " &
        (if ownsObjs(st): e.obj(n[2]) else: e.expr(n[2])) & ")"
      if not holdsObjs(st): return (true, c)
      let r = e.cVar("int")
      e.ln r & " = " & c & ";"
      e.chk(r & " < 0", n)
      return (true, r)
  of "add":
    if onSeq and n.len == 3 and seqDepth(seqArg(n[2]).typ) == seqDepth(first.typ):
      let st = first.typ
      e.chk("__ntc_seq_extend(&" & e.seqLv(n[1]) & ", " & e.seqLv(n[2]) & ", " &
        e.itemSize(st, n) & ") < 0", n)
      return (true, "")
  of "delete", "del":
    if onSeq and n.len == 3 and not isNStr(first.typ):
      # (system's, of an index: Nim's moves, as C's)
      e.chk("__ntc_seq_" & s.name.s & "(&" & e.seqLv(n[1]) & ", (Py_ssize_t)(" &
        e.expr(n[2]) & "), " & e.itemSize(first.typ, n) & ") < 0", n)
      return (true, "")
  of "insert":
    if onSeq and n.len == 4 and not isNStr(first.typ) and
        seqDepth(seqArg(n[2]).typ) < seqDepth(first.typ):
      # (room made at the index, the item put there: a copy, or taken over)
      let sv = e.seqLv(n[1])
      let k = e.cVar("Py_ssize_t")
      e.ln k & " = (Py_ssize_t)(" & e.expr(n[3]) & ");"
      e.chk("__ntc_seq_insert(&" & sv & ", " & k & ", " & e.itemSize(first.typ, n) & ") < 0", n)
      e.putItem("__NTC_ITEMS(" & e.cType(seqItem(first.typ), n) & ", " & sv & ")[" & k & "]",
        first.typ, n[2])
      return (true, "")
  of "pop":
    if onSeq and n.len == 2:
      let sv = e.seqLv(n[1])
      let k = e.cVar("Py_ssize_t")
      e.ln k & " = __ntc_seq_pop(&" & sv & ");"
      e.chk(k & " < 0", n)
      if ownsSeqs(first.typ):
        # (the item taken out, which the seq no longer has)
        let r = e.seqVar
        let at = "__NTC_ITEMS(__ntc_seq, " & sv & ")[" & k & "]"
        e.ln "__ntc_seq_move(&" & r & ", &" & at & ");"
        return (true, r)
      if ownsObjs(first.typ):
        # (its reference, which the seq no longer holds: None of nil)
        return (true, e.objTmp("__ntc_obj_take(&__NTC_ITEMS(PyObject *, " & sv & ")[" &
          k & "])", n))
      return (true, "__NTC_ITEMS(" & e.cType(n.typ, n) & ", " & sv & ")[" & k & "]")
  of "[]", "[]=":
    if onSeq and n.len in 3..4:
      let st = first.typ
      let sv = e.seqLv(n[1])
      var key = unwrapArg(n[2])
      while key.kind == nkStmtListExpr and key.len > 0: key = key[^1]   # (`..<`'s)
      if s.name.s == "[]" and key.kind in nkCallKinds and key[0].kind == nkSym and
          key[0].sym.name.s in ["..", "..<", "..^", "..<^"]:
        # (a slice: a copy of its items, `^k` from the end)
        let op = key[0].sym.name.s
        let a = e.seqIndex(sv, key[1])
        var b = e.seqIndex(sv, key[2])
        if op in ["..", "..^"]: b = "(" & b & " + 1)"
        if op in ["..^", "..<^"]: b = "(" & sv & ".len - (Py_ssize_t)(" & e.expr(key[2]) & "))" &
          (if op == "..^": " + 1" else: "")
        let r = e.seqVar
        e.chk("__ntc_seq_slice(&" & r & ", " & sv & ", " & a & ", " & b & ", " &
          e.itemSize(st, n) & ") < 0", n)
        return (true, r)
      if isBackwards(key) or key.typ != nil and
          key.typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64}:
        let at = e.seqAt(sv, e.seqIndex(sv, key), st, n)
        if s.name.s == "[]=":
          if ownsSeqs(st): e.seqAssign(at, seqItem(st), n[3])
          elif ownsObjs(st):
            # (a reference of its own, the one it had given back)
            e.ln "__NTC_SET(" & at & ", Py_XNewRef(" & e.obj(n[3]) & "));"
          else: e.ln at & " = " & e.expr(n[3]) & ";"
          return (true, "")
        # (Nim's `var` of an item: its address; an object's is the object,
        # a `PyObject *`, as `nkHiddenDeref` has it)
        return (true, if n.typ != nil and n.typ.kind == tyVar and not isPy(n.typ): "(&" & at & ")"
                      else: at)
  else: discard
  (false, "")

proc cmpFunc(e: var Emitter; t: PType; n: PNode): string =
  ## A C function of Nim's `system.cmp` of two items of `t` (by pointers):
  ## of numbers, chars, bools and enums `0` where they are equal, else `-1`
  ## where the first is less, else `1`; of Nim strings, their bytes'.
  let ct = e.cType(t, n)
  result = "__ntc_cmp_" & mangle(ct)
  if "cmp " & result in e.helpers: return
  let k = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  var body: string
  if isNStr(t):
    body = "  int c = __ntc_nstr_cmp(*(const __ntc_seq *)a, *(const __ntc_seq *)b);\n" &
      "  return (c > 0) - (c < 0);"
  elif k.kind in {tyBool, tyChar, tyInt .. tyUInt64, tyFloat .. tyFloat128, tyEnum}:
    body = "  " & ct & " x = *(const " & ct & " *)a, y = *(const " & ct & " *)b;\n" &
      "  return x == y ? 0 : x < y ? -1 : 1;"
  else: e.fail(n, "std/algorithm of `" & typeToString(t) & "` items is not done yet")
  e.helpers.incl "cmp " & result
  e.protos.add "static int " & result & "(const void *a, const void *b);"
  e.bodies.add "static int " & result & "(const void *a, const void *b) {\n" & body & "\n}"

proc algoCall(e: var Emitter; n: PNode; s: PSym): (bool, string) =
  ## std/algorithm's procs of C values that compare them as `system.cmp`
  ## does (none of a `cmp` of the module's): `sort`, `sorted`, `isSorted`,
  ## `binarySearch`, `lowerBound`, `upperBound`, `reverse` and `reversed`.
  let params = s.typ.n
  if params.len < 2 or not isOpenArray(params[1].typ) or isPy(params[1].typ): return
  let item = params[1].typ.skipTypes({tyGenericInst, tyAlias, tyVar, tySink}).elementType
  var given = ""   # (a `cmp` given: a C function of it, by pointers)
  var env = ""     # (and, of a closure, the closure: the function's last)
  for i in 2 ..< params.len:
    if params[i].typ.skipTypes(abstractVar).kind == tyProc:
      # (`sort(a, cmp, order)` and `sorted`: of items of any type, which
      # the sort moves; by a proc of the module's, or by a closure)
      if i != 2 or n.len != 4 or s.name.s notin ["sort", "sorted"]: return
      let ict = e.cType(item, n)
      var c = n[2]
      while c.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and c.len == 2: c = c[1]
      if c.kind == nkClosure and c.len == 2 and c[1].kind == nkNilLit: c = c[0]
      if c.kind == nkSym and c.sym.kind in {skProc, skFunc} and
          c.sym.typ.callConv != ccClosure and sfImportc notin c.sym.flags and
          c.sym.typ.n.len == 3 and not isPy(c.sym.typ.n[1].typ) and
          c.sym.id notin e.nestedOf:
        let fn = e.procName(c.sym)
        given = "__ntc_cmpby_" & mangle(fn)
        if "cmp " & given notin e.helpers:
          e.helpers.incl "cmp " & given
          e.protos.add "static int " & given & "(const void *a, const void *b);"
          e.bodies.add "static int " & given & "(const void *a, const void *b) {\n" &
            "  Py_ssize_t c = (Py_ssize_t)" & fn & "(*(const " & ict & " *)a, *(const " & ict &
            " *)b);\n" &
            # (one that may raise says so by -1 and the error set)
            (if c.sym.id in e.fallible: "  if (c == -1 && PyErr_Occurred()) return __NTC_CMP_ERR;\n"
             else: "") & "  return (c > 0) - (c < 0);\n}"
      elif n[2].typ.skipTypes(abstractInst + {tyAlias}).kind == tyProc and
          n[2].typ.skipTypes(abstractInst + {tyAlias}).callConv == ccClosure and
          not isPy(item):
        # (a closure, a lambda: its function, given its env last; every
        # closure may raise)
        env = e.obj(n[2])
        given = "__ntc_cmpclo_" & mangle(ict)
        if "cmp " & given notin e.helpers:
          e.helpers.incl "cmp " & given
          e.protos.add "static int " & given & "(const void *a, const void *b, void *ctx);"
          e.bodies.add "static int " & given & "(const void *a, const void *b, void *ctx) {\n" &
            "  __ntc_nclo *f = __NTC_NCLO((PyObject *)ctx);\n" &
            "  Py_ssize_t c = ((Py_ssize_t (*)(" & ict & ", " & ict & ", PyObject *))f->fn)(" &
            "*(const " & ict & " *)a, *(const " & ict & " *)b, f->env);\n" &
            "  if (c == -1 && PyErr_Occurred()) return __NTC_CMP_ERR;\n" &
            "  return (c > 0) - (c < 0);\n}"
      else: return
  proc sortCall(e: var Emitter; p, len, size, order: string): string =
    if env.len > 0:
      "__ntc_csortx(" & p & ", " & len & ", " & size & ", " & given & ", (void *)" & env & ", " & order & ")"
    else:
      "__ntc_csort(" & p & ", " & len & ", " & size & ", " &
        (if given.len > 0: given else: e.cmpFunc(item, n)) & ", " & order & ")"
  if given.len == 0 and
      item.skipTypes({tyGenericInst, tyAlias, tyDistinct}).kind in {tyArray, tyTuple, tyObject}:
    return
  let o = e.oaOf(n[1])
  let ct = e.cType(item, n)
  let sz = "sizeof(" & ct & ")"
  proc order(e: var Emitter; x: PNode): string =
    # (Nim's `SortOrder`: Descending 0, Ascending 1; as a factor, -1 or 1)
    "(2 * (int)(" & e.expr(x) & ") - 1)"
  proc key(e: var Emitter; x: PNode): string =
    let k = e.cVar(ct)
    e.ln k & " = " & e.expr(x) & ";"
    "&" & k
  case s.name.s
  of "sort":
    if n.len != (if given.len > 0: 4 else: 3): return
    let ord = e.order(n[^1])
    e.chk(e.sortCall(o & ".p", o & ".len", sz, ord) & " < 0", n)
    return (true, "")
  of "sorted":
    if n.len != (if given.len > 0: 4 else: 3) or not isCSeq(n.typ): return
    let r = e.seqVar
    e.chk("__ntc_seq_of(&" & r & ", " & o & ".p, " & o & ".len, 0, " & o & ".len, " &
      e.itemSize(n.typ, n) & ") < 0", n)
    let ord = e.order(n[^1])
    e.chk(e.sortCall("__NTC_OAP(" & r & ")", r & ".len", sz, ord) & " < 0", n)
    return (true, r)
  of "isSorted":
    if n.len != 3: return
    return (true, "__ntc_cis_sorted(" & o & ".p, " & o & ".len, " & sz & ", " &
      e.cmpFunc(item, n) & ", " & e.order(n[2]) & ")")
  of "binarySearch":
    if n.len != 3: return
    return (true, "__ntc_cbsearch(" & o & ".p, " & o & ".len, " & sz & ", " &
      e.cmpFunc(item, n) & ", " & e.key(n[2]) & ")")
  of "lowerBound", "upperBound":
    if n.len != 3: return
    return (true, "__ntc_cbound(" & o & ".p, " & o & ".len, " & sz & ", " & e.cmpFunc(item, n) &
      ", " & e.key(n[2]) & ", " & (if s.name.s == "upperBound": "1" else: "0") & ")")
  of "reverse":
    if n.len == 2:
      e.ln "__ntc_creverse(" & o & ".p, " & o & ".len, " & sz & ", 0, " & o & ".len - 1);"
    elif n.len == 4:
      e.chk("__ntc_creverse(" & o & ".p, " & o & ".len, " & sz & ", (Py_ssize_t)(" &
        e.expr(n[2]) & "), (Py_ssize_t)(" & e.expr(n[3]) & ")) < 0", n)
    else: return
    return (true, "")
  of "reversed":
    if n.len != 2 or not isCSeq(n.typ): return
    let r = e.seqVar
    e.chk("__ntc_seq_of(&" & r & ", " & o & ".p, " & o & ".len, 0, " & o & ".len, " &
      e.itemSize(n.typ, n) & ") < 0", n)
    e.ln "__ntc_creverse(__NTC_OAP(" & r & "), " & r & ".len, " & sz & ", 0, " & r & ".len - 1);"
    return (true, r)
  else: discard

proc strMagic(e: var Emitter; n: PNode; m: TMagic): tuple[done: bool, code: string] =
  ## Nim's magics of its strings, C's (a str's, of prelude.nim's, are Python's).
  proc lv(e: var Emitter; x: PNode): string =
    var x = x
    while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
    e.seqLv(x)
  proc isChar(x: PNode): bool =
    x.typ != nil and x.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar
  proc charOf(e: var Emitter; x: PNode): string =
    let c = e.cVar("char")
    e.ln c & " = " & e.expr(x) & ";"
    c
  result.done = true
  if m in {mSetLengthStr, mAppendStrCh, mAppendStrStr} and isNStr(n[1].typ):
    var dst = n[1]
    while dst.kind in {nkHiddenAddr, nkAddr} and dst.len == 1: dst = dst[0]
    if e.objMade(dst):
      # (of a string a tuple or an object holds, Python's str of it: changed
      # in a copy, which it then holds)
      let tmp = e.expr(dst)
      case m
      of mSetLengthStr:
        e.chk("__ntc_seq_setlen(&" & tmp & ", " & e.expr(n[2]) & ", 1) < 0", n)
      of mAppendStrCh:
        e.chk("__ntc_nstr_addc(&" & tmp & ", " & e.expr(n[2]) & ") < 0", n)
      else:
        let src = e.expr(n[2])
        e.chk("__ntc_nstr_adds(&" & tmp & ", __NTC_CSTR(" & src & "), " & src & ".len) < 0", n)
      e.setObj(e.exprRaw(dst), e.objTmp("__ntc_nstr_box(" & tmp & ")", n))
      return (true, "")
  case m
  of mLengthStr:
    if isNStr(n[1].typ): return (true, "(" & e.lv(n[1]) & ".len)")
    if n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyCstring:
      # (a `cstring`'s: C's, and 0 of nil, as Nim's)
      let c = e.cVar("const char *")
      e.ln c & " = " & e.expr(n[1]) & ";"
      return (true, "(" & c & " ? (Py_ssize_t)strlen(" & c & ") : 0)")
  of mSetLengthStr:
    if isNStr(n[1].typ):
      e.chk("__ntc_seq_setlen(&" & e.lv(n[1]) & ", " & e.expr(n[2]) & ", 1) < 0", n)
      return (true, "")
  of mNewString:
    if isNStr(n.typ):
      let r = e.seqVar
      e.chk("__ntc_seq_new(&" & r & ", " & e.expr(n[1]) & ", 1) < 0", n)
      return (true, r)
  of mNewStringOfCap:
    if isNStr(n.typ):
      let r = e.seqVar
      e.chk("__ntc_seq_setlen(&" & r & ", 0, 1) < 0", n)
      e.chk("__ntc_seq_reserve(&" & r & ", " & e.expr(n[1]) & ", 1) < 0", n)
      return (true, r)
  of mAppendStrCh:
    if isNStr(n[1].typ):
      let dst = e.lv(n[1])
      if e.ucs4(n[2]):
        # (a str's character, a code point: its UTF-8)
        e.chk("__ntc_nstr_addcp(&" & dst & ", " & e.expr(n[2]) & ") < 0", n)
      else: e.chk("__ntc_nstr_addc(&" & dst & ", " & e.expr(n[2]) & ") < 0", n)
      return (true, "")
  of mAppendStrStr:
    if isNStr(n[1].typ):
      let dst = e.lv(n[1])
      let src = e.expr(n[2])
      e.chk("__ntc_nstr_adds(&" & dst & ", __NTC_CSTR(" & src & "), " & src & ".len) < 0", n)
      return (true, "")
  of mConStrStr:
    if isNStr(n.typ) and not e.objMade(n):
      # (`a & b & c`: the bytes of each, in a string of their length)
      var parts: seq[(bool, string)]
      for i in 1 ..< n.len:
        if isChar(n[i]):
          parts.add (true, e.charOf(n[i]))
        else:
          var c = e.expr(n[i])
          if not c.allCharsInSet(IdentChars + {'.', '>', '-'}):
            let t = e.cVar("__ntc_seq")
            e.ln t & " = " & c & ";"
            c = t
          parts.add (false, c)
      var total: seq[string]
      for (ch, c) in parts: total.add(if ch: "1" else: c & ".len")
      let r = e.seqVar
      e.ln r & ".len = 0;"   # (of a loop's last turn, emptied)
      e.chk("__ntc_seq_reserve(&" & r & ", " & total.join(" + ") & ", 1) < 0", n)
      for (ch, c) in parts:
        if ch: e.ln "__ntc_nstr_addc(&" & r & ", " & c & ");"
        else: e.ln "__ntc_nstr_adds(&" & r & ", __NTC_CSTR(" & c & "), " & c & ".len);"
      return (true, r)
  of mEqStr, mLeStr, mLtStr:
    if isNStr(n[1].typ) and isNStr(n[2].typ):
      var marks = @[e.fn.lines.len]
      var codes = @[e.expr(n[1])]
      marks.add e.fn.lines.len
      codes.add e.expr(n[2])
      e.ordered([n[1], n[2]], codes, marks)
      if m == mEqStr: return (true, "__ntc_nstr_eq(" & codes[0] & ", " & codes[1] & ")")
      return (true, "(__ntc_nstr_cmp(" & codes[0] & ", " & codes[1] &
        (if m == mLeStr: ") <= 0)" else: ") < 0)"))
  of mStrToStr:
    if isNStr(n.typ) and isPy(n[1].typ):
      return (true, e.strOf(e.obj(n[1]), n))   # (`$s` of a str: its UTF-8)
  of mCharToStr:
    if isNStr(n.typ) and not e.ucs4(n[1]):
      let r = e.seqVar
      e.ln r & ".len = 0;"
      e.chk("__ntc_nstr_addc(&" & r & ", " & e.expr(n[1]) & ") < 0", n)
      return (true, r)
  of mBoolToStr:
    if isNStr(n.typ):
      return (true, "(" & e.expr(n[1]) & " ? " & e.strLit("true") & " : " &
        e.strLit("false") & ")")
  of mCStrToStr:
    if isNStr(n.typ):
      let r = e.seqVar
      e.chk("__ntc_nstr_of(&" & r & ", (const char *)" & e.expr(n[1]) & ", -1) < 0", n)
      return (true, r)
  else: discard
  result.done = false

proc magicCall(e: var Emitter; n: PNode; m: TMagic): string =
  template arg(i: int): string = e.expr(n[i])
  proc bin(e: var Emitter; op: string): string =
    var marks = @[e.fn.lines.len]
    var codes = @[e.expr(n[1])]
    marks.add e.fn.lines.len
    codes.add e.expr(n[2])
    e.ordered([n[1], n[2]], codes, marks)
    "(" & codes[0] & " " & op & " " & codes[1] & ")"
  if e.pyArith(n).len > 0:
    # (of an object Nim converts: Python's, as a C number)
    return e.unboxed(n.typ, e.obj(n), n)
  if m == mAppendSeqElem and n.len == 3 and isPy(n[1].typ):
    # (`xs.add x` of a seq of objects, a list: Python's append, of a copy
    # where Nim's is one)
    let item = if isPy(n[2].typ): e.stored(n[2], nil) else: e.obj(n[2])
    e.chk("PyList_Append(" & e.obj(n[1]) & ", " & item & ") < 0", n)
    return ""
  if m in {mEqI, mEqF64, mLtI, mLtF64, mLeI, mLeF64, mLtU, mLeU} and n.len == 3:
    proc unconverted(a: PNode): PNode =
      # (an object Nim converts to its number, by prelude.nim's converter)
      if a.kind == nkHiddenCallConv and a.len == 2 and isPy(a[1].typ): a[1] else: nil
    let (a, b) = (unconverted(n[1]), unconverted(n[2]))
    if a != nil or b != nil:
      # (Python's comparison of the object, as the translator writes it)
      let op = case m
        of mEqI, mEqF64: "Py_EQ"
        of mLtI, mLtF64, mLtU: "Py_LT"
        else: "Py_LE"
      let r = e.cVar("int")
      e.ln r & " = __ntc_cmp_bool(" & (if a != nil: e.obj(a) else: e.obj(n[1])) &
        ", " & (if b != nil: e.obj(b) else: e.obj(n[2])) & ", " & op & ");"
      e.chk(r & " < 0", n)
      return r
  if m in {mHigh, mLow} and n.len == 2 and isPy(n[1].typ) and
      n[1].typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent}).kind == tyVarargs:
    # (of `varargs` of objects or strings, Python's tuple: its last index)
    if m == mLow: return "((Py_ssize_t)0)"
    let k = e.cVar("Py_ssize_t")
    e.ln k & " = PyObject_Length(" & e.obj(n[1]) & ");"
    e.chk(k & " < 0", n)
    return "(" & k & " - 1)"
  if m == mSlice and isOpenArray(n.typ): return e.oaOf(n)
  if n.len > 1 and (isOpenArray(oaArg(n[1]).typ) or isOaSlice(oaArg(n[1]))):
    case m
    of mLengthOpenArray: return "(" & e.oaOf(n[1]) & ".len)"
    of mHigh: return "(" & e.oaOf(n[1]) & ".len - 1)"
    of mLow: return "((Py_ssize_t)0)"
    else: discard
  if m == mOpenArrayToSeq and n.len == 2 and isCSeq(n.typ):
    # (`@xs`: a seq of a copy of its items)
    let o = e.oaOf(n[1])
    return e.oaCopy(o, "0", o & ".len", n)
  block:
    let r = e.strMagic(n, m)
    if r.done: return r.code
  if n.len > 1 and (constItems(seqArg(n[1])) == nil or m == mArrToSeq) and
      (isCSeq(seqArg(n[1]).typ) or isCSeq(n.typ)):
    # (of a seq of C values: see `seqVar`)
    let st = if isCSeq(n.typ) and m in {mNewSeqOfCap, mArrToSeq}: n.typ
             else: seqArg(n[1]).typ
    case m
    of mLengthSeq, mLengthOpenArray: return "(" & e.seqLv(n[1]) & ".len)"
    of mHigh: return "(" & e.seqLv(n[1]) & ".len - 1)"
    of mLow: return "((Py_ssize_t)0)"
    of mNewSeq:
      e.chk("__ntc_seq_new(&" & e.seqLv(n[1]) & ", " & arg(2) & ", " & e.itemSize(st, n) &
        ") < 0", n)
      return ""
    of mNewSeqOfCap:
      let r = e.seqVar
      e.chk("__ntc_seq_reserve(&" & r & ", " & arg(1) & ", " & e.itemSize(st, n) & ") < 0", n)
      return r
    of mSetLengthSeq:
      e.chk("__ntc_seq_setlen(&" & e.seqLv(n[1]) & ", " & arg(2) & ", " &
        e.itemSize(st, n) & ") < 0", n)
      return ""
    of mAppendSeqElem:
      let sv = e.seqLv(n[1])
      let ct = e.cType(seqItem(st), n)
      if ownsSeqs(st) or ownsObjs(st):
        e.chk("__ntc_seq_reserve(&" & sv & ", " & sv & ".len + 1, " & e.itemSize(st, n) &
          ") < 0", n)
        e.putItem("__NTC_ITEMS(" & ct & ", " & sv & ")[" & sv & ".len]", st, n[2])
        e.ln sv & ".len++;"
        return ""
      let v = e.cVar(ct)
      e.ln v & " = " & arg(2) & ";"
      if e.ownsItems(seqItem(st)):
        # (a tuple or an object that holds strings, seqs or objects: the
        # seq's own copy of them, which it frees)
        e.chk("__ntc_seq_reserve(&" & sv & ", " & sv & ".len + 1, " & e.itemSize(st, n) &
          ") < 0", n)
        e.chk(e.elemOps(seqItem(st), n) & "_dup(&__NTC_ITEMS(" & ct & ", " & sv & ")[" &
          sv & ".len], &" & v & ") < 0", n)
        e.ln sv & ".len++;"
        return ""
      e.chk("__ntc_seq_reserve(&" & sv & ", " & sv & ".len + 1, sizeof(" & ct & ")) < 0", n)
      e.ln "__NTC_ITEMS(" & ct & ", " & sv & ")[" & sv & ".len++] = " & v & ";"
      return ""
    of mArrToSeq:
      var lit = n[1]
      while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
      let ct = e.cType(seqItem(st), n)
      let r = e.seqVar
      if lit.kind == nkBracket and (ownsSeqs(st) or ownsObjs(st)):
        # (each item put as it is made: a copy of a literal's, or the one
        # made here, taken over; an object, a reference of its own)
        e.chk("__ntc_seq_new(&" & r & ", " & $lit.len & ", " & e.itemSize(st, n) & ") < 0", n)
        for i, it in lit: e.putItem("__NTC_ITEMS(" & ct & ", " & r & ")[" & $i & "]", st, it)
      elif lit.kind == nkBracket and lit.len > 0 and e.ownsItems(seqItem(st)):
        # (tuples or objects that hold strings, seqs or objects: the seq's
        # own copy of each, which it frees, as `add` gives it)
        e.chk("__ntc_seq_new(&" & r & ", " & $lit.len & ", " & e.itemSize(st, n) & ") < 0", n)
        let v = e.cVar(ct)
        for i, it in lit:
          e.ln v & " = " & e.expr(it) & ";"
          e.chk(e.elemOps(seqItem(st), n) & "_dup(&__NTC_ITEMS(" & ct & ", " & r & ")[" &
            $i & "], &" & v & ") < 0", n)
      elif lit.kind == nkBracket:
        var items: seq[string]
        for it in lit: items.add e.expr(it)
        e.chk("__ntc_seq_new(&" & r & ", " & $items.len & ", sizeof(" & ct & ")) < 0", n)
        for i, it in items: e.ln "__NTC_ITEMS(" & ct & ", " & r & ")[" & $i & "] = " & it & ";"
      else:
        let a = lit.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
        if a.kind != tyArray: e.fail(n, "`@` of a `" & typeToString(a) & "` is not done yet")
        let len = e.arrayLen(a, n)
        # (the seq's own items: a copy of each string or seq, a reference
        # of each object, as its items' size has them copied)
        let isz = e.itemSize(st, n)
        e.chk("__ntc_seq_new(&" & r & ", " & $len & ", " & isz & ") < 0", n)
        if len > 0:
          e.chk("__ntc_seq_copyto(__NTC_ITEMS(char, " & r & "), " & e.expr(lit) & ", " &
            $len & ", " & isz & ") < 0", n)
      return r
    else: discard
  if m in {mIncl, mExcl, mCard, mEqSet, mLeSet, mLtSet, mPlusSet, mMulSet, mMinusSet, mInSet} and
      e.bigSet(n[1].typ) > 0 and not (m == mInSet and n[1].kind == nkCurly):
    # (of a big set, its bytes: see runtime.h)
    let st = n[1].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
    let size = $e.bigSet(st)
    case m
    of mIncl, mExcl:
      let k = e.cVar("Py_ssize_t")
      e.ln k & " = " & e.bigSetIndex(st, arg(2)) & ";"
      e.ln e.expr(n[1]) & ".b[" & k & " >> 3] " &
        (if m == mIncl: "|= (uint8_t)(1u << (" else: "&= (uint8_t)~(1u << (") & k & " & 7));"
      return ""
    of mInSet:
      let x = e.bigSetVar(n[1])
      return "__NTC_BSET_HAS(" & x & ".b, " & e.bigSetIndex(st, arg(2)) & ")"
    of mCard: return "__ntc_bset_card(" & e.bigSetVar(n[1]) & ".b, " & size & ")"
    of mEqSet:
      let (x, y) = (e.bigSetVar(n[1]), e.bigSetVar(n[2]))
      return "(memcmp(" & x & ".b, " & y & ".b, " & size & ") == 0)"
    of mLeSet, mLtSet:
      let (x, y) = (e.bigSetVar(n[1]), e.bigSetVar(n[2]))
      return "(__ntc_bset_le(" & x & ".b, " & y & ".b, " & size & ")" &
        (if m == mLtSet: " && memcmp(" & x & ".b, " & y & ".b, " & size & ") != 0" else: "") & ")"
    else:
      let (x, y) = (e.bigSetVar(n[1]), e.bigSetVar(n[2]))
      let r = e.cVar(e.cType(st, n))
      let op = if m == mPlusSet: "0" elif m == mMulSet: "1" else: "2"
      e.ln "__ntc_bset_op(" & r & ".b, " & x & ".b, " & y & ".b, " & size & ", " & op & ");"
      return r
  if m == mParseBiggestFloat and n.len == 3:
    # (system's, of an openArray of chars: runtime.h's, step for step)
    let o = e.oaOf(n[1])
    return "__ntc_parse_float(" & o & ".p, " & o & ".len, " & arg(2) & ")"
  if m == mDotDot and n.len == 3 and n.typ != nil and
      n.typ.skipTypes(abstractInst).kind == tyObject:
    # (`a .. b` as a value: system's `HSlice`, its `a` and `b`)
    let t = n.typ.skipTypes(abstractInst)
    var names: array[2, string]
    for f in t.n:
      if f.kind == nkSym and f.sym.name.s in ["a", "b"]:
        names[ord(f.sym.name.s == "b")] = memberName(n.typ, f.sym)
    let (a, b) = (e.cVar(e.cType(n[1].typ, n)), e.cVar(e.cType(n[2].typ, n)))
    e.ln a & " = " & arg(1) & ";"   # (the first, before the second runs)
    e.ln b & " = " & arg(2) & ";"
    return "((" & e.cType(n.typ, n) & "){." & names[0] & " = " & a & ", ." & names[1] &
      " = " & b & "})"
  case m
  of mAddI, mAddU, mAddF64: e.castTo(n.typ, e.bin("+"), n)
  of mSubI, mSubU, mSubF64: e.castTo(n.typ, e.bin("-"), n)
  of mMulI, mMulU, mMulF64: e.castTo(n.typ, e.bin("*"), n)
  of mDivI, mDivU, mDivF64: e.castTo(n.typ, e.bin("/"), n)
  of mModI, mModU: e.castTo(n.typ, e.bin("%"), n)
  of mBitandI: e.castTo(n.typ, e.bin("&"), n)
  of mBitorI: e.castTo(n.typ, e.bin("|"), n)
  of mBitxorI: e.castTo(n.typ, e.bin("^"), n)
  of mShlI: e.castTo(n.typ, e.bin("<<"), n)
  of mShrI:
    # Nim's `shr` is logical
    let u = "u" & e.cType(n[1].typ, n).replace("int", "int").strip
    discard u
    e.castTo(n.typ, "((" & (if isUnsigned(n[1].typ): e.cType(n[1].typ, n)
      else: "uint64_t") & ")" & arg(1) & " >> " & arg(2) & ")", n)
  of mAshrI: e.castTo(n.typ, e.bin(">>"), n)
  of mEqRef:
    if isPy(n[1].typ) and isPy(n[2].typ) and
        unwrapArg(n[1]).kind != nkNilLit and unwrapArg(n[2]).kind != nkNilLit:
      # (two objects: Python's `==`, as Cython's of its classes, which
      # calls the class's `__eq__`)
      let r = e.cVar("int")
      e.ln r & " = __ntc_cmp_bool(" & e.obj(n[1]) & ", " & e.obj(n[2]) & ", Py_EQ);"
      e.chk(r & " < 0", n)
      return r
    e.bin("==")
  of mEqI, mEqB, mEqCh, mEqEnum, mEqF64, mEqProc, mEqCString:
    e.bin("==")
  of mLeCh, mLtCh:
    # (Nim's `char` is 0 .. 255, where C's may be signed)
    "((unsigned char)(" & arg(1) & ")" & (if m == mLeCh: " <= " else: " < ") &
      "(unsigned char)(" & arg(2) & "))"
  of mLeI, mLeU, mLeF64, mLeEnum, mLeB, mLePtr: e.bin("<=")
  of mLtI, mLtU, mLtF64, mLtEnum, mLtB, mLtPtr: e.bin("<")
  of mAnd, mOr:
    # (what the right side takes to work out runs only when it is asked)
    let a = arg(1)
    let (lines, b) = e.capture(proc (e: var Emitter): string = e.expr(n[2]))
    if lines.len == 0:
      "(" & a & (if m == mAnd: " && " else: " || ") & b & ")"
    else:
      let t = e.cVar("int")
      e.ln t & " = " & a & ";"
      e.ln "if (" & (if m == mAnd: "" else: "!") & t & ") {"
      for l in lines: e.fn.lines.add "  " & l
      e.ln "  " & t & " = " & b & ";"
      e.ln "}"
      t
  of mXor: e.bin("!=")
  of mNot: "(!" & arg(1) & ")"
  of mUnaryMinusI, mUnaryMinusI64, mUnaryMinusF64:
    e.castTo(n.typ, "-" & arg(1), n)
  of mUnaryPlusI, mUnaryPlusF64: arg(1)
  of mBitnotI: e.castTo(n.typ, "~" & arg(1), n)
  of mOf:
    e.instanceCheck(n)
  of mIsNil:
    if isPy(n[1].typ): "(" & arg(1) & " == Py_None)"
    else: "(" & arg(1) & " == NULL)"
  of mSizeOf:
    let t = n[1].typ.skipTypes({tyTypeDesc})
    "sizeof(" & e.decl(t, "", n).strip & ")"
  of mOrd, mChr:
    if n[0].sym.magic == mOrd and e.ucs4(n[1]):
      e.castTo(n.typ, arg(1), n)   # (of a str's character: its code point, Python's `ord`)
    elif n[1].typ != nil and n[1].typ.skipTypes(abstractRange).kind == tyChar:
      e.castTo(n.typ, "(unsigned char)(" & arg(1) & ")", n)   # (0 .. 255, as Nim's)
    else: e.castTo(n.typ, arg(1), n)
  of mAbsI: e.castTo(n.typ, "llabs((long long)" & arg(1) & ")", n)
  of mAddr: "(&" & arg(1) & ")"
  of mHigh, mLow:
    # (of an array, or a constant seq: its last or first index)
    let (lo, hi) = e.arrayBounds(n[1])
    if hi >= lo - 1:
      return e.castTo(n.typ, cIntLit(if m == mHigh: hi else: lo), n)
    if n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyCstring:
      # (of a `cstring`: C's length of it)
      return if m == mLow: e.castTo(n.typ, "0", n)
             else: e.castTo(n.typ, "((Py_ssize_t)strlen(" & arg(1) & ") - 1)", n)
    # (of an integer or enum type: its last or first value)
    let t = n[1].typ.skipTypes({tyTypeDesc, tyGenericInst, tyAlias})
    if t.skipTypes(abstractRange).kind notin {tyInt .. tyUInt64, tyEnum, tyChar, tyBool}:
      e.fail(n, "`" & (if m == mHigh: "high" else: "low") & "` of a `" &
        typeToString(t) & "` is not done yet")
    let v = if m == mHigh: lastOrd(e.conf, t) else: firstOrd(e.conf, t)
    e.castTo(n.typ, cIntLit(toInt64(v)), n)
  of mIncl, mExcl:
    let st = n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    let place = e.expr(n[1])
    let bit = e.setBit(st, arg(2), n)
    e.ln place & (if m == mIncl: " |= " & bit else: " &= ~" & bit) & ";"
    ""
  of mCard:
    "__ntc_popcount((unsigned long long)" & arg(1) & ")"
  of mEqSet: "(" & arg(1) & " == " & arg(2) & ")"
  of mLeSet, mLtSet:
    # (a subset: no bit outside the other's; a proper one, not equal too)
    let (x, y) = (e.cVar(e.cType(n[1].typ, n)), e.cVar(e.cType(n[2].typ, n)))
    e.ln x & " = " & arg(1) & ";"   # (the first, before the second runs)
    e.ln y & " = " & arg(2) & ";"
    "((" & x & " & ~" & y & ") == 0" & (if m == mLtSet: " && " & x & " != " & y else: "") & ")"
  of mPlusSet: e.castTo(n.typ, "(" & arg(1) & " | " & arg(2) & ")", n)
  of mMulSet: e.castTo(n.typ, "(" & arg(1) & " & " & arg(2) & ")", n)
  of mMinusSet: e.castTo(n.typ, "(" & arg(1) & " & ~" & arg(2) & ")", n)
  of mInSet:
    if n[1].kind != nkCurly:
      # (of a set's value: its bit)
      let st = n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
      return "((" & arg(1) & " & " & e.setBit(st, arg(2), n) & ") != 0)"
    # (`x in {A, B .. C}`: of a set made where it is written)
    let x = e.cVar(e.cType(n[2].typ, n))
    e.ln x & " = " & arg(2) & ";"
    var conds: seq[string]
    for it in n[1]:
      if it.kind == nkRange:
        conds.add e.rangeTest(x, it, n[2].typ)
      else: conds.add x & " == " & e.expr(it)
    "(" & (if conds.len == 0: "0" else: conds.join(" || ")) & ")"
  of mAppendStrCh:
    # (`s.add c` of str: its one-character str added, as `&` makes it)
    var dst = n[1]
    while dst.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr}: dst = dst[0]
    let c = e.objTmp("PyUnicode_FromOrdinal(" & (if e.ucs4(n[2]): arg(2)
      else: "(unsigned char)(" & arg(2) & ")") & ")", n)
    let r = e.objTmp("PyNumber_InPlaceAdd(" & e.obj(dst) & ", " & c & ")", n)
    e.ln "__NTC_SET(" & e.expr(dst) & ", Py_NewRef(" & r & "));"
    ""
  of mAppendStrStr:
    # (`s &= t` of str: Python's `+=`)
    var dst = n[1]
    while dst.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr}: dst = dst[0]
    let r = e.objTmp("PyNumber_InPlaceAdd(" & e.obj(dst) & ", " & e.obj(n[2]) & ")", n)
    e.ln "__NTC_SET(" & e.expr(dst) & ", Py_NewRef(" & r & "));"
    ""
  of mEcho:
    # (`print` of the items' str, side by side)
    let items = bracketItems(n[1])
    let t = e.objVar
    var parts: seq[string]
    for it in items:
      let text = e.setText(it)   # (a set: as Nim writes it)
      parts.add(if text.len > 0: text else: e.obj(it))
    e.setObj(t, e.objTmp("PyTuple_Pack(" & $parts.len & (if parts.len > 0: ", " else: "") &
      parts.join(", ") & ")", n))
    e.chk("__ntc_echo(" & t & ") < 0", n)
    ""
  of mPred, mSucc:
    let by = if n.len > 2: arg(2) else: "1"
    if isBackwards(n[1]):
      # (of `^k`: `^(k-1)`, `^(k+1)`)
      return "((Py_ssize_t)(" & e.expr(backwardsOf(n[1])) & (if m == mPred: ") - " else: ") + ") & by & ")"
    e.castTo(n.typ, "(" & arg(1) & (if m == mPred: " - " else: " + ") & by & ")", n)
  of mMinI, mMaxI:
    let (a, b) = (e.cVar(e.cType(n.typ, n)), e.cVar(e.cType(n.typ, n)))
    e.ln a & " = " & arg(1) & ";"   # (the first, before the second runs)
    e.ln b & " = " & arg(2) & ";"
    # (Nim's: `if x <= y: x else: y`, and `if y <= x: x else: y`)
    (if m == mMinI: "(" & a & " <= " & b else: "(" & b & " <= " & a) & " ? " & a & " : " & b & ")"
  of mDefault, mZeroDefault:
    # (as prelude.nim has it: `pyEmpty`'s and `pyEmptyAs`'s containers are empty
    # ones, of what is declared; another object is None, and each of
    # Nim's `zeroDefault`, which is all zero)
    let t = n.typ
    if m == mDefault and builtinOf(t) in ["list", "dict", "set"]: e.made(n, t)
    elif isPy(t): "Py_None"
    elif isCSeq(t): "((__ntc_seq){0})"   # (an empty seq or string)
    elif t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
        {tyObject, tyTuple}:
      "((" & e.cType(t, n) & "){0})"
    elif t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyArray:
      "((" & e.decl(t, "", n).strip & "){0})"   # (`T [N]`, each item zero)
    else: e.castTo(t, "0", n)
  of mConStrStr:
    # `a & b & c`: Python's `+`, as the translator writes it: of `str`s, C's
    # join of them; of any other object, which Nim takes for a `str` (by
    # prelude.nim's converter), Python's `+`
    proc isStr(x: PNode): bool =
      var x = x
      while true:
        if x.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv, nkHiddenCallConv} and x.len == 2:
          x = x[1]
        elif x.kind in nkCallKinds and x.len == 2 and x[0].kind == nkSym and
            x[0].sym.kind == skConverter:
          x = x[1]
        else: break
      x.typ == nil or not isPy(x.typ) or builtinOf(x.typ) == "str"
    var allStr = true
    for i in 1 ..< n.len:
      if not isStr(n[i]): allStr = false
    let f = if allStr: "PyUnicode_Concat(" else: "PyNumber_Add("
    proc part(e: var Emitter; x: PNode): string =
      # (a character: a str of it, as `$c` is, not its number)
      var c = x
      while c.kind in {nkHiddenSubConv, nkHiddenStdConv, nkHiddenCallConv} and c.len == 2 and
          not (c.typ != nil and not isPy(c.typ) and c.typ.skipTypes(abstractRange).kind == tyChar):
        c = c[1]
      if c.typ != nil and not isPy(c.typ) and c.typ.skipTypes(abstractRange).kind == tyChar:
        let v = e.expr(c)
        e.objTmp("PyUnicode_FromOrdinal(" & (if e.ucs4(c): v else: "(unsigned char)(" & v & ")") & ")", x)
      else: e.obj(x)
    var acc = e.part(n[1])
    for i in 2 ..< n.len:
      acc = e.objTmp(f & acc & ", " & e.part(n[i]) & ")", n)
    acc
  of mLengthOpenArray, mLengthSeq, mLengthArray:
    let (lo, hi) = e.arrayBounds(n[1])
    if hi >= lo - 1 and not isPy(n[1].typ):
      return e.castTo(n.typ, cIntLit(hi - lo + 1), n)   # (an array's, known)
    if not isPy(n[1].typ): e.fail(n, "the length of a `" & typeToString(n[1].typ) &
      "` is not done yet")
    let t = e.cVar("Py_ssize_t")
    e.ln t & " = PyObject_Length(" & arg(1) & ");"
    e.chk(t & " < 0", n)
    t
  of mLengthStr:
    let t = e.cVar("Py_ssize_t")
    e.ln t & " = PyUnicode_GetLength(" & arg(1) & ");"
    e.chk(t & " < 0", n)
    t
  of mEqStr, mLeStr, mLtStr:
    let op = case m
             of mEqStr: "Py_EQ"
             of mLeStr: "Py_LE"
             else: "Py_LT"
    let t = e.cVar("int")
    e.ln t & " = PyObject_RichCompareBool(" & e.obj(n[1]) & ", " & e.obj(n[2]) &
      ", " & op & ");"
    e.chk(t & " < 0", n)
    t
  of mArrToSeq:
    # (`@[a, b]`, which prelude.nim converts to a `PyList`: a list of them)
    var items: seq[string]
    var lit = n[1]
    while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
    if lit.kind == nkBracket:
      # (a seq read into it is copied, as Nim's is)
      for it in lit: items.add(if isPy(it.typ): e.stored(it, nil) else: e.obj(it))
    else: e.fail(n, "`@` of no literal is not done yet")
    let r = e.objTmp("PyList_New(" & $items.len & ")", n)
    for i, it in items:
      e.setNew("PyList", r, i, it)
    r
  of mStrToStr: arg(1)
  of mCharToStr:
    # (a character's str: of a str's `Py_UCS4`, or of a C `char`)
    # (and of strutils' `toUpperAscii` or `toLowerAscii` of either, its kind)
    let c = e.expr(n[1])
    e.objTmp("PyUnicode_FromOrdinal(" & (if e.ucs4(n[1]):
      c else: "(unsigned char)(" & c & ")") & ")", n)
  of mBoolToStr:
    e.objTmp("PyObject_Str(" & e.obj(n[1]) & ")", n)
  of mEnumToStr:
    # (Nim's: a field's name, or the string it is given; of no field, its
    # number and "(invalid data!)")
    let et = n[1].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
    if et.kind != tyEnum or et.n == nil:
      e.fail(n, "`$` of this enum is not done yet")
    let first = toInt64(firstOrd(e.conf, et))
    let count = toInt64(lastOrd(e.conf, et)) - first + 1
    var names = newSeq[string](int(min(count, 4096)))
    var holey = count > 4096
    for f in et.n:
      if f.kind != nkSym: continue
      let text = if f.sym.ast != nil and f.sym.ast.kind in {nkStrLit .. nkTripleStrLit}:
                   f.sym.ast.strVal
                 else: f.sym.name.s
      let at = f.sym.position - first
      if at in 0 ..< names.len: names[at] = text
    for it in names:
      if it.len == 0: holey = true
    if holey and count > 4096:
      e.fail(n, "`$` of an enum this sparse is not done yet")
    # (the module's own strs, made when it starts)
    var strs: seq[string]
    for it in names: strs.add(if it.len == 0: "NULL" else: e.konst('s', it))
    e.objTmp("__ntc_enum_str((long long)(" & e.expr(n[1]) & ") - " & $first &
      "LL, (PyObject *const[]){" & strs.join(", ") & "}, " & $count & ")", n)
  of mNew:
    # (`new(x)` of Nim's `ref` of an object that is no class: a box of the
    # runtime's, an object Python counts, which frees what it holds)
    var x = n[1]
    while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
    let t = x.typ.skipTypes({tyVar})
    if n.len == 2 and isNimException(t):
      # (of an exception of Nim's, `new(result)` of a `ref IOError`:
      # Python's, of no arguments yet)
      e.setObj(e.exprRaw(x), e.objTmp("PyObject_CallNoArgs(" & e.excClass(t, n) & ")", n))
      return ""
    if n.len != 2 or not e.refBoxed(t):
      e.fail(n, "`new` of `" & typeToString(t) & "` is not done yet")
    let item = t.skipTypes(abstractInst + {tyAlias}).elementType
    let o = e.objTmp("__ntc_ref_new(&" & e.elemOps(item, n) & ")", n)
    e.boxDefaults(o, item, n)
    e.setObj(e.exprRaw(x), o)
    ""
  of mEnsureMove: e.expr(n[1])   # (`ensureMove(x)`: `x`, which C copies or not)
  of mMove:
    # (`move(x)`: a seq's or a string's items taken, `x` left empty; of
    # another, its value, which `x` keeps, a copy)
    var x = n[1]
    while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
    if isCSeq(x.typ) and not e.objMade(x):
      let r = e.seqVar
      e.ln "__ntc_seq_move(&" & r & ", &" & e.seqLv(x) & ");"
      r
    else: e.expr(x)
  of mSwap:
    # (`swap(a, b)`: each takes what the other has and owns, as it is)
    proc place(e: var Emitter; x: PNode): string =
      var x = x
      while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
      if isCSeq(x.typ): e.seqLv(x) else: e.expr(x)
    let (a, b) = (e.place(n[1]), e.place(n[2]))
    let t = n[1].typ.skipTypes({tyVar})
    e.ln "{ " & e.decl(t, "__ntc_sw", n) & " = " & a & "; " & a & " = " & b & "; " &
      b & " = __ntc_sw; }"
    ""
  else: e.fail(n, "no C yet for Nim's `" & $m & "`")

proc fromPrelude(s: PSym): bool =
  ## Whether `s` is one of prelude.nim's, the checker's declarations of Python
  ## and C, which have no body: each has its C here.
  var o = s.owner
  while o != nil and o.kind != skModule: o = o.owner
  o != nil and o.name.s in ["prelude", "pyalgorithm"]

proc pragmaArg(s: PSym; name: string): PNode =
  ## The value of the pragma `name: value` that `s` has, or nil.
  if s.ast == nil or s.ast.len <= pragmasPos: return nil
  for p in s.ast[pragmasPos]:
    if p.kind == nkExprColonExpr and p[0].kind in {nkSym, nkIdent} and
        (if p[0].kind == nkSym: p[0].sym.name.s else: p[0].ident.s) == name:
      return p[1]

proc noRaise(s: PSym): bool =
  ## `{.raises: [].}`, said of `s`.
  let r = pragmaArg(s, "raises")
  r != nil and r.kind == nkBracket and r.len == 0

proc bytesOf(lit: PNode): string =
  ## The bytes of a string literal given as bytes: its own, as Nim reads
  ## them (a raw one's backslashes too).
  lit.strVal

proc preludeName(n: PNode): string =
  ## The name of prelude.nim's proc that `n` calls, or "".
  if n.kind in nkCallKinds and n[0].kind == nkSym and fromPrelude(n[0].sym):
    n[0].sym.name.s
  else: ""

proc pyValue(e: var Emitter; n: PNode): string =
  ## An argument as an object: `toPy(x)` and `pyArg(x)` are `x`.
  var a = unwrapArg(n)
  while preludeName(a) in ["toPy", "pyArg"] and a.len == 2: a = unwrapArg(a[1])
  e.obj(a)

proc typeOfArg(e: var Emitter; n: PNode): PNode =
  ## `x` of `type(x)`, Python's builtin of one argument (where the proc has
  ## no import of its own named `type`), else nil.
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and n.len == 2: n = n[1]
  if preludeName(n) != "pyCall" or n.len != 3: return nil
  var f = n[1]
  while f.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
      f.len == 2: f = f[1]
  if preludeName(f) != "pyBuiltin" or f[1].kind notin {nkStrLit .. nkTripleStrLit} or
      f[1].strVal != "type": return nil
  if e.fn.sym != nil and (e.sourceLine(e.fn.sym.info), "type") in e.importedIn: return nil
  let items = bracketItems(n[2])
  if items.len == 1 and preludeName(items[0]) == "pyArg": items[0][1] else: nil

proc builtinObj(e: var Emitter; name: string; n: PNode): string =
  ## Python's builtin `name`, as `builtins.name`, which the translator
  ## writes `name`: the proc's own import of that name, where it has one,
  ## as Python finds it first.
  if e.fn.sym != nil and (e.sourceLine(e.fn.sym.info), name) in e.importedIn:
    let (module, orig) = e.localPyImports[name]
    let m = e.objTmp("__ntc_import_mod(" & e.konst('n', module) & ")", n)
    return e.objTmp("__ntc_import_from(" & m & ", " & e.konst('n', orig) & ")", n)
  # (a borrowed reference, as Cython's: the module's own, kept)
  let t = e.cVar("PyObject *")
  e.ln t & " = __ntc_builtin_at(&" & e.konst('B', name) & ", " & e.konst('n', name) & ");"
  e.chk("!" & t, n)
  t

const floatOps = {"PyNumber_Add(#1, #2)": " + ", "PyNumber_Subtract(#1, #2)": " - ",
  "PyNumber_Multiply(#1, #2)": " * ", "PyNumber_TrueDivide(#1, #2)": " / "}.toTable

proc cNumber(t: PType): int =
  ## 1 for a C integer, 2 for a C float, 0 for any other type.
  if t == nil: return 0
  case t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
  of tyInt .. tyInt64, tyUInt .. tyUInt64: 1
  of tyFloat .. tyFloat64: 2
  else: 0

proc chosen(n: PNode): bool =
  ## Whether `n` is what a `when` chose, a statement list of empties and
  ## its value (prelude.nim's `C(x)`: a conversion, or the class's call).
  if n.kind != nkStmtListExpr or n.len == 0: return false
  for i in 0 ..< n.len - 1:
    if n[i].kind != nkEmpty: return false
  true

proc peeled(n: PNode): PNode =
  ## `n` without Nim's conversions of one object type to another.
  result = n
  while result.kind in {nkHiddenSubConv, nkHiddenStdConv} and result.len == 2 and
      isPy(result.typ) and isPy(result[1].typ) or
      chosen(result):
    # (and of what a `when` chose: prelude.nim's `C(x)`, a conversion or a call)
    result = result[^1]

proc floatArg(n: PNode): PNode =
  ## `x` of `PyFloat(x)`, Python's `float(x)` of a C number; or nil.
  var n = n
  while chosen(n): n = n[^1]
  if n.kind in nkCallKinds and n.len == 3 and n[0].kind == nkSym and
      n[0].sym.name.s == "pyMadeBy" and
      typeToString(n.typ.skipTypes({tyAlias, tyGenericInst})) == "PyFloat" and
      preludeName(n[2]) == "pyCall":
    let items = bracketItems(n[2][2])
    if items.len == 1 and preludeName(items[0]) == "pyArg" and
        cNumber(unwrapArg(items[0][1]).typ) > 0:
      return unwrapArg(items[0][1])

proc floatShape(n: PNode): int =
  ## 2 for a float that Python makes of C numbers alone (`float(x)`, and
  ## `+ - * /` of one and a C number), as a C double computes it too; 1
  ## for a C integer; 0 for any other.
  let n = peeled(n)
  if not isPy(n.typ): return cNumber(n.typ)
  if floatArg(n) != nil: return 2
  if n.kind in nkCallKinds and n.len == 3 and n[0].kind == nkSym:
    let p = pragmaArg(n[0].sym, "capi")
    if p != nil and p.kind in {nkStrLit .. nkTripleStrLit} and p.strVal in floatOps:
      let a = floatShape(n[1])
      let b = floatShape(n[2])
      if a > 0 and b > 0 and max(a, b) == 2: return 2
  0

proc floatOf(e: var Emitter; n: PNode): string =
  ## The C double of `n`, of `floatShape` > 0: each operand in Python's
  ## order, each operation a statement of its own (C fuses none of them).
  let n = peeled(n)
  var x = if isPy(n.typ): floatArg(n) else: n
  result = e.cVar("double")
  if x != nil:
    e.ln result & " = (double)(" & e.expr(x) & ");"
    return
  let a = e.floatOf(n[1])
  let b = e.floatOf(n[2])
  let op = floatOps[pragmaArg(n[0].sym, "capi").strVal]
  if op == " / ":
    e.chk("(" & b & " == 0 && (PyErr_SetString(PyExc_ZeroDivisionError, " &
      "\"division by zero\"), 1))", n)
  e.ln result & " = " & a & op & b & ";"

proc capiCall(e: var Emitter; n: PNode; s: PSym; pattern: string): string =
  ## A call of one of prelude.nim's procs that says its C (`{.capi: ...}`).
  var pattern = pattern
  if pattern == "__ntc_nim_new(#1)" and n.len == 2:
    # (`new(C)` of a class of this module's: its tp_new, called at once)
    let c = e.classValue(n[1].typ)
    if c != nil and c.home == e.modName:
      pattern = "__ntc_new_" & c.mang & "((PyTypeObject *)#1, NULL, NULL)"
      let proto = "static PyObject *__ntc_new_" & c.mang &
        "(PyTypeObject *, PyObject *, PyObject *);"
      if proto notin e.protos: e.protos.add proto
  if s.name.s == "contains" and n.len == 3:
    # (`k in d` of a dict or set: its own, with no look at its type, as
    # Cython's of a typed one)
    var d = n[1]
    while d.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv, nkHiddenCallConv} and
        d.len == 2: d = d[1]   # (and prelude.nim's `toPy` of a `str`)
    let lit = e.constSet(d)
    case strAsPy(d.typ)
    of "dict": pattern = "PyDict_Contains(#1, #2)"
    of "set", "frozenset":
      pattern = if lit.len > 0: "PySet_Contains(" & lit & ", #2)"
                else: "PySet_Contains(#1, #2)"
    of "str": pattern = "__ntc_str_contains(#1, #2)"
    else: discard
  if s.name.s == "mod" and n.len == 3 and pattern == "PyNumber_Remainder(#1, #2)":
    # (of two C floats, which prelude.nim's converter made objects: Nim's `mod`,
    # C's `fmod`, whose sign is the dividend's)
    var (a, b) = (n[1], n[2])
    while a.kind in {nkHiddenCallConv, nkHiddenStdConv, nkHiddenSubConv} and a.len == 2: a = a[1]
    while b.kind in {nkHiddenCallConv, nkHiddenStdConv, nkHiddenSubConv} and b.len == 2: b = b[1]
    if not isPy(a.typ) and not isPy(b.typ) and kindOf(a.typ) == kFloat and
        kindOf(b.typ) in {kFloat, kInt}:
      let c = "fmod((double)(" & e.expr(a) & "), (double)(" & e.expr(b) & "))"
      return (if isPy(n.typ): e.objTmp("PyFloat_FromDouble(" & c & ")", n) else: c)
  if s.name.s in ["div", "mod"] and n.len == 3 and
      pattern in ["PyNumber_FloorDivide(#1, #2)", "PyNumber_Remainder(#1, #2)"] and
      not isPy(n[2].typ) and n[2].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
        {tyInt .. tyInt64, tyUInt8 .. tyUInt32}:
    # (an object by a C integer: an exact int's in C, as Cython's)
    return e.objTmp("__ntc_divmod_ll(" & e.obj(n[1]) & ", (long long)(" & e.expr(n[2]) &
      "), " & (if s.name.s == "mod": "1" else: "0") & ")", n)
  if s.name.s == "[]" and n.len == 3 and pattern == "PyObject_GetItem(#1, #2)":
    # (`d[k]` of a dict: its own lookup, as Cython's of a typed one)
    var d = n[1]
    while d.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv} and d.len == 2: d = d[1]
    if builtinOf(d.typ) == "dict": pattern = "__ntc_dict_getitem(#1, #2)"
  var code = ""
  var i = 0
  while i < pattern.len:
    let ch = pattern[i]
    if ch in {'#', '$'} and i + 1 < pattern.len and pattern[i + 1] in Digits:
      var k = 0
      inc i
      while i < pattern.len and pattern[i] in Digits:
        k = k * 10 + (ord(pattern[i]) - ord('0'))
        inc i
      if k >= n.len: e.fail(n, "`" & pattern & "` names no argument " & $k)
      let a = n[k]
      if ch == '#': code.add e.obj(a)
      else:
        let c = e.expr(a)
        # (`^1`: Python's -1)
        if typeToString(a.typ.skipTypes({tyVar})) == "BackwardsIndex":
          code.add "(-(" & c & "))"
        else: code.add c
    else:
      code.add ch
      inc i
  let ret = s.typ.returnType
  if noRaise(s): return code
  if isPy(ret) or isNStr(ret):   # (a Nim string's: its str, see `objMade`)
    if pragmaArg(s, "capiBorrowed") != nil: e.objTmp("Py_XNewRef(" & code & ")", n)
    else: e.objTmp(code, n)
  elif ret.isVoid:
    e.chk(code & " < 0", n)
    ""
  elif ret.skipTypes(abstractRange).kind == tyBool:
    let t = e.cVar("int")
    e.ln t & " = " & code & ";"
    e.chk(t & " < 0", n)
    t
  else:
    let t = e.cVar(e.cType(ret, n))
    e.ln t & " = " & code & ";"
    e.chk(t & " == " & e.castTo(ret, "-1", n) & " && PyErr_Occurred()", n)
    t

proc made(e: var Emitter; n: PNode; t: PType = nil): string =
  ## `PyList()` and the like: a new, empty builtin (of type `t`, or `n`'s).
  let t = if t != nil: t else: n.typ
  case builtinOf(t)
  of "list": e.objTmp("PyList_New(0)", n)
  of "dict": e.objTmp("PyDict_New()", n)
  of "set": e.objTmp("PySet_New(NULL)", n)
  of "tuple": e.objTmp("PyTuple_New(0)", n)
  else:
    # (`C.name(args)` of a class: what it gives is not known)
    e.fail(n, "a new `" & typeToString(t) & "` is not done yet")

type DynArg = object
  kind: char      ## 'p' positional, 'k' keyword, '*' `*x`, '%' `**x`
  name: string    ## a keyword's
  value: string   ## the object

proc builtinMethod(e: var Emitter; recv: PNode; o, name: string; items: seq[PNode];
                   args: seq[DynArg]; n: PNode): string

proc strLitOf(n: PNode): PNode =
  ## The string literal `n` is, through the conversions that made it an
  ## object; nil of any other.
  var x = n
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
      x.len == 2: x = x[1]
  if x.kind in {nkStrLit .. nkTripleStrLit}: x else: nil

proc dynArgs(e: var Emitter; n: PNode; bytesLits = false): seq[DynArg] =
  ## The arguments a dynamic call passes (each a `pyArg`, `pyKwArg`,
  ## `pyStarArg` or `pyStarKwArg`), as objects; of `bytesLits`, a string
  ## literal's as bytes (a bytes method's, which takes no str).
  proc value(e: var Emitter; x: PNode): string =
    let lit = if bytesLits: strLitOf(x) else: nil
    if lit != nil: e.konst('b', bytesOf(lit)) else: e.obj(x)
  for a in bracketItems(n):
    let c = unwrapArg(a)
    case preludeName(c)
    of "pyArg": result.add DynArg(kind: 'p', value: e.value(c[1]))
    of "pyKwArg":
      result.add DynArg(kind: 'k', name: c[1].strVal, value: e.value(c[2]))
    of "pyStarArg": result.add DynArg(kind: '*', value: e.obj(c[1]))
    of "pyStarKwArg": result.add DynArg(kind: '%', value: e.obj(c[1]))
    else: e.fail(a, "a dynamic call's argument of no carrier")

proc fastCall(e: var Emitter; f, self, name: string; args: seq[DynArg];
              n: PNode): string =
  ## A function of Python's library that C has the same of, called with its
  ## arguments by position (`os.fspath(x)`, `get_ident()` of `from
  ## py/threading import get_ident`): C's call, as Python's makes it. ""
  ## for any other.
  var path = ""
  if f.len == 0 and self in e.pyModuleVars: path = e.pyModuleVars[self] & "." & name
  elif f.startsWith("__ntc_py_"):
    for local, (module, member) in e.pyImports:
      if "__ntc_py_" & mangle(local) == f: path = module & "." & member
  if path.len == 0: return ""
  var vals: seq[string]
  for a in args:
    if a.kind != 'p': return ""
    vals.add a.value
  case path
  of "os.fspath":
    if vals.len == 1: return e.objTmp("PyOS_FSPath(" & vals[0] & ")", n)
  of "os.fsencode":
    if vals.len == 1: return e.objTmp("__ntc_fsencode(" & vals[0] & ")", n)
  of "threading.get_ident":
    if vals.len == 0:
      return e.objTmp("PyLong_FromUnsignedLong(PyThread_get_thread_ident())", n)
  of "weakref.ref":
    if vals.len in 1 .. 2:
      return e.objTmp("PyWeakref_NewRef(" & vals[0] & ", " &
        (if vals.len == 2: vals[1] else: "NULL") & ")", n)
  else: discard
  ""

proc dynCall(e: var Emitter; f, self, name: string; args: seq[DynArg];
             n: PNode): string =
  ## A call of the object `f`, or of `self`'s method `name` (`f` empty).
  let fast = e.fastCall(f, self, name, args, n)
  if fast.len > 0: return fast
  var plain = true
  for a in args:
    if a.kind in {'*', '%'}: plain = false
  if not plain:
    # (`f(a, *b, c=d, **e)`: its arguments gathered in a tuple and a dict)
    let callee = if f.len > 0: f
                 else: e.objTmp("PyObject_GetAttr(" & self & ", " &
                   e.konst('n', name) & ")", n)
    let list = e.objTmp("PyList_New(0)", n)
    var kw = "NULL"
    for a in args:
      case a.kind
      of 'p': e.chk("PyList_Append(" & list & ", " & a.value & ") < 0", n)
      of '*':
        discard e.objTmp("PySequence_InPlaceConcat(" & list & ", " & a.value &
          ")", n)
      else:
        if kw == "NULL": kw = e.objTmp("PyDict_New()", n)
        if a.kind == 'k':
          e.chk("PyDict_SetItem(" & kw & ", " & e.konst('n', a.name) & ", " &
            a.value & ") < 0", n)
        else: e.chk("PyDict_Update(" & kw & ", " & a.value & ") < 0", n)
    return e.objTmp("__ntc_call_star(" & callee & ", " & list & ", " & kw &
      ")", n)
  var vals: seq[string]
  var names: seq[string]
  if f.len == 0: vals.add self
  for a in args:
    if a.kind == 'p': vals.add a.value
  for a in args:
    if a.kind == 'k':
      vals.add a.value
      names.add e.konst('n', a.name)
  let nargs = vals.len - names.len
  # (a class of the module's that its own vectorcall makes: that, called,
  # not found through the type)
  var call = "PyObject_Vectorcall"
  for c in e.classes:
    if f.len > 0 and f == c.tyVar and e.vecNew(c):
      call = "__ntc_vc_" & c.mang
      let proto = "static PyObject *" & call &
        "(PyObject *, PyObject *const *, size_t, PyObject *);"
      if proto notin e.protos: e.protos.add proto
  if vals.len == 0:
    return e.objTmp(if call == "PyObject_Vectorcall": "PyObject_CallNoArgs(" & f & ")"
                    else: call & "(" & f & ", NULL, 0, NULL)", n)
  let kwnames =
    if names.len == 0: "NULL"
    else: e.objTmp("PyTuple_Pack(" & $names.len & ", " & names.join(", ") &
      ")", n)
  inc e.fn.tmps
  let v = "__ntc_va" & $e.fn.tmps
  e.ln "{ PyObject *" & v & "[] = {" & vals.join(", ") & "};"
  inc e.fn.ind
  let r =
    if f.len > 0:
      e.objTmp(call & "(" & f & ", " & v & ", " & $nargs & ", " & kwnames & ")", n)
    else:
      e.objTmp("PyObject_VectorcallMethod(" & e.konst('n', name) & ", " & v &
        ", " & $nargs & ", " & kwnames & ")", n)
  dec e.fn.ind
  e.ln "}"
  r

proc attrName(s: string): string =
  ## Python's name of an attribute: `=x`, one of its special names, is
  ## `__x__`.
  if s.len > 1 and s[0] == '=': "__" & s[1 .. ^1] & "__" else: s

proc shownName(e: Emitter; s: PSym): string =
  ## What Python calls `s`, a def proc, in its messages: its class's name
  ## of it, or of the module's own that the checker renamed in an import
  ## cycle (`whichIn0`), the source's (`__getattr__` of `=getattrIn0`).
  let src = e.sourceName(s.name.s)
  if src != s.name.s: attrName(src) else: attrName(pyMethodName(s))

proc resultOf(e: var Emitter; call: string; s: PSym; n: PNode): string

proc classMethodCall(e: var Emitter; n: PNode; c: ClassInfo): string =
  ## `C.m(self, args)` of a class of the run's: the method `m` of `C`'s,
  ## by its function, as Cython calls it (not the object's own), or "".
  var impl: PSym = nil
  for i, slot in c.slots:
    if slot.name.s == n[2].strVal: impl = c.impls[i]
  if impl == nil: return ""
  let items = bracketItems(n[3])
  let params = impl.typ.n
  if items.len != params.len - 1: return ""
  for it in items:
    if preludeName(it) != "pyArg": return ""   # (a keyword's, `*args`)
  var args: seq[string]
  for j, it in items:
    let a = unwrapArg(it[1])
    let t = params[j + 1].typ
    if isPy(t) or isPy(a.typ) == false: args.add e.expr(a)
    else: args.add e.unboxed(t, e.obj(a), n)
  if e.run.isCpdef(impl): args.add "0"
  let home = e.homeFile(impl)
  let f = if home == e.ownFile: e.procName(impl) else: e.importedProc(impl, home)
  let r = e.resultOf(f & "(" & args.join(", ") & ")", impl, n)
  let ret = impl.typ.returnType
  if ret == nil or ret.isVoid: "Py_None"
  elif isPy(ret): r
  else: e.box(ret, r, n)

const boolObjEnd = " ? Py_True : Py_False)"

proc boolObj(c: string): string =
  ## Python's bool of the C value `c`, a borrowed reference (to an immortal
  ## object), which `unbox` takes `c` of again.
  "(" & c & boolObjEnd

proc knownMethod(e: var Emitter; recv: PNode; o, name: string; items: seq[PNode];
                 args: seq[DynArg]; n: PNode): string =
  ## `o.name(args)` of a str or a dict that C does in one call, as Cython
  ## has them (and the C backend did): of a subclass, its own method. Its
  ## result an object; "" for any other.
  for a in args:
    if a.kind != 'p': return ""
  var nodes: seq[PNode]
  for it in items:
    let c = unwrapArg(it)
    nodes.add(if preludeName(c) == "pyArg": unwrapArg(c[1]) else: c)
  proc isStr(i: int): bool = strAsPy(nodes[i].typ) == "str"
  proc lit(i: int): string =
    (if nodes[i].kind in {nkStrLit .. nkTripleStrLit}: "1" else: "0")
  let nm = e.konst('n', name)
  case strAsPy(recv.typ)
  of "str":
    case name
    of "startswith", "endswith":
      if args.len != 1 or not isStr(0): return ""
      let t = e.cVar("int")
      e.ln t & " = __ntc_str_tailmatch(" & o & ", " & args[0].value & ", " & lit(0) & ", " &
        (if name == "startswith": "-1" else: "1") & ", " & nm & ");"
      e.chk(t & " < 0", n)
      boolObj(t)
    of "find", "rfind", "count":
      if args.len != 1 or not isStr(0): return ""
      let t = e.cVar("Py_ssize_t")
      e.ln t & " = __ntc_str_find(" & o & ", " & args[0].value & ", " & lit(0) & ", " &
        (case name
         of "find": "1"
         of "rfind": "-1"
         else: "0") & ", " & nm & ");"
      e.chk(t & " == -2", n)
      e.objTmp("PyLong_FromSsize_t(" & t & ")", n)
    of "removeprefix", "removesuffix":
      if args.len != 1: return ""
      e.objTmp("__ntc_any_affix(" & o & ", " & args[0].value & ", " &
        (if name == "removeprefix": "-1" else: "1") & ", " & nm & ")", n)
    of "replace":
      if args.len != 2 or not isStr(0) or not isStr(1): return ""
      e.objTmp("__ntc_str_replace(" & o & ", " & args[0].value & ", " & args[1].value &
        ", " & nm & ")", n)
    of "join":
      if args.len != 1: return ""
      e.objTmp("__ntc_str_joinm(" & o & ", " & args[0].value & ", " & nm & ")", n)
    of "split":
      if args.len > 1 or args.len == 1 and not isStr(0): return ""
      e.objTmp("__ntc_str_split(" & o & ", " & (if args.len == 0: "NULL" else: args[0].value) &
        ", " & nm & ")", n)
    else: ""
  of "":
    # (an object of no type nimext knows: an exact str's in C, any other's
    # its own method, by name, as `dynCall` has it)
    case name
    of "startswith", "endswith", "find", "rfind", "count", "removeprefix",
        "removesuffix":
      if args.len != 1: return ""
      let (f, dir) = case name
        of "startswith": ("tailmatch", "-1")
        of "endswith": ("tailmatch", "1")
        of "find": ("find", "1")
        of "rfind": ("find", "-1")
        of "count": ("find", "0")
        of "removeprefix": ("affix", "-1")
        else: ("affix", "1")
      e.objTmp("__ntc_any_" & f & "(" & o & ", " & args[0].value & ", " & dir & ", " &
        nm & ")", n)
    of "replace":
      if args.len != 2: return ""
      e.objTmp("__ntc_any_replace(" & o & ", " & args[0].value & ", " & args[1].value &
        ", " & nm & ")", n)
    of "join":
      if args.len != 1: return ""
      e.objTmp("__ntc_any_join(" & o & ", " & args[0].value & ", " & nm & ")", n)
    of "split":
      if args.len > 1: return ""
      e.objTmp("__ntc_any_split(" & o & ", " & (if args.len == 0: "NULL" else: args[0].value) &
        ", " & nm & ")", n)
    else: ""
  of "dict":
    if name != "get" or args.len notin 1 .. 2: return ""
    e.objTmp("__ntc_dict_get(" & o & ", " & args[0].value & ", " &
      (if args.len == 2: args[1].value else: "NULL") & ", " & nm & ")", n)
  else: ""

proc newCall(e: var Emitter; n: PNode; c: ClassInfo): string =
  ## ``C.`=new`(C, args)`` of a class of the run's that has no `=new` of
  ## its own: its `tp_new`, as Cython calls it, not `__new__` found by
  ## name; or "".
  if attrName(n[2].strVal) != "__new__": return ""
  for s in e.run.procs:
    if s.name.s == "=new":
      let (owner, _) = e.staticOf(s)
      var b = c
      while b != nil:
        if b == owner: return ""
        b = b.base
  let items = bracketItems(n[3])
  if items.len == 0: return ""
  for it in items:
    if preludeName(it) != "pyArg": return ""   # (a keyword's, `*args`)
  if e.classValue(unwrapArg(items[0][1]).typ) != c: return ""
  let t = e.obj(n[1])
  var rest: seq[string]
  for it in items[1 .. ^1]: rest.add e.obj(unwrapArg(it[1]))
  let a = if rest.len == 0: "__ntc_empty_tuple"
    else: e.objTmp("PyTuple_Pack(" & $rest.len & ", " & rest.join(", ") & ")", n)
  let f = if c.home == e.modName: "__ntc_new_" & c.mang
    else: "((newfunc)PyType_GetSlot((PyTypeObject *)" & t & ", Py_tp_new))"
  e.objTmp(f & "((PyTypeObject *)" & t & ", " & a & ", NULL)", n)

proc callMethod(e: var Emitter; n: PNode): string =
  ## `o.name(args)`: Python's method call (of a `list`, `append` is C's).
  let c = e.classValue(n[1].typ)
  if c != nil:
    let r = e.classMethodCall(n, c)
    if r.len > 0: return r
    let made = e.newCall(n, c)
    if made.len > 0: return made
  let o = e.obj(n[1])
  let name = attrName(n[2].strVal)
  # (of bytes, a literal is bytes, but to `decode`, whose are str)
  let args = e.dynArgs(n[3], builtinOf(n[1].typ) in ["bytes", "bytearray"] and
    name != "decode")
  let r = e.builtinMethod(n[1], o, name, bracketItems(n[3]), args, n)
  if r.len > 0: return r
  e.dynCall("", o, name, args, n)

const strToStr = ["capitalize", "casefold", "center", "expandtabs", "format",
  "format_map", "join", "ljust", "lower", "lstrip", "removeprefix",
  "removesuffix", "replace", "rjust", "rstrip", "strip", "swapcase", "title",
  "translate", "upper", "zfill"]
  ## the methods of a str that give a str (of a `str`, not of a subclass)

proc madeStr(recv: PNode): bool =
  ## Whether `recv` is what a str's method gives that gives a str, of a
  ## `str` or of one such (`s.strip().lower()`): a str, where it is of a
  ## `str` and not of a subclass's own method.
  var r = recv
  while true:
    if r.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
        r.len == 2: r = r[1]
    elif r.kind == nkStmtListExpr and r.len > 0 and
        r.sons[0 ..< ^1].allIt(it.kind == nkEmpty): r = r[^1]
    else: break
  r.kind in nkCallKinds and r.len >= 3 and r[0].kind == nkSym and
    r[0].sym.name.s == "pyCallMethod" and r[2].kind in {nkStrLit .. nkTripleStrLit} and
    attrName(r[2].strVal) in strToStr and
    (strAsPy(r[1].typ) == "str" or madeStr(r[1]))

proc builtinMethod(e: var Emitter; recv: PNode; o, name: string; items: seq[PNode];
                   args: seq[DynArg]; n: PNode): string =
  ## `o.name(args)` of a str, list, dict, set, bytes or tuple: C's of those
  ## C does in one call, or its type's own method, as Cython calls it; ""
  ## for any other object.
  if name == "append" and builtinOf(recv.typ) == "list" and args.len == 1 and
      args[0].kind == 'p':
    e.chk("PyList_Append(" & o & ", " & args[0].value & ") < 0", n)
    return "Py_None"
  let known = e.knownMethod(recv, o, name, items, args, n)
  if known.len > 0: return known
  var bt = strAsPy(recv.typ)
  if bt.len == 0 and madeStr(recv):
    # (what `s.strip()` gives: a str, whose own method is called where it
    # is one, as the type's below checks; not C's of `knownMethod`, which
    # takes it to be one)
    bt = "str"
  var positional = true
  for a in args:
    if a.kind != 'p': positional = false
  if name == "add" and bt == "set" and args.len == 1 and positional:
    # (as `append` of a list: C's, as Cython's)
    e.chk("PySet_Add(" & o & ", " & args[0].value & ") < 0", n)
    return "Py_None"
  if name in ["sort", "reverse"] and bt == "list" and args.len == 0:
    e.chk((if name == "sort": "PyList_Sort(" else: "PyList_Reverse(") & o & ") < 0", n)
    return "Py_None"
  const types = {"str": ('s', "PyUnicode_Type"), "list": ('l', "PyList_Type"),
    "dict": ('d', "PyDict_Type"), "set": ('S', "PySet_Type"),
    "bytes": ('b', "PyBytes_Type"), "tuple": ('t', "PyTuple_Type")}.toTable
  if bt in types and positional:
    # (a method of a builtin's: its type's own, taken as the module starts,
    # called of the object where it is of that type, as Cython calls it; a
    # subclass's by its name)
    let (code, tp) = types[bt]
    let um = e.konst('U', code & name)
    var vals = @[o]
    for a in args: vals.add a.value
    inc e.fn.tmps
    let v = "__ntc_va" & $e.fn.tmps
    e.ln "{ PyObject *" & v & "[] = {" & vals.join(", ") & "};"
    inc e.fn.ind
    let r = e.objTmp("__ntc_call_meth(" & um & ", &" & tp & ", " & e.konst('n', name) &
      ", " & v & ", " & $vals.len & ", NULL)", n)
    dec e.fn.ind
    e.ln "}"
    return r
  ""

proc literal(e: var Emitter; n: PNode): string =
  ## `pyLit(PyList(), [items])`: a list, set or dict of its items (a dict's
  ## keys and values in turn).
  let items = bracketItems(n[2])
  var vals: seq[string]
  for it in items: vals.add e.pyValue(it)
  case builtinOf(n.typ)
  of "list":
    result = e.objTmp("PyList_New(" & $vals.len & ")", n)
    for i, v in vals:
      e.setNew("PyList", result, i, v)
  of "set":
    result = e.objTmp("PySet_New(NULL)", n)
    for v in vals: e.chk("PySet_Add(" & result & ", " & v & ") < 0", n)
  of "tuple": result = e.packTuple(vals, n)
  of "dict":
    result = e.objTmp("PyDict_New()", n)
    for i in countup(0, vals.high - 1, 2):
      e.chk("PyDict_SetItem(" & result & ", " & vals[i] & ", " & vals[i + 1] &
        ") < 0", n)
  else: e.fail(n, "a literal of a `" & typeToString(n.typ) & "`")

proc format(e: var Emitter; n: PNode): string =
  ## An f-string, `pyFormat(text, [values])`: its text read again for each
  ## value's conversion (`!r`) and format (`:>4`).
  let text = n[1].strVal
  let parts = bracketItems(n[2])
  var pieces: seq[string]
  var digitsOf: Table[string, string]
  var lit = ""
  var k = 0
  var i = 0
  # (Of a text that is ASCII, one call of `PyUnicode_FromFormat` writes
  # it: the text between, a C integer's digits, and each object's str or
  # repr, with no object made for each and no tuple of them to join.)
  let direct = text.allCharsInSet({'\x01' .. '\x7e'})
  var fmtText = ""
  var fmtArgs: seq[string]
  proc flush(e: var Emitter) =
    if lit.len > 0:
      if direct: fmtText.add lit.replace("%", "%%")
      else: pieces.add e.konst('s', lit)
    lit = ""
  while i < text.len:
    let ch = text[i]
    if ch in {'{', '}'} and i + 1 < text.len and text[i + 1] == ch:
      lit.add ch
      i += 2
    elif ch == '{':
      # (as prelude.nim's `fstring` reads it)
      var depth = 0
      var stop, close = -1
      var quote = '\0'
      var j = i + 1
      while j < text.len:
        let c = text[j]
        if quote != '\0':
          if c == quote: quote = '\0'
        elif c in {'\'', '"'}: quote = c
        elif c in {'(', '['}: inc depth
        elif c == '{':
          inc depth
        elif c in {')', ']'}: dec depth
        elif c == '}':
          if depth == 0:
            close = j
            break
          dec depth
        elif depth == 0 and stop < 0 and (c == ':' or (c == '!' and
            j + 2 < text.len and text[j + 1] in {'r', 's', 'a'} and
            text[j + 2] in {'}', ':'})):
          stop = j
        inc j
      if close < 0 or k >= parts.len: e.fail(n, "an f-string that is not read")
      let expr = text[i + 1 ..< (if stop >= 0: stop else: close)]
      if expr.strip.endsWith("="): lit.add expr   # (`{x=}`: its text, then its value)
      var conv = "0"
      var spec = ""
      if stop >= 0:
        var rest = text[stop ..< close]
        if rest.startsWith("!"):
          conv = "'" & rest[1] & "'"
          rest = rest[2 .. ^1]
        if rest.startsWith(":"): spec = rest[1 .. ^1]
      if '{' in spec: e.fail(n, "a format made of values is not done yet")
      e.flush
      let outer = e.fmtText
      e.fmtText = expr   # (what `dotBefore` and `parenAfter` read in it)
      var a = unwrapArg(parts[k])
      while preludeName(a) in ["toPy", "pyArg"] and a.len == 2: a = unwrapArg(a[1])
      let ik = if isPy(a.typ): tyNone
               else: a.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
      if ik in {tyInt .. tyInt64, tyUInt .. tyUInt64} and conv in ["0", "'s'"] and
          spec in ["", "d"]:
        # (a C integer's digits, as Cython writes them: no int object)
        if direct:
          # (its value now, in the order it is written, held for the call)
          let unsigned = ik in {tyUInt .. tyUInt64}
          var c = e.expr(a)
          if a.kind != nkSym:
            let held = e.cVar(if unsigned: "unsigned long long" else: "long long")
            e.ln held & " = " & c & ";"
            c = held
          fmtText.add(if unsigned: "%llu" else: "%lld")
          fmtArgs.add (if unsigned: "(unsigned long long)(" else: "(long long)(") & c & ")"
          e.fmtText = outer
          inc k
          i = close + 1
          continue
        let f = if ik in {tyUInt .. tyUInt64}: "__ntc_str_of_ull((unsigned long long)("
                else: "__ntc_str_of_ll((long long)("
        let c = f & e.expr(a) & "))"
        # (a variable's again is its str again: nothing runs in between)
        let again = if a.kind == nkSym: digitsOf.getOrDefault(c) else: ""
        if again.len > 0: pieces.add again
        else:
          pieces.add e.objTmp(c, n)
          if a.kind == nkSym: digitsOf[c] = pieces[^1]
      elif direct and spec.len == 0 and conv in ["'s'", "'r'"]:
        # (`{x!s}`, `{x!r}`: Python's str or repr of it, as the call writes)
        fmtText.add(if conv == "'s'": "%S" else: "%R")
        fmtArgs.add e.pyValue(parts[k])
      else:
        let v = e.pyValue(parts[k])
        let piece = e.objTmp("__ntc_format(" & v & ", " & conv & ", " &
          (if spec.len > 0: e.konst('s', spec) else: "NULL") & ")", n)
        if direct:
          fmtText.add "%U"
          fmtArgs.add piece
        else: pieces.add piece
      e.fmtText = outer
      inc k
      i = close + 1
    else:
      lit.add ch
      inc i
  e.flush
  if direct:
    if fmtArgs.len == 0: return e.konst('s', fmtText.replace("%%", "%"))
    if fmtText == "%U": return fmtArgs[0]   # (one value's text: itself)
    return e.objTmp("PyUnicode_FromFormat(" & cstr(fmtText) & ", " & fmtArgs.join(", ") & ")", n)
  if pieces.len == 0: return e.konst('s', "")
  if pieces.len == 1 and pieces[0].startsWith("__ntc_o"): return pieces[0]
  let t = e.packTuple(pieces, n)
  e.objTmp("PyUnicode_Join(" & e.konst('s', "") & ", " & t & ")", n)

proc yieldFrom(e: var Emitter; n: PNode)

proc itemIndex(e: var Emitter; n: PNode): string =
  ## A C index of a key that is a C integer, or `^k`; else "".
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv} and n.len == 2: n = n[1]
  if isBackwards(n):
    let k = backwardsOf(n)
    if isPy(k.typ): return ""
    return "(-(Py_ssize_t)(" & e.expr(k) & "))"
  if n.typ == nil or isPy(n.typ) or
      n.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind notin
        {tyInt .. tyInt64, tyUInt .. tyUInt32}:
    return ""
  "((Py_ssize_t)(" & e.expr(n) & "))"

proc cSlice(e: var Emitter; src, key: PNode): string =
  ## `src[a..b]` of a str, list, tuple or bytes, by C bounds, as Cython
  ## slices one; else "".
  let kind = case builtinOf(src.typ)
             of "str": 1
             of "list": 2
             of "tuple": 3
             of "bytes": 4
             else: 0
  var n = key
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv} and n.len == 2 or
      n.kind == nkStmtListExpr and n.len == 2 and n[0].kind == nkEmpty:
    n = n[^1]   # (and the checker's `(; a ..< b)`)
  if kind == 0 or n.kind notin nkCallKinds or n.len != 3 or n[0].kind != nkSym or
      n[0].sym.name.s notin ["..", "..<"]:
    return ""
  var incl = n[0].sym.name.s == ".."
  var hiNode = n[2]
  if incl and hiNode.kind in nkCallKinds and hiNode.len >= 2 and
      hiNode[0].kind == nkSym and hiNode[0].sym.magic in {mPred, mSucc} and
      (hiNode.len == 2 or hiNode[2].kind in {nkIntLit .. nkInt64Lit} and hiNode[2].intVal == 1):
    incl = false
    hiNode = hiNode[1]
  # (each bound a C number, or `^k`; `..^k` of no constant `k` stays Python's)
  var hk = hiNode
  while hk.kind in {nkHiddenStdConv, nkHiddenSubConv} and hk.len == 2: hk = hk[1]
  if incl and isBackwards(hk) and backwardsOf(hk).kind notin {nkIntLit .. nkInt64Lit}:
    return ""
  let lo = e.itemIndex(n[1])
  if lo.len == 0: return ""
  var hi: string
  if isBackwards(hk) and incl and backwardsOf(hk).intVal == 1: hi = "PY_SSIZE_T_MAX"
  else:
    hi = e.itemIndex(hiNode)
    if hi.len == 0: return ""
    if incl: hi = "(" & hi & " + 1)"
  e.objTmp("__ntc_cslice(" & e.obj(src) & ", " & $kind & ", " & lo & ", " & hi & ")", key)

proc bytesAt(e: var Emitter; n: PNode): string =
  ## `b[i]` of bytes by a C index, as a C int (Cython's); else "".
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv} and n.len == 2: n = n[1]
  if n.kind notin nkCallKinds or n.len != 3 or n[0].kind != nkSym or
      n[0].sym.name.s != "[]" or not fromPrelude(n[0].sym) or builtinOf(n[1].typ) != "bytes":
    return ""
  let i = e.itemIndex(n[2])
  if i.len == 0: return ""
  let v = e.cVar("long")
  e.ln v & " = __ntc_bytes_at(" & e.obj(n[1]) & ", " & i & ");"
  e.chk(v & " == -1 && PyErr_Occurred()", n)
  v

proc indexKey(e: var Emitter; n: PNode): string =
  ## The object of a Python key: `^k` is `-k`, `a..b` and `a..<b` slices
  ## as the translator writes them (`..^1` to the end).
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv} and n.len == 2: n = n[1]
  if isBackwards(n):
    return e.objTmp("PyLong_FromSsize_t(-(Py_ssize_t)(" & e.expr(backwardsOf(n)) & "))", n)
  if n.kind in nkCallKinds and n.len == 3 and n[0].kind == nkSym and
      n[0].sym.name.s in ["..", "..<"]:
    var incl = n[0].sym.name.s == ".."
    var hiNode = n[2]
    # (`a ..< b` is `a .. pred(b)`, and `a ..< ^k` is `a .. succ(^k)`)
    if incl and hiNode.kind in nkCallKinds and hiNode.len >= 2 and
        hiNode[0].kind == nkSym and hiNode[0].sym.magic in {mPred, mSucc} and
        (hiNode.len == 2 or hiNode[2].kind in {nkIntLit .. nkInt64Lit} and hiNode[2].intVal == 1):
      incl = false
      hiNode = hiNode[1]
    proc constBound(e: var Emitter; b: PNode; hi: bool): string =
      # (a literal's: a constant, or "")
      var b = b
      var sign = 1
      if isBackwards(b):
        b = backwardsOf(b)
        sign = -1
        if hi and incl and b.kind in {nkIntLit .. nkInt64Lit} and b.intVal == 1:
          return "__ntc_none"
      while b.kind in {nkHiddenStdConv, nkHiddenSubConv} and b.len == 2: b = b[1]
      if b.kind notin {nkIntLit .. nkInt64Lit} or b.typ == nil or isPy(b.typ) or
          b.typ.skipTypes(abstractRange).kind notin {tyInt .. tyInt64}:
        return ""
      if not hi and sign == 1 and b.intVal == 0:
        return "__ntc_none"   # (`0..`: from the start, as the translator's `[:`)
      e.konst('i', $(sign * b.intVal + (if hi and incl: 1 else: 0)))
    let (clo, chi) = (e.constBound(n[1], false), e.constBound(hiNode, true))
    if clo.len > 0 and chi.len > 0:
      # (`0..^1` and the like: a slice made once, as the module starts, as
      # Cython makes one)
      let key = "L" & clo & "," & chi
      if key notin e.consts:
        e.consts[key] = "__ntc_k" & $e.consts.len
        e.constDefs.add "{&" & e.consts[key] & ", 'L', (const char *)(PyObject **[]){&" &
          clo & ", &" & chi & "}, 2},"
      return e.consts[key]
    proc bound(e: var Emitter; b: PNode; hi: bool): string =
      let c = e.constBound(b, hi)
      if c.len > 0: return c
      if isBackwards(b):
        let k = backwardsOf(b)
        if hi and incl and k.kind in {nkIntLit .. nkInt64Lit} and k.intVal == 1:
          return "__ntc_none"   # (`..^1`: to the end)
        let off = if hi and incl: " + 1" else: ""
        return e.objTmp("PyLong_FromSsize_t(-(Py_ssize_t)(" & e.expr(k) & ")" & off & ")", b)
      if isPy(b.typ): return e.obj(b)
      let off = if hi and incl: " + 1" else: ""
      e.objTmp("PyLong_FromSsize_t((Py_ssize_t)(" & e.expr(b) & ")" & off & ")", b)
    let (lo, hi) = (e.bound(n[1], false), e.bound(hiNode, true))
    return e.objTmp("PySlice_New(" & lo & ", " & hi & ", NULL)", n)
  e.obj(n)

proc cMember(e: var Emitter; n: PNode): string =
  ## `x in (A, B)` of a C number and a literal tuple of C numbers, each a
  ## literal or a name (nothing runs to make them), as Cython has it: C's
  ## tests, not a tuple; else "".
  const numbers = {tyInt .. tyUInt64, tyFloat .. tyFloat128, tyChar, tyEnum, tyBool}
  proc cNum(t: PType): bool =
    t != nil and not isPy(t) and t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in numbers
  if n.len != 3 or not cNum(n[2].typ): return ""
  var lit = n[1]
  while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
      lit.len == 2:
    lit = lit[1]
  if lit.kind notin {nkTupleConstr, nkBracket, nkPar} or lit.len == 0: return ""
  for it in lit:
    var v = it
    while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2: v = v[1]
    if not cNum(it.typ) or v.kind notin {nkCharLit .. nkFloat128Lit, nkSym} or
        v.kind == nkSym and v.sym.kind notin {skVar, skLet, skConst, skParam, skForVar,
          skResult, skEnumField}:
      return ""
  let x = e.cVar(e.cType(n[2].typ, n))
  e.ln x & " = " & e.expr(n[2]) & ";"
  var conds: seq[string]
  for it in lit: conds.add x & " == " & e.expr(it)
  "(" & conds.join(" || ") & ")"

proc cRange(e: var Emitter; key: PNode): (string, string)
proc unpackTo(e: var Emitter; name: string; typ: PType; value: PNode; n: PNode)
proc preludeCall(e: var Emitter; n: PNode; s: PSym): string =
  if s.name.s == "pyUnpack" and n.len == 2 and fromPrelude(s) and n.typ != nil and
      n.typ.skipTypes({tyGenericInst, tyAlias, tySink}).kind == tyTuple:
    # (an object unpacked where it is not a declaration's whole value, a
    # branch of the `if` that is: into a tuple of the function's)
    let name = e.tmp
    e.unpackTo(name, n.typ, n, n)
    return name
  if s.name.s == "addInt" and n.len == 3 and isNStr(n[1].typ) and fromPrelude(s) and
      not e.objMade(seqArg(n[1])):
    # (prelude.nim's, of a small unsigned: its digits, after the string's)
    e.chk("__ntc_nstr_addull(&" & e.seqLv(n[1]) & ", (unsigned long long)(" & e.expr(n[2]) &
      ")) < 0", n)
    return ""
  if s.name.s in ["sort", "sorted"] and n.len == 4 and s.typ.n.len == 4 and
      isOpenArray(s.typ.n[1].typ) and not isPy(s.typ.n[1].typ):
    # (pyalgorithm.nim's of a seq and a `cmp` that is a proc)
    let (done, code) = e.algoCall(n, s)
    if done: return code
    e.fail(n, "`" & s.name.s & "` by this `cmp` is not done yet: name a proc of the module's")
  template arg(i: int): string = e.expr(n[i])
  if s.name.s == "pyCpuEndian" and n.len == 1:
    # `cpuEndian`: Nim's own `const` would fold to the translating host's
    # byte order, so the checker calls this instead; the C compiler's own
    # host decides, from Python's `PY_BIG_ENDIAN` (`<Python.h>`, which
    # runtime.h includes).
    return "(PY_BIG_ENDIAN ? " & e.enumValue(n.typ, ord(bigEndian), n) &
      " : " & e.enumValue(n.typ, ord(littleEndian), n) & ")"
  if s.name.s == "pyAssertions" and n.len == 1:
    return "__ntc_assertions_on()"   # (see runtime.h)
  if s.name.s == "pyAssertFailed" and n.len == 2:
    # (`assert c, msg`: Python's AssertionError, of the message if any)
    var lit = n[1]
    while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
    if lit.kind in {nkStrLit .. nkTripleStrLit} and lit.strVal.len == 0:
      e.ln "PyErr_SetNone(PyExc_AssertionError);"
    else: e.ln "PyErr_SetObject(PyExc_AssertionError, " & e.obj(n[1]) & ");"
    e.ln e.failGoto(n) & ";"
    return ""
  if s.name.s == "pyExcClass" and n.len == 2:
    return e.excClass(n[1].typ, n[1])   # (the class, which is not let go)
  if s.name.s == "pyExcMade" and n.len == 3:
    # (an exception made of the class with the arguments, as Python's call)
    var vals: seq[string]
    for a in bracketItems(n[2]): vals.add e.pyValue(a)
    let cls = e.excClass(n[1].typ, n[1])
    if vals.len == 0: return e.objTmp("PyObject_CallNoArgs(" & cls & ")", n)
    inc e.fn.tmps
    let v = "__ntc_va" & $e.fn.tmps
    e.ln "{ PyObject *" & v & "[] = {" & vals.join(", ") & "};"
    inc e.fn.ind
    result = e.objTmp("PyObject_Vectorcall(" & cls & ", " & v & ", " &
      $vals.len & ", NULL)", n)
    dec e.fn.ind
    e.ln "}"
    return
  if s.name.s == "yieldFrom":
    e.yieldFrom(n)
    return ""
  if n.len >= 2 and builtinOf(n[1].typ) == "str" and
      s.name.s in ["high", "[]", "cmp", "contains"]:
    # (prelude.nim's of a `PyStr`: Python's, as the translator writes them)
    case s.name.s
    of "high":
      let t = e.cVar("Py_ssize_t")
      e.ln t & " = PyUnicode_GetLength(" & e.obj(n[1]) & ");"
      e.chk(t & " < 0", n)
      return "(" & t & " - 1)"
    of "[]":
      if n.len == 3 and not isPy(n.typ): return e.strAt(n[1], n[2], n)
      if n.len == 3:
        let r = e.cSlice(n[1], n[2])
        if r.len > 0: return r
        return e.objTmp("PyObject_GetItem(" & e.obj(n[1]) & ", " & e.indexKey(n[2]) & ")", n)
    of "cmp":
      let r = e.cVar("int")
      e.ln r & " = __ntc_cmp3(" & e.obj(n[1]) & ", " & e.obj(n[2]) & ");"
      e.chk(r & " == -2", n)
      return r
    of "contains":
      if n.len == 3: return e.capiCall(n, s, "__ntc_str_contains(#1, #2)")
    else: discard
  if s.name.s == "contains" and n.len == 3 and isNStr(n[1].typ):
    # (`c in s` of a Nim string: of its bytes)
    return "__ntc_nstr_hasc(" & e.expr(n[1]) & ", " & e.expr(n[2]) & ")"
  if s.name.s == "add" and n.len == 3 and builtinOf(n[1].typ) == "list":
    # (Nim's `add` takes its item over: a list, a copy, where Nim's is)
    let item = if isPy(n[2].typ): e.stored(n[2], nil) else: e.obj(n[2])
    e.chk("PyList_Append(" & e.obj(n[1]) & ", " & item & ") < 0", n)
    return ""
  if s.name.s in ["=@=", "!@="] and n.len == 3 and isPy(n[1].typ) and isPy(n[2].typ):
    # (`type(x) is C`: x's type, compared at once, of no reference)
    let op = if s.name.s == "=@=": " == " else: " != "
    for (t, other) in [(1, 2), (2, 1)]:
      let x = e.typeOfArg(n[t])
      if x != nil:
        let xv = e.pyValue(x)
        return "((PyObject *)Py_TYPE(" & xv & ")" & op & e.obj(n[other]) & ")"
  if s.name.s in ["=@=", "!@="] and n.len == 3 and
      not (isPy(n[1].typ) and isPy(n[2].typ)) and
      (not isPy(n[1].typ) or not isPy(n[2].typ)):
    # (`p is nil` of a C pointer: C's; `o is false` of an object: Python's
    # `is` of the bool)
    let objSide = isPy(n[1].typ) or isPy(n[2].typ)
    proc side(e: var Emitter; x: PNode): string =
      if x.typ.skipTypes(abstractInst).kind == tyNil: "NULL"
      elif objSide and not isPy(x.typ) and
          x.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyBool:
        if x.kind == nkSym and x.sym.kind == skEnumField:
          (if x.sym.position == 0: "Py_False" else: "Py_True")
        else: "(" & e.expr(x) & " ? Py_True : Py_False)"
      else: e.expr(x)
    return "(" & e.side(n[1]) & (if s.name.s == "=@=": " == " else: " != ") &
      e.side(n[2]) & ")"
  if s.name.s == "len" and n.len == 2 and
      n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyPtr:
    # (of a memory view: its buffer's items)
    var v = n[1]
    while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenAddr}: v = v[^1]
    if v.kind != nkSym or v.sym.id notin e.fn.viewBufs:
      e.fail(n, "`len` of a pointer that is no memory view of the function's")
    let b = e.fn.viewBufs[v.sym.id]
    return "((Py_ssize_t)(" & b & ".len / (Py_ssize_t)sizeof(*" & e.localName(v.sym) & ")))"
  if s.name.s in ["[]", "[]="] and n.len >= 3 and
      n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyUncheckedArray:
    var key = n[2]
    while key.kind in {nkHiddenStdConv, nkHiddenSubConv, nkStmtListExpr} and key.len > 0:
      key = key[^1]
    if key.kind in nkCallKinds and key.len == 3 and key[0].kind == nkSym and
        key[0].sym.name.s in ["..", "..<"]:
      # (a part of a memory view: its first item's address; set: C's copy)
      var p = n[1]
      while p.kind in {nkHiddenDeref, nkDerefExpr, nkHiddenAddr}: p = p[0]
      let base = e.cVar(e.cType(p.typ, n))
      e.ln base & " = " & e.expr(p) & ";"
      let (lo, hi) = e.cRange(key)
      if s.name.s == "[]": return "(&" & base & "[" & lo & "])"
      let (a, z) = (e.cVar("Py_ssize_t"), e.cVar("Py_ssize_t"))
      e.ln a & " = " & lo & "; " & z & " = " & hi & ";"
      e.ln "memmove(&" & base & "[" & a & "], " & e.expr(n[3]) & ", (size_t)(" & z & " - " & a &
        ") * sizeof(*" & base & "));"
      return ""
  if s.name.s == "contains" and n.len == 3:
    var lit = n[1]
    while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} and
        lit.len == 2: lit = lit[1]
    if lit.kind in nkCallKinds and lit.len == 2 and lit[0].kind == nkSym and
        lit[0].sym.kind == skConverter: lit = lit[1]
    if lit.kind == nkCurly and not isPy(n[2].typ):
      # (`x in {A, B}` of C values: C's tests)
      let x = e.cVar(e.cType(n[2].typ, n))
      e.ln x & " = " & e.expr(n[2]) & ";"
      var conds: seq[string]
      for it in lit:
        if it.kind == nkRange:
          conds.add e.rangeTest(x, it, n[2].typ)
        else: conds.add x & " == " & e.expr(it)
      return "(" & (if conds.len == 0: "0" else: conds.join(" || ")) & ")"
  if s.name.s in ["==", "!=", "<", "<=", ">", ">=", "-"] and n.len == 3 and
      n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind in {tyPtr, tyPointer} and
      n[2].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind in {tyPtr, tyPointer}:
    # (of two C pointers: C's)
    return "(" & e.expr(n[1]) & " " & s.name.s & " " & e.expr(n[2]) & ")"
  if s.name.s in ["==", "<", "<=", ">", ">="] and n.len == 3 and
      isPy(n[1].typ) != isPy(n[2].typ) and pragmaArg(s, "capi") == nil:
    # (a C value and an object, as Python compares them)
    let op = case s.name.s
             of "==": "Py_EQ"
             of "<": "Py_LT"
             of "<=": "Py_LE"
             of ">": "Py_GT"
             else: "Py_GE"
    let r = e.cVar("int")
    e.ln r & " = __ntc_cmp_bool(" & e.obj(n[1]) & ", " & e.obj(n[2]) & ", " & op & ");"
    e.chk(r & " < 0", n)
    return r
  if s.name.s == "[]=" and n.len == 4 and n[1].kind == nkHiddenCallConv and
      n[1].len == 2 and not isPy(n[1][1].typ) and
      n[1][1].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in {tyPtr, tyCstring}:
    # (`p[i] = v` of a C pointer that Nim converts to an object, where `v`
    # is no `T`: C's, as Cython's `p[i] = 0` of a `char *`)
    let p = e.expr(n[1][1])
    let i = e.expr(n[2])
    let t = n[1][1].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    let ct = if t.kind == tyCstring: "char" else: e.cType(t.elementType, n)
    e.ln p & "[" & i & "] = (" & ct & ")(" & e.expr(n[3]) & ");"
    return ""
  if s.name.s == "[]" and n.len == 3 and isPy(n[1].typ) and isPy(n.typ) and
      n[2].kind == nkHiddenCallConv and n[2].len == 2 and isPy(n[2][1].typ) and
      not isPy(n[2].typ):
    # (`xs[i]` of an object Nim converts to an integer: Python's `xs[i]`,
    # which takes a slice too)
    return e.objTmp("PyObject_GetItem(" & e.obj(n[1]) & ", " & e.obj(n[2][1]) & ")", n)
  if s.name.s == "contains":
    let r = e.cMember(n)
    if r.len > 0: return r
  let pattern = pragmaArg(s, "capi")
  if pattern != nil and pattern.kind in {nkStrLit .. nkTripleStrLit}:
    if pattern.strVal == "PyObject_SetItem(#1, #2, #3)" and n.len == 4 and
        isByteArray(unwrapArg(n[1]).typ) and
        n[2].typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64} and
        n[3].typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64, tyChar}:
      # (`a[i] = v` of a bytearray, of C values: into its buffer, as Cython's)
      e.chk("__ntc_bytearray_set(" & e.obj(unwrapArg(n[1])) & ", (Py_ssize_t)(" &
        e.expr(n[2]) & "), (long long)(" & e.expr(n[3]) & ")) < 0", n)
      return ""
    if pattern.strVal == "PyObject_Length(#1)" and n.len == 2:
      var o = n[1]
      while o.kind in {nkHiddenStdConv, nkHiddenSubConv} and o.len == 2: o = o[1]
      let kind = case builtinOf(o.typ)
                 of "list": 2
                 of "tuple": 3
                 of "dict": 5
                 of "bytes": 6
                 else: 0
      if kind > 0:
        # (a list's, tuple's, dict's or bytes' own size, as Cython takes it)
        let t = e.cVar("Py_ssize_t")
        e.ln t & " = __ntc_len_of(" & e.obj(o) & ", " & $kind & ");"
        e.chk(t & " < 0", n)
        return t
    if pattern.strVal in floatOps and isPy(n.typ) and floatShape(n) == 2:
      # (Cython's too: one float, not an object for each step)
      return e.objTmp("PyFloat_FromDouble(" & e.floatOf(n) & ")", n)
    return e.capiCall(n, s, pattern.strVal)
  let builtin = pragmaArg(s, "capiBuiltin")
  if builtin != nil and builtin.kind in {nkStrLit .. nkTripleStrLit}:
    # (one of Python's builtins, called with its arguments as objects)
    var items: seq[PNode]
    for i in 1 ..< n.len:
      for a in bracketItems(n[i]): items.add a
    if items.len == 1:
      # (of those C has the same of, its call, as Python makes it)
      let x = unwrapArg(items[0])
      case builtin.strVal
      of "bytearray":
        # (of a C count, which no conversion changes: n zero bytes)
        if x.typ != nil and not isPy(x.typ) and
            x.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
              {tyInt, tyInt8 .. tyInt64}:
          return e.objTmp("__ntc_bytearray_n((Py_ssize_t)(" & e.expr(x) & "))", n)
      of "memoryview":
        return e.objTmp("PyMemoryView_FromObject(" & e.pyValue(items[0]) & ")", n)
      of "sorted":
        return e.objTmp("__ntc_sorted(" & e.pyValue(items[0]) & ", 1)", n)
      else: discard
    var args: seq[DynArg]
    for a in items: args.add DynArg(kind: 'p', value: e.pyValue(a))
    let f = e.builtinObj(builtin.strVal, n)
    let r = e.dynCall(f, "", "", args, n)
    let ret = s.typ.returnType
    if ret.isVoid: return ""
    if isPy(ret): return r
    return e.unboxed(ret, r, n)
  case s.name.s
  of "pyMade": e.made(n)
  of "pyMadeBy", "pyAs":
    # `C(args)`, `C.name(args)`, `C.name`, `C[key]`: Python's, of the class
    # (an empty builtin made at once), taken for a `C`
    let v = n[2]
    if s.name.s == "pyMadeBy" and preludeName(v) == "pyCall":
      # (`bool(x)`, `int(x)`, `float(x)` of a C number: made of it at once,
      # as Cython makes them; `int` of a float is Python's, which raises)
      let items = bracketItems(v[2])
      if items.len == 1 and preludeName(items[0]) == "pyArg":
        let x = unwrapArg(items[0][1])
        let k = if x.typ == nil or isPy(x.typ): tyNone
                else: x.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
        let ints = {tyInt .. tyInt64, tyUInt .. tyUInt64}
        case typeToString(n.typ.skipTypes({tyAlias, tyGenericInst}))
        of "PyBool":
          if k in ints + {tyFloat .. tyFloat64, tyBool, tyChar}:
            return e.objTmp("PyBool_FromLong((" & e.expr(x) & ") != 0)", n)
        of "PyInt":
          if k in ints: return e.objTmp(e.box(x.typ, e.expr(x), n), n)
          if k == tyBool:   # (`int(True)` is 1, an int)
            return e.objTmp("PyLong_FromLong((long)(" & e.expr(x) & "))", n)
        of "PyFloat":
          if k in ints + {tyFloat .. tyFloat64}:
            return e.objTmp("PyFloat_FromDouble((double)(" & e.expr(x) & "))", n)
        of "PyList", "PyTuple", "PySet":
          # (`list(o)`, `tuple(o)`, `set(o)` of an object: C's, as Cython's)
          let tn = typeToString(n.typ.skipTypes({tyAlias, tyGenericInst}))
          if k == tyNone and v[1].kind == nkSym and v[1].sym.name.s == tn & "PyClass" and
              fromPrelude(v[1].sym):
            let f = case tn
                    of "PyList": "PySequence_List("
                    of "PyTuple": "PySequence_Tuple("
                    else: "PySet_New("
            return e.objTmp(f & e.pyValue(items[0][1]) & ")", n)
        else: discard
    if preludeName(v) == "pyCall" and builtinOf(n.typ).len > 0 and
        bracketItems(v[2]).len == 0:
      return e.made(n)
    e.expr(v)
  of "className", "classModule":
    e.objTmp("PyObject_GetAttr((PyObject *)Py_TYPE(" & e.obj(n[1]) & "), " &
      e.konst('n', (if s.name.s == "className": "__name__" else: "__module__")) &
      ")", n)
  of "super":
    # (zero-argument `super()`: of the class of the proc's `self`)
    let f = e.fn.sym
    if f == nil or f.typ.n.len < 2 or f.typ.n[1].kind != nkSym:
      e.fail(n, "`super()` outside a method")
    var T = ""
    if e.methodClass(f) != nil: T = e.methodClass(f).tyVar
    elif e.pyMethodClass(f) != nil: T = e.pyMethodClass(f).tyVar
    else: e.fail(n, "`super()` outside a method")
    e.objTmp("PyObject_CallFunctionObjArgs((PyObject *)&PySuper_Type, " & T & ", " &
      e.localName(f.typ.n[1].sym) & ", NULL)", n)
  of "pyBuiltin":
    e.builtinObj(n[1].strVal, n)
  of "pyFieldCalled":
    # (`o.name(args)` of a field that holds an object: a call of it)
    let cls = e.classOfType(n[1].typ)
    if cls == nil: e.fail(n, "a call of a field of no class of the program's")
    let name = n[2].strVal
    var c = cls
    var field: PSym = nil
    while c != nil and field == nil:
      for f in c.fields:
        if f.name.s == name: field = f
      if field == nil: c = c.base
    if field == nil: e.fail(n, "no field `" & name & "` to call")
    let callee = e.fieldAccess(e.fieldClass(n[1].typ, field), e.expr(n[1]), field)
    let r = e.dynCall(callee, "", "", e.dynArgs(n[3]), n)
    if n.typ == nil or n.typ.isVoid or isPy(n.typ): r
    else: e.unboxed(n.typ, r, n)
  of "dereference": "(*" & e.expr(n[1]) & ")"
  of "pyKwargsOf":
    # (a call's keyword arguments, gathered: a dict of them)
    let d = e.objTmp("PyDict_New()", n)
    for a in e.dynArgs(n[1]):
      if a.kind != 'k': e.fail(n, "a gathered argument with no name")
      e.chk("PyDict_SetItem(" & d & ", " & e.konst('n', a.name) & ", " & a.value & ") < 0", n)
    d
  of "pyUnpackedOf":
    e.objTmp("__ntc_unpack_tuple(" & e.obj(n[1]) & ", " & e.expr(n[2]) & ")", n)
  of "pyNarrowedTo": e.expr(n[1])   # (an object known to be one: as it is)
  of "[]=":
    let p = n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    if p.kind in {tyPtr, tyArray, tyUncheckedArray} and n.len == 4:
      # (`p[i] = v` of a C pointer or array: C's)
      e.ln "(" & e.expr(n[1]) & ")[" & e.expr(n[2]) & "] = " & e.expr(n[3]) & ";"
      return ""
    if isPy(n[1].typ) and n.len >= 4:
      # (Python's `a[k] = v`, of a key or a tuple of keys)
      var keys: seq[string]
      for i in 2 ..< n.len - 1: keys.add e.indexKey(n[i])
      let key = if keys.len == 1: keys[0] else: e.packTuple(keys, n)
      let r = e.cVar("int")
      e.ln r & " = PyObject_SetItem(" & e.obj(n[1]) & ", " & key & ", " & e.obj(n[^1]) & ");"
      e.chk(r & " < 0", n)
      return ""
    e.fail(n, "prelude.nim's `[]=` of a `" & typeToString(n[1].typ) & "` has no C yet")
  of "not":
    if n.len == 2 and not isPy(n[1].typ):
      return e.castTo(n.typ, "~" & e.expr(n[1]), n)   # (`flags and not FLAG`)
    e.fail(n, "prelude.nim's `not` has no C yet")
  of "pyOr", "pyAnd":
    # (Python's value-giving `a or b or ...`, and `and`)
    let isOr = s.name.s == "pyOr"
    let items = @[n[1]] & bracketItems(n[2])
    if isPy(n.typ):
      let r = e.objVar
      e.setObj(r, e.obj(items[0]))
      var opened = 0
      for it in items[1 .. ^1]:
        let t = e.cVar("int")
        e.ln t & " = PyObject_IsTrue(" & r & ");"
        e.chk(t & " < 0", n)
        e.ln "if (" & (if isOr: "!" else: "") & t & ") {"
        inc e.fn.ind
        inc opened
        e.setObj(r, e.obj(it))
      for _ in 1 .. opened:
        dec e.fn.ind
        e.ln "}"
      return e.heldTmp(r)
    let r = e.cVar(e.cType(n.typ, n))
    e.ln r & " = " & e.expr(items[0]) & ";"
    for it in items[1 .. ^1]:
      e.ln "if (" & (if isOr: "!" else: "") & r & ") " & r & " = " & e.expr(it) & ";"
    r
  of "pyCast":
    # (`cast[C](x)`: the object, unchecked, as Cython's `<C>x`)
    if not isPy(n[1].typ):
      let st = n[1].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
      if st.kind == tyCstring or st.kind == tyPtr and st.elementType.skipTypes(
          abstractRange + {tyGenericInst, tyAlias}).kind in {tyChar, tyInt8, tyUInt8}:
        # (`cast[PyStr](s)` of a C string: Python's of it, as Cython's `<str>s`)
        let c = e.expr(n[1])
        let tn = typeToString(n.typ.skipTypes({tyAlias, tyGenericInst}))
        return e.objTmp((if tn == "PyBytes": "PyBytes_FromString((const char *)"
          else: "PyUnicode_FromString((const char *)") & c & ")", n)
      if kindOf(n[1].typ) in {kInt, kFloat, kBool}:
        return e.obj(n[1])   # (`cast[PyInt](x)` of a number: its object)
      if st.kind in {tyPointer, tyPtr}:
        # (`cast[C](p)` of a pointer: the object it is, as Cython's `<object>p`)
        return "((PyObject *)" & e.expr(n[1]) & ")"
      e.fail(n, "a `cast` of no object to a class")
    e.expr(n[1])
  of "or", "and":
    # (Python's `a or b`: `a` if it is true, else `b`, which runs only then)
    if n.len != 3: e.fail(n, "prelude.nim's `" & s.name.s & "` has no C yet")
    let isOr = s.name.s == "or"
    const bits = {tyInt .. tyInt64, tyUInt .. tyUInt64, tyEnum}
    if n[1].typ.skipTypes(abstractRange).kind in bits and
        n[2].typ.skipTypes(abstractRange).kind in bits:
      # (of an integer and one of C's enums, which Nim's own does not take:
      # Nim's, C's bits, as the translator writes it)
      let bits = "(" & e.expr(n[1]) & (if isOr: " | " else: " & ") & e.expr(n[2]) & ")"
      # (an enum's: C's integer, as a header's flags may be no C enum)
      if n.typ.skipTypes(abstractRange).kind == tyEnum: return bits
      return e.castTo(n.typ, bits, n)
    if not isPy(n.typ) and not isPy(n[1].typ) and not isPy(n[2].typ) and
        n.typ.skipTypes(abstractRange).kind != tyBool:
      # (of two C values, a C string's or a number's: C's, `a` if it is not
      # 0 or NULL, else `b`, which runs only then)
      let r = e.cVar(e.cType(n.typ, n))
      e.ln r & " = " & e.expr(n[1]) & ";"
      e.ln "if (" & (if isOr: "!" else: "") & r & ") {"
      inc e.fn.ind
      e.ln r & " = " & e.expr(n[2]) & ";"
      dec e.fn.ind
      e.ln "}"
      return r
    if not isPy(n.typ):
      # (of a `bool` and an object: a `bool`)
      let r = e.cVar("int")
      e.ln r & " = " & e.truthOf(n[1]) & ";"
      e.ln "if (" & (if isOr: "!" else: "") & r & ") {"
      inc e.fn.ind
      e.ln r & " = " & e.truthOf(n[2]) & ";"
      dec e.fn.ind
      e.ln "}"
      return r
    let r = e.objVar
    let lt = n[1].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if not isPy(n[1].typ) and lt.kind in {tyCstring, tyPtr, tyPointer}:
      # (`p or o` of a C string: Cython's, `p` tested as C's, and boxed only
      # if it is the answer)
      let c = e.cVar(e.cType(n[1].typ, n))
      e.ln c & " = " & e.expr(n[1]) & ";"
      e.ln "if (" & (if isOr: "" else: "!") & c & ") {"
      inc e.fn.ind
      e.ln "__NTC_SET(" & r & ", " & e.box(n[1].typ, c, n) & ");"
      e.chk("!" & r, n)
      dec e.fn.ind
      e.ln "} else {"
      inc e.fn.ind
      e.setObj(r, e.obj(n[2]))
      dec e.fn.ind
      e.ln "}"
      return e.heldTmp(r)
    e.setObj(r, e.obj(n[1]))
    let t = e.cVar("int")
    e.ln t & " = PyObject_IsTrue(" & r & ");"
    e.chk(t & " < 0", n)
    e.ln "if (" & (if isOr: "!" else: "") & t & ") {"
    inc e.fn.ind
    e.setObj(r, e.obj(n[2]))
    dec e.fn.ind
    e.ln "}"
    e.heldTmp(r)
  of "pyCallMethod": e.callMethod(n)
  of "pyDelItem":
    e.chk("PyObject_DelItem(" & e.obj(n[1]) & ", " & e.indexKey(n[2]) & ") < 0", n)
    ""
  of "pyDelName":
    # (`del x`: unbound, as Python's, until it is assigned again)
    var x = n[1]
    while x.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr} and x.len == 1: x = x[0]
    if x.kind != nkSym or not isPy(x.typ): e.fail(n, "a `del` of a name not an object's")
    e.ln "Py_CLEAR(" & e.localName(x.sym) & ");"
    ""
  of "pyDelAttr":
    e.chk("PyObject_DelAttr(" & e.obj(n[1]) & ", " & e.konst('n', attrName(n[2].strVal)) &
      ") < 0", n)
    ""
  of "pyStarredTuple":
    # (`(a, *rest)`: a list of the items, `rest`'s each, made a tuple)
    let l = e.objTmp("PyList_New(0)", n)
    for a in e.dynArgs(n[1]):
      if a.kind == '*':
        e.chk("PyList_SetSlice(" & l & ", PY_SSIZE_T_MAX, PY_SSIZE_T_MAX, " & a.value &
          ") < 0", n)
      else: e.chk("PyList_Append(" & l & ", " & a.value & ") < 0", n)
    e.objTmp("PyList_AsTuple(" & l & ")", n)
  of "pyCall":
    var f = n[1]
    while f.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
        f.len == 2: f = f[1]
    if f.kind == nkSym and f.sym.kind in {skVar, skLet, skParam, skForVar, skResult} and
        e.dotBefore(f):
      # (`x.f(args)` where a variable `f` hides the method's name, which Nim
      # takes for a call of the variable: the translator's method call)
      let args = e.dynArgs(n[2])
      if args.len == 0: e.fail(n, "a method call of no object")
      if args.len == 1 and not e.parenAfter(f):
        # (`x.f`, of no parentheses: Python's attribute)
        return e.objTmp("PyObject_GetAttr(" & args[0].value & ", " &
          e.konst('n', attrName(f.sym.name.s)) & ")", n)
      return e.dynCall("", args[0].value, attrName(f.sym.name.s), args[1 .. ^1], n)
    let typeArg = e.typeOfArg(n)
    if typeArg != nil:
      # (`type(x)`: x's type, at once, as Cython takes it)
      return e.objTmp("Py_NewRef((PyObject *)Py_TYPE(" & e.pyValue(typeArg) & "))", n)
    if f.kind == nkSym and f.sym.name.s == "=name" and fromPrelude(f.sym):
      # (`` x.`=name` ``, which Nim reads as a call: `x.__name__`)
      let args = e.dynArgs(n[2])
      if args.len != 1: e.fail(n, "`=name` of other than one object")
      return e.objTmp("PyObject_GetAttr(" & args[0].value & ", " & e.konst('n', "__name__") & ")", n)
    e.dynCall(e.obj(n[1]), "", "", e.dynArgs(n[2]), n)
  of "pyGetAttr":
    e.objTmp("PyObject_GetAttr(" & e.obj(n[1]) & ", " &
      e.konst('n', attrName(n[2].strVal)) & ")", n)
  of "pySetAttr":
    e.chk("PyObject_SetAttr(" & e.obj(n[1]) & ", " & e.konst('n', attrName(n[2].strVal)) &
      ", " & e.obj(n[3]) & ") < 0", n)
    ""
  of "pyLit": e.literal(n)
  of "pyIsInstance":
    e.instanceCheck(n)
  of "[]":
    let p = n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    let ba = byteArrayOf(n[1])
    if ba != nil and n.len == 3 and
        n[2].typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64}:
      # (`a[i]` of a bytearray, through its buffer: an index Python takes,
      # checked, as Cython's; the item's address, which Nim reads through)
      let o = e.obj(ba)
      let k = e.cVar("Py_ssize_t")
      e.ln k & " = __ntc_bytearray_ix(" & o & ", (Py_ssize_t)(" & e.expr(n[2]) & "));"
      e.chk(k & " < 0", n)
      return "(&((char *)PyByteArray_AsString(" & o & "))[" & k & "])"
    if p.kind == tyPtr and n.len == 3 and
        n[2].typ.skipTypes(abstractRange).kind in {tyInt .. tyUInt64}:
      # (C's: the item's address, which Nim reads through, as a `var T`)
      return "(&(" & e.expr(n[1]) & ")[" & e.expr(n[2]) & "])"
    var key = n[2]
    while key.kind in {nkHiddenStdConv, nkHiddenSubConv, nkStmtListExpr} and key.len > 0:
      key = key[^1]
    if p.kind == tyPtr and n.len == 3 and key.kind in nkCallKinds and key.len == 3 and
        key[0].kind == nkSym and key[0].sym.name.s in ["..", "..<"]:
      # (`p[a..b]` of C chars: the bytes, to the NUL for `..^1`)
      let base = "((const char *)" & e.expr(n[1]) & " + (" & e.expr(key[1]) & "))"
      let mk = if typeToString(n.typ.skipTypes({tyAlias})) == "PyStr": "PyUnicode_FromString"
               else: "PyBytes_FromString"
      if isBackwards(key[2]):
        let k = backwardsOf(key[2])
        if key[0].sym.name.s == ".." and k.kind in {nkIntLit .. nkInt64Lit} and k.intVal == 1:
          return e.objTmp(mk & "(" & base & ")", n)
        e.fail(n, "a C string's slice to `^k` is not done yet")
      let len = "((Py_ssize_t)(" & e.expr(key[2]) & ") - (Py_ssize_t)(" & e.expr(key[1]) & ")" &
        (if key[0].sym.name.s == "..": " + 1)" else: ")")
      return e.objTmp((if mk == "PyBytes_FromString": "PyBytes_FromStringAndSize("
        else: "PyUnicode_FromStringAndSize(") & base & ", " & len & ")", n)
    if n.len == 3 and builtinOf(n[1].typ) == "bytes":
      let i = e.itemIndex(n[2])
      if i.len > 0:
        # (a byte of bytes by a C index: as Cython reads it)
        if not isPy(n.typ): return e.castTo(n.typ, e.bytesAt(n), n)
        return e.objTmp("__ntc_bytes_item(" & e.obj(n[1]) & ", " & i & ")", n)
    if n.len == 3 and isPy(n[1].typ) and isPy(n.typ):
      let r = e.cSlice(n[1], n[2])
      if r.len > 0: return r
    if isPy(n[1].typ) and n.len >= 3:
      # (Python's `a[k]`, of a key or a tuple of keys, a slice's as Python's)
      var keys: seq[string]
      for i in 2 ..< n.len: keys.add e.indexKey(n[i])
      let key = if keys.len == 1: keys[0] else: e.packTuple(keys, n)
      let r = e.objTmp("PyObject_GetItem(" & e.obj(n[1]) & ", " & key & ")", n)
      if isPy(n.typ): return r
      return e.unboxed(n.typ, r, n)   # (`bytes[i]`: an int)
    e.fail(n, "prelude.nim's `[]` of a `" & typeToString(n[1].typ) & "` has no C yet")
  of "+=", "-=", "*=", "/=", "&=":
    if not isPy(n[1].typ):
      # (C's: of a pointer, `p += n`, or a number)
      var dst = n[1]
      while dst.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr}: dst = dst[0]
      e.ln e.expr(dst) & " " & s.name.s & " " & e.expr(n[2]) & ";"
      return ""
    # (Python's in-place operator: its result is the variable's again)
    let f = case s.name.s
            of "+=", "&=": "PyNumber_InPlaceAdd"
            of "-=": "PyNumber_InPlaceSubtract"
            of "/=": "PyNumber_InPlaceTrueDivide"
            else: "PyNumber_InPlaceMultiply"
    var dst = n[1]
    while dst.kind in {nkHiddenAddr, nkHiddenDeref, nkAddr} : dst = dst[0]
    let r = e.objTmp(f & "(" & e.obj(dst) & ", " & e.obj(n[2]) & ")", n)
    e.ln "__NTC_SET(" & e.expr(dst) & ", Py_NewRef(" & r & "));"
    ""
  of "pyFormat": e.format(n)
  of "toPy", "pyArg": e.pyValue(n)
  of "pyBox": e.obj(n[1])
  of "pySizeOf":
    let t = n[1].typ.skipTypes({tyTypeDesc})
    "sizeof(" & e.decl(t, "", n).strip & ")"
  of "shl", "shr", "xor", "div", "mod", "*", "+", "-", "/":
    if n.len == 3 and (isPy(n[1].typ) or isPy(n[2].typ) or isPy(n.typ)):
      # (of an object, or making one, `[0] * n`: Python's operator)
      let f = case s.name.s
              of "shl": "PyNumber_Lshift"
              of "shr": "PyNumber_Rshift"
              of "xor": "PyNumber_Xor"
              of "div": "PyNumber_FloorDivide"
              of "mod": "PyNumber_Remainder"
              of "*": "PyNumber_Multiply"
              of "+": "PyNumber_Add"
              of "/": "PyNumber_TrueDivide"
              else: "PyNumber_Subtract"
      let r = e.objTmp(f & "(" & e.obj(n[1]) & ", " & e.obj(n[2]) & ")", n)
      if isPy(n.typ): return r
      return e.unboxed(n.typ, r, n)
    if n.len == 3 and s.name.s in ["+", "-"] and
        n.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind in {tyPtr, tyPointer}:
      # (a pointer moved by a count: C's, in its items; a `pointer`'s in bytes)
      let ct = e.cType(n.typ, n)
      let (p, k) = if n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind in
                       {tyPtr, tyPointer}: (arg(1), arg(2)) else: (arg(2), arg(1))
      if ct == "void *":
        return "((void *)((char *)" & p & " " & s.name.s & " (Py_ssize_t)(" & k & ")))"
      return "((" & ct & ")(" & p & " " & s.name.s & " (Py_ssize_t)(" & k & ")))"
    if s.name.s == "div": return "((size_t)" & arg(1) & " / (size_t)" & arg(2) & ")"
    if s.name.s == "mod": return "((size_t)" & arg(1) & " % (size_t)" & arg(2) & ")"
    if s.name.s notin ["*", "+", "-"]:
      e.fail(n, "prelude.nim's `" & s.name.s & "` (" & typeToString(s.typ) & ") has no C yet")
    if n.len == 2:
      # (unary: Python's of an object, else C's)
      if isPy(n[1].typ):
        return e.objTmp((if s.name.s == "-": "PyNumber_Negative(" else: "PyNumber_Positive(") &
          e.obj(n[1]) & ")", n)
      return e.castTo(n.typ, "(" & s.name.s & arg(1) & ")", n)
    # (a size counted with an integer: C's arithmetic, in a size_t)
    "((size_t)" & arg(1) & " " & s.name.s & " (size_t)" & arg(2) & ")"
  else:
    if n.len >= 2 and isPy(n[1].typ) and s.typ.n != nil and s.typ.n.len >= 2 and
        s.typ.n[1].kind == nkSym and s.typ.n[1].sym.name.s == "self":
      # (a method of a class of Python's library that prelude.nim declares:
      # Python's, by its name)
      var args = @[e.obj(n[1]), e.konst('n', s.name.s)]
      for i in 2 ..< n.len: args.add e.obj(n[i])
      let r = e.objTmp("PyObject_CallMethodObjArgs(" & args.join(", ") & ", NULL)", n)
      if n.typ == nil or n.typ.isVoid: return ""
      if isPy(n.typ): return r
      return e.unboxed(n.typ, r, n)
    e.fail(n, "prelude.nim's `" & s.name.s & "` (" & typeToString(s.typ) & ") has no C yet")

proc callArgs(e: var Emitter; n: PNode): string =
  var args: seq[string]
  var nodes: seq[PNode]
  var marks: seq[int]
  let ft = if n[0].typ != nil: n[0].typ.skipTypes(abstractInst) else: nil
  for i in 1 ..< n.len:
    if isMarker(n[i].typ): continue
    if ft != nil and ft.kind == tyProc and ft.n != nil and i < ft.n.len and
        ft.n[i].typ != nil and (ft.n[i].typ.kind == tyStatic or
        ft.n[i].typ.kind == tyTypeDesc and n[0].kind == nkSym and
        n[0].sym.id in e.instanceIds):
      # (a `static` value, and a type given to one of Nim's library's,
      # `high(Time)`: the compiler's, no argument in C)
      continue
    nodes.add n[i]
    marks.add e.fn.lines.len
    if ft != nil and ft.kind == tyProc and ft.n != nil and i < ft.n.len and
        typeToString(ft.n[i].typ) == "PyKwargs" and
        unwrapArg(n[i]).kind in {nkNilLit, nkEmpty}:
      # (`**kwargs` that the call gives none: Python's empty dict)
      args.add e.objTmp("PyDict_New()", n)
      continue
    if ft != nil and ft.kind == tyProc and ft.n != nil and i < ft.n.len and
        ft.n[i].typ != nil and ft.n[i].typ.kind == tySink and isPy(n[i].typ):
      # (a `sink` parameter takes the value over: a copy, but of a last read)
      args.add e.stored(n[i], ft.n[i].typ.skipTypes({tySink}))
      continue
    if ft != nil and ft.kind == tyProc and ft.n != nil and i < ft.n.len and
        isOutVar(ft.n[i].typ):
      # (a `var` parameter of a Python type: the variable's address)
      var x = n[i]
      while x.kind in {nkHiddenAddr, nkAddr, nkHiddenDeref} and x.len == 1: x = x[0]
      args.add "&(" & e.expr(x) & ")"
      continue
    if n[0].kind == nkSym and sfImportc in n[0].sym.flags and
        n[i].kind in {nkAddr, nkHiddenAddr} and n[i].len == 1 and n[i][0].typ != nil and
        n[i][0].typ.skipTypes(abstractInst + {tyAlias}).kind == tyArray and
        ft != nil and ft.n != nil and i < ft.n.len and ft.n[i].typ != nil and
        ft.n[i].typ.skipTypes(abstractInst + {tyAlias}).kind in {tyPtr, tyVar}:
      # (C's function of a `ptr array[N, T]`, `utimes`, or of a `var` one,
      # `sysctl`: its header says a `T *`, which the array's address is)
      args.add "(void *)" & e.expr(n[i])
      continue
    args.add e.expr(n[i])
  e.ordered(nodes, args, marks)
  args.join(", ")

proc convert(e: var Emitter; src: PNode; to: PType; n: PNode): string =
  ## A value as another type, as prelude.nim's converters say: an object checked
  ## for the builtin it is taken for, a C value boxed, an object converted
  ## to C, or C's own conversion.
  let (fromPy, toPy) = (isPy(src.typ), isPy(to))
  if fromPy and toPy:
    let c = e.expr(src)
    if e.typeTest(to) != e.typeTest(src.typ): e.checked(c, to, n)
    c
  elif toPy:
    let st = src.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if builtinOf(to) == "bytes" and (st.kind == tyCstring or st.kind == tyPtr and
        st.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
          {tyChar, tyInt8, tyUInt8}):
      # (a C string as bytes: its bytes, as Cython's `b: bytes = p`)
      e.objTmp("PyBytes_FromString((const char *)" & e.expr(src) & ")", n)
    elif (let k = src.skipConv; k.kind == nkBracket and st.kind == tyArray and
          isPy(st.elementType)):
      # (`var x: PyList = [y]`: a list of the literal's items)
      var vals: seq[string]
      for it in k: vals.add e.obj(it)
      let r = e.objTmp("PyList_New(" & $vals.len & ")", n)
      for i, v in vals:
        e.setNew("PyList", r, i, v)
      r
    else: e.obj(src)
  elif fromPy:
    let toKind = to.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
    let b = if toKind in {tyInt .. tyUInt64, tyFloat .. tyFloat128}: e.bytesAt(src) else: ""
    if b.len > 0: e.castTo(to, b, n)   # (`int(b[i])`: the byte, C's)
    else: e.unboxed(to, e.expr(src), n)
  elif isNStr(src.typ):
    # (prelude.nim's of a Nim string: `if s:`, whether it has a byte; `char *`,
    # its bytes, NUL after them)
    let c = e.expr(src)
    if to.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyBool:
      "(" & c & ".len != 0)"
    else: e.castTo(to, "__NTC_CSTR(" & c & ")", n)
  else: e.castTo(to, e.expr(src), n)


proc methodCall(e: var Emitter; n: PNode; s: PSym): string =
  ## A `method`'s call: the one of the object's class, from its vtable.
  if s.id notin e.run.slotOf:
    # (its class's module failed before its methods were found)
    e.fail(n, "the method `" & s.name.s & "` of a class nimext did not read")
  let (intro, i) = e.run.slotOf[s.id]
  discard e.classOfType(intro.t)   # (one of another module's: it uses it)
  var marks = @[e.fn.lines.len]
  var args = @[e.expr(n[1])]
  var nodes = @[n[1]]
  for j in 2 ..< n.len:
    if not isMarker(n[j].typ):
      marks.add e.fn.lines.len
      nodes.add n[j]
      args.add e.expr(n[j])
  e.ordered(nodes, args, marks)
  if hasCall(n[1]) and '(' in args[0]:
    # (read twice, for its class and as the argument: once)
    let v = e.cVar(e.cType(n[1].typ, n[1]))
    e.fn.lines.insert("  ".repeat(e.fn.ind) & v & " = " & args[0] & ";",
      if marks.len > 1: marks[1] else: e.fn.lines.len)
    args[0] = v
  let self = args[0]
  if e.run.isCpdef(s): args.add "0"
  e.resultOf("((struct __ntc_vt_" & intro.mang & " *)" & vtab(intro, self) &
    ")->" & slotName(intro.slots[i]) & "(" & args.join(", ") & ")", s, n)

proc stubOf(file: string): string =
  ## The stub of Cython's own module (`libc/string`, `cpython/bytes`: see
  ## `stubNames`) that `file` is the checker's copy of, or "".
  let (dir, name, _) = splitFile(file)
  if not dir.contains("nimext-check-"): return ""
  if name == "cpython" and lastPathPart(dir).startsWith("nimext-check-"):
    return "cpython"
  let stub = lastPathPart(dir) & "/" & name
  if stub in stubNames: stub else: ""

proc stubCall(e: var Emitter; n: PNode; s: PSym; stub: string): string =
  ## A call of a C function that Cython's own module declares: C's (by the
  ## name stdfuncs.nim gives it), with its header, failing as Cython
  ## declares it does: an object NULL, another its `except` value.
  let f = stdFunc(stub, s.name.s)
  if f.header.len > 0 and f.header != "*":
    let h = if f.header[0] in {'<', '"'}: f.header else: "<" & f.header & ">"
    if h notin e.headers and h != "<Python.h>": e.headers.add h
  let call = f.c & "(" & e.callArgs(n) & ")"
  let ret = s.typ.returnType
  if isPy(ret): return e.objTmp(call, n)
  if f.exc.len == 0: return call
  if ret.isVoid:
    e.ln call & ";"
    e.chk("PyErr_Occurred()", n)
    return ""
  let ct = e.cType(ret, n)
  let t = e.cVar(ct)
  # (as the type Nim gave it: a `const char *` of C's is a `char *`)
  e.ln t & " = " & (if ct.endsWith("*"): "(" & ct & ")" else: "") & call & ";"
  if f.exc == "*": e.chk("PyErr_Occurred()", n)
  elif f.check: e.chk(t & " == " & f.exc & " && PyErr_Occurred()", n)
  else: e.chk(t & " == " & f.exc, n)
  t

proc exportKey(s: PSym): string =
  ## The name a module exports a proc by: its name and its parameters'
  ## types, which tell overloads apart.
  var params: seq[string]
  for i in 1 ..< s.typ.n.len: params.add typeToString(s.typ.n[i].typ)
  s.name.s & "(" & params.join(", ") & ")"

proc importedModule(e: var Emitter; name: string): string =
  ## Another of the run's modules, imported as this one starts.
  if name notin e.importedModules:
    e.importedModules[name] = "__ntc_m" & $(e.importedModules.len + 1)
  e.importedModules[name]

proc bundleSym(module: string; s: PSym): string =
  ## The C name of an exported proc of the module `module` (`av.packet`)
  ## where the run's modules are linked into one binary (NIMEXT_BUNDLE): a
  ## function of that binary, which the others call as C calls one, and
  ## the linker may inline. (Apart, each is static, and another module's is
  ## a pointer its exports give: see `importedProc`.)
  "__ntc_x_" & mangle(module & "." & exportKey(s))

proc importedProc(e: var Emitter; s: PSym; home: string): string =
  ## Another module's proc: a function pointer, from its exports; in a
  ## bundle, the function itself (see `bundleSym`).
  if s.id in e.imported: return e.imported[s.id]
  let v = "__ntc_i" & $(e.imported.len + 1) & "_" & mangle(s.name.s)
  e.imported[s.id] = v
  let m = e.importedModule(e.run.modules[home])
  let direct = sfCodegenDecl notin s.flags
  let x = bundleSym(e.run.modules[home], s)
  if direct:
    e.globals.add "#ifdef NIMEXT_BUNDLE\n__NTC_XSTATIC " & e.signature(s, x, names = false) &
      ";\n#define " & v & " " & x & "\n#else"
  e.globals.add "static " & e.signature(s, "(*" & v & ")", names = false) & ";"
  if direct:
    e.globals.add "#endif"
    e.importInits.add "#ifndef NIMEXT_BUNDLE"
  e.importInits.add "  *(void **)&" & v & " = __ntc_import_c(" & m & ", " &
    cstr(exportKey(s)) & ", " & cstr(e.signature(s, "", names = false)) & ");"
  e.importInits.add "  if (!" & v & ") return -1;"
  if direct: e.importInits.add "#endif"
  v

proc callProc(e: var Emitter; n: PNode; s: PSym): string =
  ## A call of a proc of the module (or C's): one that may raise says so by
  ## its result (see `emitProc`).
  if s.name.s == "$" and n.len == 2:
    let text = e.setText(n[1])   # (of a set: its members' names, as Nim's)
    if text.len > 0: return text
  var m = s.owner
  while m != nil and m.kind != skModule: m = m.owner
  if m != nil and m.name.s == "strutils" and s.name.s == "memmem" and sfImportc in s.flags:
    # (C's, which Windows has not: runtime.h's, on each system)
    return "__ntc_memmem(" & e.callArgs(n) & ")"
  if m != nil and m.name.s == "hashes" and s.name.s == "hiXorLo" and n.len == 3:
    # (the two halves of a 128-bit product, xor'ed: Nim's is C it emits
    # for each compiler; runtime.h's, the same on each)
    return "__ntc_hixorlo(" & e.callArgs(n) & ")"
  if m != nil and fromSystem(s) and s.name.s == "quit" and n.len in {2, 3}:
    # (the process ends, as Nim's does: by `Py_Exit`, which ends Python
    # first, so that what it has yet to write is written and what it runs
    # as it exits is run. With a message, on C's `stderr`, as Nim writes it.)
    if n.len == 3:
      let text = e.cVar("__ntc_seq")
      e.ln text & " = " & e.expr(n[1]) & ";"
      e.ln "fwrite(__NTC_CSTR(" & text & "), 1, (size_t)" & text & ".len, stderr);"
      e.ln "fputc('\\n', stderr);"
    e.ln "Py_Exit((int)(" & e.expr(n[^1]) & "));"
    return ""
  if m != nil and fromSystem(s) and s.name.s == "rawDataImpl" and n.len == 3:
    # (`readRawData(s, start)`: the string's bytes from `start`)
    var x = n[1]
    while x.kind in {nkCast, nkHiddenAddr, nkAddr, nkHiddenStdConv, nkConv} and x.len > 0:
      x = x[^1]
    if isNStr(x.typ):
      return "((char *)__NTC_CSTR(" & e.expr(x) & ") + (Py_ssize_t)(" & e.expr(n[2]) & "))"
  if m != nil and fromSystem(s) and s.name.s == "beginStore" and n.len >= 3:
    # (the string of a new length, and its bytes from `start`, which C
    # fills: NULL of none)
    var x = n[1]
    while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
    if isNStr(x.typ):
      let d = e.seqLv(x)
      e.chk("__ntc_seq_setlen(&" & d & ", " & e.expr(n[2]) & ", 1) < 0", n)
      return "(" & d & ".p ? __NTC_ITEMS(char, " & d & ") + (Py_ssize_t)(" &
        (if n.len > 3: e.expr(n[3]) else: "0") & ") : NULL)"
  if m != nil and fromSystem(s) and n.len >= 2:
    # (`alloc`, `dealloc` and theirs, of memory that is no collector's: C's)
    case s.name.s
    of "allocImpl", "allocSharedImpl", "alloc", "allocShared":
      return "malloc((size_t)(" & e.expr(n[1]) & "))"
    of "alloc0Impl", "allocShared0Impl", "alloc0", "allocShared0":
      return "calloc(1, (size_t)(" & e.expr(n[1]) & "))"
    of "deallocImpl", "deallocSharedImpl", "dealloc", "deallocShared":
      e.ln "free(" & e.expr(n[1]) & ");"
      return ""
    of "reset":
      if n.len == 2:
        # (`reset(x)`: what `x` holds given back, and it as it starts)
        var x = n[1]
        while x.kind in {nkHiddenAddr, nkAddr} and x.len == 1: x = x[0]
        let t = x.typ.skipTypes({tyVar})
        if isCSeq(t) and not e.objMade(x): e.ln "__ntc_seq_free(&" & e.seqLv(x) & ");"
        elif isCSeq(t) or isPy(t): e.setObj(e.exprRaw(x), e.itemDefault(t, n))
        elif e.ownsItems(t): e.clearTuple(e.expr(x), t, n)
        else:
          let c = e.expr(x)
          e.ln "memset(&" & c & ", 0, sizeof(" & c & "));"
        return ""
    of "copyMem", "moveMem":
      if n.len == 4:
        e.ln (if s.name.s == "copyMem": "memcpy(" else: "memmove(") & e.expr(n[1]) & ", " &
          e.expr(n[2]) & ", (size_t)(" & e.expr(n[3]) & "));"
        return ""
    of "zeroMem":
      if n.len == 3:
        e.ln "memset(" & e.expr(n[1]) & ", 0, (size_t)(" & e.expr(n[2]) & "));"
        return ""
    of "equalMem", "cmpMem":
      if n.len == 4:
        let c = "memcmp(" & e.expr(n[1]) & ", " & e.expr(n[2]) & ", (size_t)(" &
          e.expr(n[3]) & "))"
        return (if s.name.s == "equalMem": "(" & c & " == 0)" else: c)
    of "allocCStringArray":
      if n.len == 2:
        # (C's array of C's strings, a copy of each, with NULL after)
        let o = e.oaOf(n[1])
        let r = e.cVar("char **")
        e.ln r & " = __ntc_cstrarr_new(" & o & ".p, " & o & ".len);"
        e.chk("!" & r, n)
        return r
    of "deallocCStringArray":
      if n.len == 2:
        e.ln "__ntc_cstrarr_free(" & e.expr(n[1]) & ");"
        return ""
    of "reallocImpl", "reallocSharedImpl", "realloc", "reallocShared":
      if n.len == 3:
        return "realloc(" & e.expr(n[1]) & ", (size_t)(" & e.expr(n[2]) & "))"
    else: discard
  if m != nil and fromSystem(s) and s.name.s in ["endStore", "prepareMutation"] and n.len == 2:
    return ""   # (nothing to do, as Nim's: a string here is its own)
  let home = e.homeFile(s)
  let stub = stubOf(home)
  if stub.len > 0 and sfImportc notin s.flags:
    return e.stubCall(n, s, stub)
  if s.name.s == "contains" and n.len == 3 and isPy(n[1].typ) and
      s.typ.n.len == 3 and s.typ.n[1].sym.name.s == "a" and s.typ.n[2].sym.name.s == "b" and
      sfFromGeneric in s.flags:
    # (what the checker gives a class that Python's `in` asks, of no body:
    # Python's `in`; of a str, dict or set, its own, as `capiCall` has it)
    var d = n[1]
    while d.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv} and d.len == 2: d = d[1]
    let f = case builtinOf(d.typ)
            of "str": "__ntc_str_contains("
            of "dict": "PyDict_Contains("
            of "set", "frozenset": "PySet_Contains("
            else: "PySequence_Contains("
    let lit = if f == "PySet_Contains(": e.constSet(d) else: ""
    let r = e.cVar("int")
    e.ln r & " = " & f & (if lit.len > 0: lit else: e.obj(n[1])) & ", " &
      e.obj(n[2]) & ");"
    e.chk(r & " < 0", n)
    return r
  if sfImportc notin s.flags and home != e.ownFile and home in e.run.modules and
      sfExported notin s.flags and s.id notin e.run.shared and s.name.s in e.pyImports:
    # (one it does not export, imported as Python's, `from py/m import f`:
    # Python's call)
    var args: seq[DynArg]
    for i in 1 ..< n.len: args.add DynArg(kind: 'p', value: e.obj(n[i]))
    let r = e.dynCall("__ntc_py_" & mangle(s.name.s), "", "", args, n)
    if n.typ == nil or n.typ.isVoid or isPy(n.typ): return r
    return e.unboxed(n.typ, r, n)
  if sfImportc notin s.flags and home != e.ownFile and home in e.run.modules:
    # (another module's of the run: its function, which it exports)
    return e.resultOf(e.importedProc(s, home) & "(" & e.callArgs(n) & ")", s, n)
  if sfImportc notin s.flags and m != nil and home != e.ownFile:
    # (Nim's library: what Python has of it)
    block:
      let (done, code) = e.oaCall(n, s)
      if done: return code
    block:
      let (done, code) = e.seqCall(n, s)
      if done: return code
    if m.name.s == "exitprocs" and s.name.s == "addExitProc" and n.len == 2:
      # (run as the process ends: Python's `atexit`'s, the last added
      # first, as Nim's are, while Python still runs)
      let pt = n[1].typ.skipTypes({tyGenericInst, tyAlias})
      if pt.kind == tyProc and pt.callConv == ccClosure:
        e.chk("__ntc_add_exitproc(" & e.obj(n[1]) & ") < 0", n)
      else:
        e.chk("__ntc_add_exitfn((void *)" & e.expr(n[1]) & ") < 0", n)
      return ""
    if m.name.s == "algorithm":
      let (done, code) = e.algoCall(n, s)
      if done: return code
    if s.name.s == "$" and n.len == 2 and isNStr(n.typ) and not e.objMade(n):
      # (of an integer: its digits, as Nim writes them)
      let t = n[1].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
      let r = e.seqVar
      if t.kind in {tyUInt .. tyUInt64}:
        e.chk("__ntc_nstr_ull(&" & r & ", (unsigned long long)(" & e.expr(n[1]) & ")) < 0", n)
      else:
        e.chk("__ntc_nstr_ll(&" & r & ", (long long)(" & e.expr(n[1]) & ")) < 0", n)
      return r
    if s.name.s == "addInt" and n.len == 3 and isNStr(n[1].typ) and
        not e.objMade(seqArg(n[1])):
      # (its digits, after the string's)
      let t = n[2].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
      let dst = e.seqLv(n[1])
      if t.kind in {tyUInt .. tyUInt64}:
        e.chk("__ntc_nstr_addull(&" & dst & ", (unsigned long long)(" & e.expr(n[2]) &
          ")) < 0", n)
      else:
        e.chk("__ntc_nstr_addll(&" & dst & ", (long long)(" & e.expr(n[2]) & ")) < 0", n)
      return ""
    if s.name.s == "addFloat" and n.len == 3 and isNStr(n[1].typ) and
        not e.objMade(seqArg(n[1])):
      # (a float's text, after the string's)
      if n[2].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyFloat32:
        e.chk("__ntc_nstr_addf32(&" & e.seqLv(n[1]) & ", (float)(" & e.expr(n[2]) & ")) < 0", n)
      else:
        e.chk("__ntc_nstr_addf(&" & e.seqLv(n[1]) & ", (double)(" & e.expr(n[2]) & ")) < 0", n)
      return ""
    if s.name.s == "$" and n.len == 2:
      return e.objTmp("PyObject_Str(" & e.obj(n[1]) & ")", n)
    if s.name.s == "raiseAssert" and m.name.s == "assertions" and n.len == 2:
      # (Nim's `AssertionDefect` of the message: Python's AssertionError)
      let msg = e.expr(n[1])
      e.ln "PyErr_SetString(PyExc_AssertionError, __NTC_CSTR(" & msg & ")); " & e.failGoto(n)
      return ""
    if s.name.s == "failedAssertImpl" and n.len == 2:
      # (`assert c, msg`: Python's AssertionError, of the message after the
      # condition's text that Nim puts before it)
      var lit = n[1]
      while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
      var msg = ""
      if lit.kind in {nkStrLit .. nkTripleStrLit}:
        let t = lit.strVal
        let start = t.find(") `")
        if start >= 0:
          let stop = t.find("` ", start + 3)
          if stop >= 0: msg = t[stop + 2 .. ^1]
      if lit.kind in nkCallKinds and lit.len == 3 and lit[0].kind == nkSym and
          lit[0].sym.name.s == "&" and lit[1].kind in {nkStrLit .. nkTripleStrLit} and
          lit[1].strVal.endsWith("` "):
        # (`doAssert c, f(x)`: the place and the condition's text, then the
        # message, which Python's is alone)
        e.ln "PyErr_SetObject(PyExc_AssertionError, " & e.obj(lit[2]) & ");"
      elif msg.len == 0: e.ln "PyErr_SetNone(PyExc_AssertionError);"
      else: e.ln "PyErr_SetObject(PyExc_AssertionError, " & e.konst('s', msg) & ");"
      e.ln e.failGoto(n) & ";"
      return ""
    if s.name.s == "[]" and n.len == 3 and isBackwards(n[2]) and
        (n[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tyArray or
         constItems(n[1]) != nil):
      # (`a[^k]` of an array, or a constant seq: its item `len - k`, its
      # address as Nim's `var`)
      let (lo, hi) = e.arrayBounds(n[1])
      var arr = n[1]
      if arr.kind == nkHiddenAddr: arr = arr[0]
      while arr.kind in {nkHiddenStdConv, nkHiddenSubConv} and arr.len == 2: arr = arr[1]
      let at = $(hi - lo + 1) & " - (" & e.expr(backwardsOf(n[2])) & ")"
      return (if n.typ.kind == tyVar: "(&(" & e.expr(arr) & ")[" & at & "])"
              else: "(" & e.expr(arr) & ")[" & at & "]")
    if s.name.s == "[]" and n.len == 3 and isPy(n[1].typ) and isPy(n.typ):
      let r = e.cSlice(n[1], n[2])
      if r.len > 0: return r
    if s.name.s == "[]" and n.len == 3 and isPy(n[1].typ) and not isPy(n.typ) and
        builtinOf(n[1].typ) == "str" and n.typ.skipTypes(abstractRange).kind == tyChar:
      # (`s[^k]` of a str: its character, as `s[i]`'s)
      return e.strAt(n[1], n[2], n)
    if s.name.s == "[]" and n.len == 3 and isPy(n[1].typ):
      # (of a `def` proc's `*args`, a tuple: Python's)
      let r = e.objTmp("PyObject_GetItem(" & e.obj(n[1]) & ", " & e.indexKey(n[2]) & ")", n)
      if isPy(n.typ): return r
      return e.unboxed(n.typ, r, n)   # (a slice of it: a seq, of its items)
    if s.name.s == "contains" and n.len == 3 and not isPy(n[2].typ):
      var lit = n[1]
      while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
      if lit.kind == nkBracket:
        # (`x in [A, B]` of C values: C's tests)
        let x = e.cVar(e.cType(n[2].typ, n))
        e.ln x & " = " & e.expr(n[2]) & ";"
        var conds: seq[string]
        for it in lit: conds.add x & " == " & e.expr(it)
        return "(" & (if conds.len == 0: "0" else: conds.join(" || ")) & ")"
    if s.name.s == "repr" and n.len == 2:
      return e.objTmp("PyObject_Repr(" & e.obj(n[1]) & ")", n)
    if s.name.s == "getStackTrace" and n.len == 1:
      # (Nim's, compiled without its stack traces)
      return e.strLit("No stack traceback available\n")
    if s.name.s == "getCurrentExceptionMsg" and n.len == 1:
      # (of the exception being handled, as `e.msg` is: Python's `str` of
      # it; "" with none, as Nim's)
      return e.unboxed(n.typ, e.objTmp("__ntc_handled_msg()", n), n)
    if s.name.s in ["min", "max"] and n.len == 3 and not isPy(n.typ):
      let (a, b) = (e.cVar(e.cType(n.typ, n)), e.cVar(e.cType(n.typ, n)))
      e.ln a & " = " & e.expr(n[1]) & ";"   # (the first, before the second runs)
      e.ln b & " = " & e.expr(n[2]) & ";"
      # (Nim's: `if x <= y: x else: y`, and `if y <= x: x else: y`; which
      # of `0.0` and `-0.0` that gives is the C compiler's, as of Nim's C)
      return (if s.name.s == "min": "(" & a & " <= " & b else: "(" & b & " <= " & a) &
        " ? " & a & " : " & b & ")"
    if s.name.s in ["min", "max"] and n.len == 3 and isPy(n.typ):
      # (of two objects: Python's, `a` unless `b` is past it, as Cython's)
      let (a, b) = (e.obj(n[1]), e.obj(n[2]))
      let r = e.cVar("int")
      e.ln r & " = __ntc_cmp_bool(" & b & ", " & a & ", " &
        (if s.name.s == "min": "Py_LT" else: "Py_GT") & ");"
      e.chk(r & " < 0", n)
      return e.objTmp("Py_NewRef(" & r & " ? " & b & " : " & a & ")", n)
    if s.name.s == "cmp" and n.len == 3 and isNStr(n[1].typ) and isNStr(n[2].typ):
      return "__ntc_nstr_cmp(" & e.expr(n[1]) & ", " & e.expr(n[2]) & ")"   # (by bytes)
    if s.name.s == "cmp" and n.len == 3:
      # (Nim's: 0 where `a == b`, else -1 where `a < b`, else 1; of objects,
      # Python's operators)
      if isPy(n[1].typ) or isPy(n[2].typ):
        let r = e.cVar("int")
        e.ln r & " = __ntc_cmp3(" & e.obj(n[1]) & ", " & e.obj(n[2]) & ");"
        e.chk(r & " == -2", n)
        return r
      let (a, b) = (e.cVar(e.cType(n[1].typ, n)), e.cVar(e.cType(n[2].typ, n)))
      e.ln a & " = " & e.expr(n[1]) & ";"   # (the first, before the second runs)
      e.ln b & " = " & e.expr(n[2]) & ";"
      return "(" & a & " == " & b & " ? 0 : " & a & " < " & b & " ? -1 : 1)"
    if s.name.s == "round" and n.len == 3 and cNumber(n.typ) == 2:
      # (std/math's `round(x, places)`: `round(x * 10^p) / 10^p`, of T)
      let ct = e.cType(n.typ, n)
      let (x, m) = (e.cVar(ct), e.cVar(ct))
      e.ln x & " = " & e.expr(n[1]) & ";"   # (the first, before the second runs)
      e.ln m & " = (" & ct & ")pow(10.0, (double)(" & e.expr(n[2]) & "));"
      let r = if ct == "float": "roundf" else: "round"
      return "(" & r & "(" & x & " * " & m & ") / " & m & ")"
    if s.name.s == "/" and n.len == 3 and not isPy(n[1].typ) and not isPy(n[2].typ):
      # (Nim's `int / int`: of floats, C's, `inf` or `nan` of a 0)
      let (a, b) = (e.cVar("double"), e.cVar("double"))
      e.ln a & " = (double)(" & e.expr(n[1]) & "); " & b & " = (double)(" & e.expr(n[2]) & ");"
      return "(" & a & " / " & b & ")"
    if s.name.s == "abs" and n.len == 2 and not isPy(n.typ):
      # (of a C number: C's, as Cython's; an int's wraps, as its `-` does)
      if cNumber(n.typ) == 2: return "fabs(" & e.expr(n[1]) & ")"
      let x = e.cVar(e.cType(n.typ, n))
      e.ln x & " = " & e.expr(n[1]) & ";"
      return e.castTo(n.typ, "(" & x & " < 0 ? -" & x & " : " & x & ")", n)
    if s.name.s in ["[]", "[]="] and fromSystem(s) and n.len >= 3 and isNStr(n[1].typ) and
        e.sliceKey(n[2]) != nil:
      # (system's of a string and a slice, as Nim's: a copy of its bytes;
      # set, its bytes replaced, or spliced where the lengths differ)
      if s.name.s == "[]":
        let src = e.cVar("__ntc_seq")
        e.ln src & " = " & e.expr(n[1]) & ";"
        let (a, b) = e.nimSlice(n[2], src & ".len")
        let r = e.seqVar
        e.chk("__ntc_nstr_slice(&" & r & ", " & src & ", " & a & ", " & b & ") < 0", n)
        return r
      let dst = "&" & e.seqLv(n[1])
      let (a, b) = e.nimSlice(n[2], "(" & dst & ")->len")
      e.chk("__ntc_nstr_splice(" & dst & ", " & a & ", " & b & ", " & e.expr(n[3]) & ") < 0", n)
      return ""
    if s.name.s == "fastLog2" and m.name.s == "bitops" and n.len == 2:
      # (the highest bit set, -1 of none)
      return "__ntc_log2((unsigned long long)(" & e.expr(n[1]) & "))"
    if s.name.s in ["+%", "-%", "*%", "/%", "%%", "<%", "<=%"] and fromSystem(s) and
        n.len == 3 and not isPy(n[1].typ):
      # (system's of integers as unsigned ones: C's, which wraps)
      let ct = e.cType(n[1].typ, n)
      let ut = case ct
               of "Py_ssize_t": "size_t"
               of "int8_t", "int16_t", "int32_t", "int64_t": "u" & ct
               else: ct
      let op = s.name.s[0 ..< ^1]
      let (a, b) = (e.cVar(ct), e.cVar(ct))
      e.ln a & " = " & e.expr(n[1]) & ";"   # (the first, before the second runs)
      e.ln b & " = " & e.expr(n[2]) & ";"
      let r = "((" & ut & ")" & a & " " & op & " (" & ut & ")" & b & ")"
      return (if op in ["<", "<="]: r else: "((" & ct & ")" & r & ")")
    if s.name.s == "find" and fromSystem(s) and n.len == 3 and isNStr(n[1].typ) and
        n[2].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar:
      # (system's of a string and a character: where it first is, or -1)
      let src = e.expr(n[1])
      return "__ntc_nstr_findc(" & src & ", " & e.expr(n[2]) & ")"
    if s.name.s == "substr" and fromSystem(s) and isNStr(n.typ):
      # (system's: `s[first .. last]`, clamped to `s`, as Nim's; of an
      # openArray, a copy of it)
      let r = e.seqVar
      if n.len == 2 and isOpenArray(oaArg(n[1]).typ) or isOaSlice(oaArg(n[1])):
        let o = e.oaOf(n[1])
        e.chk("__ntc_nstr_of(&" & r & ", " & o & ".p, " & o & ".len) < 0", n)
      else:
        let src = e.expr(n[1])
        let first = if n.len > 2: "(Py_ssize_t)(" & e.expr(n[2]) & ")" else: "0"
        let last = if n.len > 3: "(Py_ssize_t)(" & e.expr(n[3]) & ")" else: "PY_SSIZE_T_MAX"
        e.chk("__ntc_nstr_sub(&" & r & ", " & src & ", " & first & ", " & last & ") < 0", n)
      return r
    if isAsciiCase(s) and n.len == 2:
      # (only the ASCII letters change, as Nim's do of a string's UTF-8
      # bytes: of a str, a new one, or itself of none to change; of a
      # character, C's)
      let upper = if s.name.s == "toUpperAscii": "1" else: "0"
      if isNStr(n.typ) and not e.objMade(n):
        let r = e.seqVar
        e.chk("__ntc_nstr_ascii(&" & r & ", " & e.expr(n[1]) & ", " & upper & ") < 0", n)
        return r
      if isPyItem(n.typ):
        return e.objTmp("__ntc_str_ascii_case(" & e.obj(n[1]) & ", " & upper & ")", n)
      # (in Nim's library, whose characters are a Nim string's, a `char`:
      # the function's is a `Py_UCS4`, a str's, which a module's may be)
      return (if e.fn.sym != nil and e.fn.sym.id in e.libUse: "(char)" else: "") &
        "__ntc_char_ascii_case(" & e.expr(n[1]) & ", " & upper & ")"
    e.fail(n, "Nim's `" & s.name.s & "` (of " & m.name.s & ") has no C yet")
  var args = e.callArgs(n)
  if s.id in e.nestedOf:
    # (see closures.nim: the env of the proc it is in)
    args = (if args.len > 0: args & ", " else: "") &
      e.envOf(e.fn.sym, e.nestedOf[s.id], n)
  e.resultOf(e.procName(s) & "(" & args & ")", s, n)

proc resultOf(e: var Emitter; call: string; s: PSym; n: PNode): string =
  ## The value of `call`, a call of `s`, which says by it whether it raised.
  if s.typ.returnType != nil and s.typ.returnType.kind == tyVar and isCSeq(s.typ.returnType):
    # (a `var` seq or string: where it is, which what follows reads)
    let r = e.cVar("__ntc_seq *")
    e.ln r & " = " & call & ";"
    if s.id in e.fallible: e.chk("PyErr_Occurred()", n)
    return r
  if isLentSeq(s.typ.returnType):
    # (a view of the caller's: its items borrowed)
    if s.id notin e.fallible: return call
    let r = e.cVar("__ntc_seq")
    e.ln r & " = " & call & ";"
    e.chk("PyErr_Occurred()", n)
    return r
  if isCSeq(s.typ.returnType):
    # (a seq it makes: the function's, to free, or for an assignment to take)
    let r = e.seqVar
    e.ln "{ __ntc_seq __r = " & call & "; __ntc_seq_move(&" & r & ", &__r); }"
    if s.id in e.fallible: e.chk("PyErr_Occurred()", n)
    return r
  let ret = s.typ.returnType
  if isArrayResult(ret) and sfImportc notin s.flags:
    # (in the struct C returns it in: its array)
    let r = e.cVar(e.arrayRet(ret, n))
    e.ln r & " = " & call & ";"
    if s.id in e.fallible: e.chk("PyErr_Occurred()", n)
    return r & ".a"
  if sfImportc in s.flags and isPy(ret):
    # (a C function's object: a new reference, NULL when it raised, as
    # Cython's `object` result; a `{.borrowed.}` one, the caller's own too)
    return e.objTmp((if s.hasPragma(["borrowed"]): "Py_XNewRef(" & call & ")" else: call), n)
  if e.ownsItems(ret):
    # (a tuple of objects, which its caller holds until the statement ends)
    let r = e.tupleTmp(ret, call, n)
    if s.id in e.fallible: e.chk("PyErr_Occurred()", n)
    return r
  if s.id notin e.fallible: return call
  if isPy(ret): e.objTmp(call, n)
  elif ret.isVoid:
    e.chk(call & " < 0", n)
    ""
  else:
    let t = e.cVar(e.cType(ret, n))
    e.ln t & " = " & call & ";"
    case ret.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
    of tyInt .. tyUInt64, tyChar, tyEnum:
      e.chk(t & " == " & e.castTo(ret, "-1", n) & " && PyErr_Occurred()", n)
    else: e.chk("PyErr_Occurred()", n)
    t

proc dotCalled(e: Emitter; n: PNode): bool =
  ## Whether the call was written `x.f(...)`: a `.` before its name, in the
  ## text Nim read. (Nim keeps no mark of it on the call it resolves.)
  # (and its first argument before it: `M.f(x)` names a module's `f`)
  if not e.dotBefore(n[0]): return false
  if n.len < 2: return true
  var x = n[1]
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv,
      nkHiddenAddr, nkHiddenDeref} and x.len > 0:
    x = x[^1]
  let (a, b) = (x.info, n[0].info)
  a.fileIndex != b.fileIndex or a.line < b.line or a.line == b.line and a.col < b.col

proc fmtFind(e: Emitter; n: PNode): int =
  ## Where the name `n` is in the f-string part being made, or -1.
  if n.kind != nkSym: return -1
  let name = n.sym.name.s
  var at = e.fmtText.find(name)
  while at >= 0:
    let stop = at + name.len
    if (at == 0 or e.fmtText[at - 1] notin IdentChars) and
        (stop >= e.fmtText.len or e.fmtText[stop] notin IdentChars):
      return at
    at = e.fmtText.find(name, stop)
  -1

proc parenAfter(e: Emitter; n: PNode): bool =
  ## Whether the text Nim read has a `(` after `n`, a name.
  if e.fmtText.len > 0:
    var c = e.fmtFind(n)
    if c < 0: return false
    c += n.sym.name.s.len
    while c < e.fmtText.len and e.fmtText[c] == ' ': inc c
    return c < e.fmtText.len and e.fmtText[c] == '('
  let info = n.info
  let path = toFullPath(e.conf, info.fileIndex)
  let line = info.line.int
  if path notin e.sources or line notin 1 .. e.sources[path].len: return false
  let text = e.sources[path][line - 1]
  var c = info.col.int
  while c < text.len and text[c] in IdentChars + {'`'}: inc c
  c < text.len and text[c] == '('

proc dotBefore(e: Emitter; n: PNode): bool =
  ## Whether the text Nim read has a `.` before `n`.
  if e.fmtText.len > 0:
    var c = e.fmtFind(n) - 1
    while c >= 0 and e.fmtText[c] == ' ': dec c
    return c >= 0 and e.fmtText[c] == '.'
  let info = n.info
  let path = toFullPath(e.conf, info.fileIndex)
  let line = info.line.int
  if path notin e.sources or line notin 1 .. e.sources[path].len: return false
  let text = e.sources[path][line - 1]
  var c = info.col.int - 1
  while c >= 0 and text[c] in {' ', '\t'}: dec c
  c >= 0 and text[c] == '.'

proc cByteRead(e: Emitter; n: PNode): string =
  ## The C byte that `n`, a conversion to a C number of a loop's variable
  ## over a bytes, reads (see `pyLoop`); else "".
  if e.fn.cBytes.len == 0 or n.typ == nil or isPy(n.typ) or
      kindOf(n.typ) notin {kInt, kFloat}:
    return ""
  var a: PNode = nil
  if n.kind == nkHiddenCallConv and n.len == 2 and n[0].kind == nkSym and
      n[0].sym.kind == skConverter:
    a = n[1]
  elif n.kind in {nkConv, nkHiddenStdConv} and n.len == 2:
    a = n[1]
  if a == nil: return ""
  while a.kind in {nkHiddenSubConv, nkHiddenStdConv} and a.len == 2: a = a[1]
  if a.kind == nkSym: e.fn.cBytes.getOrDefault(a.sym.id, "") else: ""

proc onlyCNumber(body: PNode; s: PSym): bool =
  ## Whether `body` reads the variable `s` only as a C number: each read a
  ## conversion of it, which `cByteRead` takes.
  var ok = true
  proc walk(n, parent, grand: PNode) =
    if not ok: return
    if n.kind == nkSym:
      if n.sym.id != s.id: return
      var conv = parent
      if conv != nil and conv.kind in {nkHiddenSubConv, nkHiddenStdConv} and
          conv.typ != nil and isPy(conv.typ):
        conv = grand
      if conv == nil or conv.typ == nil or isPy(conv.typ) or
          kindOf(conv.typ) notin {kInt, kFloat} or
          not (conv.kind == nkHiddenCallConv and conv[0].kind == nkSym and
               conv[0].sym.kind == skConverter or
               conv.kind in {nkConv, nkHiddenStdConv}):
        ok = false
      return
    if n.kind in {nkLambda, nkDo, nkProcDef, nkFuncDef, nkIteratorDef}:
      if n.safeLen > bodyPos and n[bodyPos] != nil: walk(n[bodyPos], nil, nil)
      return
    for i in 0 ..< n.safeLen:
      if n[i] != nil: walk(n[i], n, parent)
  walk(body, nil, nil)
  ok

proc exprRaw(e: var Emitter; n: PNode): string =
  if e.fn.held.len > 0 and cast[pointer](n) in e.fn.held:
    return e.fn.held[cast[pointer](n)]
  block:
    let b = e.cByteRead(n)
    if b.len > 0: return e.castTo(n.typ, b, n)
  if isPy(n.typ) and (n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} or
      n.kind in nkCallKinds and n.len == 2 and n[0].kind == nkSym and n[0].sym.kind == skConverter):
    let attr = e.boxedAttr(n)
    if attr.len > 0: return attr
  if n.kind == nkHiddenCallConv and n.len == 2 and n[0].kind == nkSym and
      n[0].sym.name.s == "strToChars" and n[1].kind in {nkStrLit .. nkTripleStrLit}:
    return "(char *)" & cstr(n[1].strVal)   # (a literal as `char *`: C's own)
  case n.kind
  of nkSym:
    let s = n.sym
    case s.kind
    of skParam, skVar, skLet, skForVar, skResult, skTemp:
      if s.id in e.fn.deleted and not (n.typ != nil and n.typ.kind == tyVar):
        let name = e.localName(s)
        e.chk("!" & name & " && (PyErr_Format(PyExc_UnboundLocalError, " &
          "\"cannot access local variable '%s' where it is not associated with a value\", \"" &
          s.name.s & "\"), 1)", n)
        return name
      if isPyClassOf(s.typ) and s.kind == skLet and sfGlobal notin s.flags and
          s.name.s.endsWith("PyClass") and s.name.s[0 ..< ^7] in e.localPyImports:
        # (`from py/m import C` in a proc: Python's import, as it runs)
        let (module, name) = e.localPyImports[s.name.s[0 ..< ^7]]
        let m = e.objTmp("__ntc_import_mod(" & e.konst('n', module) & ")", n)
        return e.objTmp("__ntc_import_from(" & m & ", " & e.konst('n', name) & ")", n)
      if isPyClassOf(s.typ) and s.kind in {skLet, skVar, skConst} and
          sfGlobal in s.flags:
        # (`CPyClass`: the class)
        if s.name.s.endsWith("PyClass") and s.name.s[0 ..< ^7] in e.pyImports:
          return "__ntc_py_" & mangle(s.name.s[0 ..< ^7])   # (a Python module's)
        let c = e.classValue(s.typ)
        if c != nil: return c.tyVar
        let inner = s.typ.skipTypes({tyAlias}).firstGenericParam
        let pc = e.pyClassOf(inner)
        if pc != nil: return pc.tyVar
        let b = builtinOf(inner)
        if b.len > 0: return typeObj(b)
        let tn = typeToString(inner.skipTypes({tyAlias}))
        if tn in classValues:
          # (`object`, `int`, ...: Python's builtins, as values)
          return "(PyObject *)&" & classValues[tn]
        e.fail(n, "a class of Python's (`" & typeToString(inner) &
          "`) as a value is not done yet")
      if sfGlobal in s.flags:
        if s.owner == nil or s.owner.kind != skModule:
          e.fail(n, "a {.global.} variable of a proc is not done yet")
        let home = e.homeFile(s)
        if fromPrelude(s):
          # (one of prelude.nim's names for Python's own values)
          case s.name.s
          of "NotImplemented": return "Py_NotImplemented"
          of "Ellipsis": return "Py_Ellipsis"
          of "inf": return "INFINITY"
          of "nan": return "NAN"
          of "=name": return e.objTmp("__ntc_global(" & e.konst('n', "__name__") & ")", n)
          else: discard
        if stubOf(home).len > 0 and sfImportc notin s.flags:
          return s.name.s   # (a C variable of Cython's own modules: `stderr`)
        if sfImportc notin s.flags and home != e.ownFile and home in e.run.modules and
            e.pushedHeader(s).len == 0 and not (isPyModule(s) and s in e.symbols):
          # (not a Python module that this one imports as well: its own,
          # though the checker declares it once for an import cycle)
          # (another module's of the run: through the address it exports)
          if s.id notin e.imported:
            let v = "__ntc_iv" & $(e.imported.len + 1) & "_" & mangle(s.name.s)
            e.imported[s.id] = v
            let m = e.importedModule(e.run.modules[home])
            let ct = e.cType(s.typ, n)
            e.globals.add "static " & ct & " *" & v & ";"
            e.importInits.add "  " & v & " = (" & ct & " *)__ntc_import_c(" & m & ", " &
              cstr("var " & s.name.s) & ", " & cstr(ct) & ");"
            e.importInits.add "  if (!" & v & ") return -1;"
          return "(*" & e.imported[s.id] & ")"
        if sfImportc notin s.flags and home != e.ownFile and home notin e.run.modules and
            moduleOf(s) != nil and e.nimSourced(moduleOf(s)) and e.pushedHeader(s).len == 0:
          # (one of Nim's library's that nimext compiles, `std/cmdline`'s
          # `ownArgv`: this module's own, zeroed, as Nim's default is)
          let name = e.globalName(s)
          if s.id notin e.libGlobals:
            var first = ""
            if s.ast != nil and s.ast.kind == nkIdentDefs and s.ast[^1].kind != nkEmpty:
              # (a number, a character or an enum's value, `var on* = false`:
              # what C's variable starts as)
              var v = s.ast[^1]
              while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2: v = v[1]
              if v.kind notin {nkCharLit .. nkFloat128Lit} and
                  not (v.kind == nkSym and v.sym.kind == skEnumField):
                e.fail(n, "Nim's variable `" & s.name.s & "` (of " & moduleOf(s).name.s &
                  "), which is given a value, is not done yet")
              first = " = " & e.expr(s.ast[^1])
            e.libGlobals.incl s.id
            e.globals.add "static " & e.decl(s.typ, name, n) & first & ";"
            if isPy(s.typ):
              # (Nim's `nil`, None here, from the module's start)
              e.importInits.add "  " & name & " = Py_NewRef(Py_None);"
          return name
        return e.globalName(s)
      if s.kind == skParam and isOutVar(s.typ) or s.id in e.fn.itemPtrs:
        return "(*" & e.localName(s) & ")"   # (the caller's variable, the seq's item)
      e.localName(s)
    of skConst:
      if s.magic in {mHostOS, mHostCPU}:
        # (the system's or processor's name, as Nim's: each compiled for
        # one, `hostCPU` of i386 its own; see platforms.nim)
        let name = if s.magic == mHostOS: platform.OS[e.conf.target.targetOS].name
                   else: platform.CPU[e.conf.target.targetCPU].name
        let lit = newStrNode(nkStrLit, name.toLowerAscii)
        lit.typ = s.typ
        lit.info = n.info
        return e.expr(lit)
      let stub = stubOf(e.homeFile(s))
      if stub.len > 0:
        # (one of Cython's own modules': C's, by its name, as `EAGAIN`,
        # whose value is the platform's)
        let f = stdFunc(stub, s.name.s)
        if f.header.len > 0:
          if f.header != "*":
            let h = if f.header[0] in {'<', '"'}: f.header else: "<" & f.header & ">"
            if h notin e.headers and h != "<Python.h>": e.headers.add h
          return e.castTo(s.typ, f.c, n)
      if s.astdef == nil: e.fail(n, "a constant with no value")
      if isPy(s.typ) and s.astdef.kind == nkNilLit:
        # (one that a call makes, `sorted(["b", "a"])`: Nim cannot run it
        # when compiling)
        e.fail(n, "`" & s.name.s & "`, a const of a Python object that a call " &
          "makes, which Nim cannot compute when compiling: declare it with `let`")
      e.expr(s.astdef)
    of skEnumField: e.enumValue(s.typ, s.position, n)
    of skProc, skFunc:
      if s.id in e.nestedOf: e.closureValue(s, n)   # (a closure, as a value)
      else: e.procName(s)
    of skType:
      # (a class, as a value: `warnings.warn(m, DeprecationWarning)`)
      e.classObj(s.typ, n)
    else: e.fail(n, "no C yet for a " & $s.kind)
  of nkCharLit: e.castTo(n.typ, $n.intVal, n)
  of nkIntLit .. nkInt64Lit:
    let v = n.intVal
    if n.typ != nil and n.typ.skipTypes(abstractRange).kind == tyEnum:
      return e.enumValue(n.typ, int(v), n)
    let lit = cIntLit(v)
    if n.typ != nil and n.typ.skipTypes(abstractRange).kind in
        {tyInt .. tyUInt64, tyChar}:
      e.castTo(n.typ, lit, n)
    else: lit
  of nkUIntLit .. nkUInt64Lit:
    e.castTo(n.typ, $cast[uint64](n.intVal) & "ULL", n)
  of nkFloatLit .. nkFloat64Lit:
    let f = n.floatVal
    if f != f: "NAN"   # (Nim's `NaN` and `Inf`: C's)
    elif f == Inf: "INFINITY"
    elif f == NegInf: "(-INFINITY)"
    else: $f
  of nkStrLit .. nkTripleStrLit:
    if isPy(n.typ): e.konst('s', n.strVal)   # (a `str`, made as the module starts)
    elif isNStr(n.typ): e.strLit(n.strVal)
    else: cstr(n.strVal)
  of nkNilLit: (if isPy(n.typ): "Py_None" else: "NULL")
  of nkCallKinds:
    if n[0].kind != nkSym or n[0].sym.kind in {skParam, skVar, skLet, skTemp,
        skForVar, skResult}:
      return e.closureCall(n)
    var s = n[0].sym
    if s.kind in {skProc, skFunc} and sfBorrow in s.flags and s.ast != nil and
        s.ast.len > bodyPos and s.ast[bodyPos].kind == nkSym:
      # (a `{.borrow.}` proc, `$` of a `distinct int`: the proc it borrows)
      let c = copyNode(n)
      c.add s.ast[bodyPos]
      for i in 1 ..< n.len: c.add n[i]
      return e.expr(c)
    if s.magic != mNone: return e.magicCall(n, s.magic)
    if fromPrelude(s) and s.kind != skConverter:
      if isNStr(n.typ) and n.typ.kind != tyVar and e.run.pyStrType != nil:
        # (prelude.nim's of a Nim string, which it gives as Python's str: as
        # though of a `PyStr`; see `objMade`)
        let t = n.typ
        n.typ = e.run.pyStrType
        try: result = e.preludeCall(n, s)
        finally: n.typ = t
        return
      return e.preludeCall(n, s)
    if s.name.s == "addQuoted" and n.len == 3 and isPy(n[2].typ) and fromSystem(s):
      # (a Python object in a tuple's or an object's `$`: its `repr`, as a
      # tuple of Python's shows it)
      let o = e.objTmp("PyObject_Repr(" & e.obj(n[2]) & ")", n)
      let q = e.seqVar
      e.chk("__ntc_nstr_unbox(" & o & ", &" & q & ") < 0", n)
      e.chk("__ntc_nstr_adds(&" & e.seqLv(n[1]) & ", __NTC_CSTR(" & q & "), " & q & ".len) < 0", n)
      return ""
    if s.id in e.twinOf:
      # (a generator's maker, where no loop calls it: its object)
      return e.objTmp(e.procName(e.twinOf[s.id]) & "(" & e.callArgs(n) & ")", n)
    if s.owner != nil and s.owner.kind == skModule and s.owner.name.s == "nimext_shared":
      # (a member that two classes have, the checker's, of an unchecked
      # value: Python's lookup)
      var recv = n[1]   # (through the shared proc's `PyObject` parameter)
      while recv.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
          recv.len == 2 and isPy(recv[1].typ):
        recv = recv[1]
      # (of bytes, a literal is bytes, but to `decode`, as `callMethod` has it)
      let bytesLits = builtinOf(recv.typ) in ["bytes", "bytearray"] and
        attrName(s.name.s) != "decode"
      var args: seq[DynArg]
      if n.len > 2:
        for a in bracketItems(n[2]):
          let lit = if bytesLits: strLitOf(a) else: nil
          args.add DynArg(kind: 'p',
            value: (if lit != nil: e.konst('b', bytesOf(lit)) else: e.obj(a)))
      if args.len == 0 and not e.parenAfter(n[0]):
        # (`x.f`, of no parentheses: Python's attribute)
        return e.objTmp("PyObject_GetAttr(" & e.obj(n[1]) & ", " &
          e.konst('n', attrName(s.name.s)) & ")", n)
      let o = e.obj(n[1])
      if builtinOf(recv.typ).len > 0:
        # (of a dict, str, ...: its own, as `callMethod` has it)
        let r = e.builtinMethod(recv, o, attrName(s.name.s),
          (if n.len > 2: bracketItems(n[2]) else: @[]), args, n)
        if r.len > 0: return r
      return e.dynCall("", o, attrName(s.name.s), args, n)
    if s.kind == skConverter and s.id notin e.instanceIds:
      # (not one of Nim's library that nimext compiles, see `libProc`: a
      # proc, called)
      if n.len != 2: e.fail(n, "a converter of " & $(n.len - 1) & " arguments")
      if s.name.s == "litBytes" and fromPrelude(s):
        # (a string literal where bytes are expected: its bytes, a constant)
        let lit = strLitOf(n[1])
        if lit == nil: e.fail(n, "bytes of no literal")
        return e.konst('b', bytesOf(lit))
      return e.convert(n[1], n.typ, n)
    if n.len >= 2 and e.dotCalled(n) and isClass(n[1].typ):
      var o = n[1]
      while o.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv, nkConv} and
          o.len == 2:
        o = o[1]
      if o != n[1] and isPy(o.typ) and not isClass(o.typ) and not isPyClassOf(o.typ):
        # (`x.f` of an unchecked object, which Nim takes for a class's to call
        # the class's `f`: Python's attribute, or method, as the translator
        # writes it)
        let r =
          if s.hasPragma(["property"]) and n.len == 2:
            e.objTmp("PyObject_GetAttr(" & e.obj(o) & ", " & e.konst('n', s.name.s) & ")", n)
          else:
            var args: seq[DynArg]
            for i in 2 ..< n.len: args.add DynArg(kind: 'p', value: e.obj(n[i]))
            e.dynCall("", e.obj(o), attrName(s.name.s), args, n)
        if n.typ == nil or n.typ.isVoid or isPy(n.typ): return r
        return e.unboxed(n.typ, r, n)
    if s.kind == skMethod: return e.methodCall(n, s)
    if specialName(s).len > 0 and e.methodClass(s) != nil:
      return e.specialCall(n, s, specialName(s))
    if e.pyMethodClass(s) != nil:
      if s.hasPragma(["property"]) and not s.name.s.endsWith("=") and n.len == 2:
        # (a property's: Python's attribute)
        let r = e.objTmp("PyObject_GetAttr(" & e.obj(n[1]) & ", " &
          e.konst('n', s.name.s) & ")", n)
        return (if isPy(n.typ): r else: e.unboxed(n.typ, r, n))
      if s.name.s.len > 1 and s.name.s.endsWith("=") and s.name.s notin ["[]=", "=="] and
          n.len == 3:
        e.chk("PyObject_SetAttr(" & e.obj(n[1]) & ", " & e.konst('n', s.name.s[0 ..< ^1]) &
          ", " & e.obj(n[2]) & ") < 0", n)
        return ""
      return e.specialCall(n, s, pyMethodName(s))
    if e.dotCalled(n) and n.len >= 2 and isPy(n[1].typ) and
        not isClass(n[1].typ) and not isAsciiCase(s):
      # (`x.f()` of a Python object is its method, as the translator writes
      # it, though Nim takes the module's `f`; not of the procs of Nim's
      # library it gives Python, which `callProc` has)
      # (with the arguments the source writes: not the defaults Nim fills
      # in, nor an empty `**kwargs`; varargs written one by one are so)
      var args: seq[DynArg]
      # (of bytes, a literal is bytes, but to `decode`, as `callMethod` has it)
      var recv = n[1]
      while recv.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
          recv.len == 2 and isPy(recv[1].typ):
        recv = recv[1]
      let bytesLits = builtinOf(recv.typ) in ["bytes", "bytearray"] and s.name.s != "decode"
      proc arg(e: var Emitter; x: PNode): string =
        let lit = if bytesLits: strLitOf(x) else: nil
        if lit != nil: e.konst('b', bytesOf(lit)) else: e.obj(x)
      for i in 2 ..< n.len:
        let p = if i < s.typ.n.len and s.typ.n[i].kind == nkSym: s.typ.n[i].sym else: nil
        var a = n[i]
        while a.kind in {nkHiddenStdConv, nkHiddenSubConv} and a.len == 2: a = a[1]
        if p != nil and p.ast != nil and n[i].info == p.ast.info: continue
        let pt = if p != nil: typeToString(p.typ.skipTypes({tyVar})) else: ""
        if pt == "PyKwargs":
          if a.kind != nkNilLit: args.add DynArg(kind: '%', value: e.obj(a))
        elif p != nil and p.typ.skipTypes({tyVar}).kind == tyVarargs and a.kind == nkBracket:
          for it in a: args.add DynArg(kind: 'p', value: e.arg(it))
        else: args.add DynArg(kind: 'p', value: e.arg(n[i]))
      let r = e.dynCall("", e.obj(n[1]), s.name.s, args, n)
      if n.typ == nil or n.typ.isVoid or isPy(n.typ): return r
      return e.unboxed(n.typ, r, n)   # (`b.find(x)`, Nim's `int`)
    e.callProc(n, s)
  of nkConv, nkHiddenStdConv, nkHiddenSubConv, nkCast:
    if n.len == 2 and n[1].kind == nkNilLit and n.typ != nil and not isPy(n.typ) and
        n.typ.skipTypes(abstractInst + {tyAlias}).kind in {tyPtr, tyPointer, tyCstring}:
      return "NULL"   # (`nil.pointer`: C's, no None)
    # (a `cast` of a float as an integer, or of an integer as a float: its
    # bits, as Nim's, where C's cast would convert the value)
    let (ft, tt) = (n[1].typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}),
                    n.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}))
    const floats = {tyFloat .. tyFloat64}
    const ints = {tyInt .. tyInt64, tyUInt .. tyUInt64}
    if n.kind == nkCast and not isPy(n[1].typ) and not isPy(n.typ) and
        (ft.kind in floats and tt.kind in ints or ft.kind in ints and tt.kind in floats):
      let src = e.cVar(e.cType(n[1].typ, n))
      e.ln src & " = " & e.expr(n[1]) & ";"
      let dst = e.cVar(e.cType(n.typ, n))
      e.ln "memcpy(&" & dst & ", &" & src & ", sizeof(" & dst & ") < sizeof(" & src &
        ") ? sizeof(" & dst & ") : sizeof(" & src & "));"
      return dst
    if isOpenArray(n.typ) and n.kind != nkCast: return e.oaOf(n)   # (a view of `n[1]`'s items)
    let src = n[1]
    let src0 = src.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyRange})
    let to = n.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyRange})
    if isCSeq(n.typ) and src.typ != nil and
        src.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind == tySequence and
        src.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).elementType.kind == tyEmpty:
      return "((__ntc_seq){0})"   # (`@[]`, of no items yet: Nim's empty seq)
    if rangeChecked(n):
      # (into a range, `Natural` say: checked as Nim checks it, a
      # `RangeDefect`)
      let rt = n.typ.skipTypes({tyGenericInst, tyAlias, tySink})
      let st = src.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar})
      let (lo, hi) = (firstOrd(e.conf, rt), lastOrd(e.conf, rt))
      var tests: seq[string]
      let v = e.cVar("long long")
      e.ln v & " = (long long)(" & e.expr(src) & ");"
      if firstOrd(e.conf, st) < lo: tests.add v & " < " & $toInt64(lo) & "LL"
      if lastOrd(e.conf, st) > hi: tests.add v & " > " & $toInt64(hi) & "LL"
      e.chk("(" & tests.join(" || ") & ") && __ntc_range_err(" & v & ", " &
        $toInt64(lo) & "LL, " & $toInt64(hi) & "LL)", n)
      return e.castTo(n.typ, v, n)
    if isPy(src.typ) and isPy(n.typ):
      if n.kind == nkConv and e.typeTest(n.typ) != e.typeTest(src.typ):
        # (`B(a)` of a class: the object itself, checked as a `B` when `B`
        # derives from `a`'s class, as Nim's conversion is; nil passes)
        let x = e.expr(src)
        e.checked(x, n.typ, n)
        return x
      return e.expr(src)
    if src.kind in {nkStrLit .. nkTripleStrLit} and to.kind == tyCstring:
      return cstr(src.strVal)   # (a literal, C's own)
    if isNStr(src.typ) and to.kind == tyCstring:
      return "__NTC_CSTR(" & e.expr(src) & ")"   # (its bytes, NUL after them)
    if n.kind == nkCast and typeToString(src.typ.skipTypes({tyAlias, tyVar})) == "PyFloat" and
        to.kind in {tyInt .. tyInt64, tyUInt .. tyUInt64}:
      # (`cast[int64](x * n)` of a float: C's, which truncates, as the
      # translator's C arithmetic gives it)
      let d = e.cVar("double")
      e.ln d & " = PyFloat_AsDouble(" & e.obj(src) & ");"
      e.chk(d & " == -1 && PyErr_Occurred()", n)
      return e.castTo(n.typ, d, n)
    if isPy(src.typ) and to.kind in {tyInt .. tyUInt64, tyFloat .. tyFloat128, tyBool, tyChar}:
      let b = e.bytesAt(src)
      if b.len > 0: return e.castTo(n.typ, b, n)   # (`int(b[i])`: the byte, C's)
      return e.unboxed(n.typ, e.obj(src), n)   # (`cast[cint](n)` of an `int` object)
    if isPy(src.typ) and (to.kind == tyCstring or to.kind == tyPtr and
        to.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
          {tyChar, tyInt8, tyUInt8}):
      return e.unboxed(n.typ, e.obj(src), n)   # (`<char *>b` of bytes: its buffer, Cython's)
    if src0.kind == tyArray and to.kind in {tyPtr, tyArray, tyOpenArray}:
      e.expr(src)   # (an array is its first item's address to C)
    elif to.kind == tyArray or src0.kind == tyNil: e.expr(src)
    elif src0.skipTypes(abstractRange).kind == tyChar and
        to.skipTypes(abstractRange).kind in {tyInt .. tyUInt64, tyFloat .. tyFloat128}:
      # (Nim's `char` is 0 .. 255, where C's may be signed)
      e.castTo(n.typ, "(unsigned char)(" & e.expr(src) & ")", n)
    else: e.castTo(n.typ, e.expr(src), n)
  of nkHiddenAddr, nkAddr:
    # (an object's `lent` or `var` is the object: a `PyObject *`)
    # (Nim's, for a `lent` result, though it types it a `ptr`)
    if isNStr(n[0].typ) and e.objMade(n[0]) and n.typ != nil and n.typ.kind in {tyVar, tyPtr}:
      e.fail(n, "a string that a tuple or an object holds, passed to a `var` " &
        "parameter or taken by its address, is not done yet: use a variable")
    if n.kind == nkHiddenAddr and isPy(n[0].typ): e.expr(n[0])
    elif n.kind == nkHiddenAddr and isOpenArray(n.typ): e.oaOf(n)   # (a `var` one: the same)
    else: "(&" & e.expr(n[0]) & ")"
  of nkHiddenDeref, nkDerefExpr:
    # (an object's `lent` or `var` is the object: a `PyObject *`)
    if n.kind == nkHiddenDeref and isPy(n.typ) and isPy(n[0].typ): e.expr(n[0])
    elif isLentSeq(n[0].typ): e.expr(n[0])   # (a view: the seq itself)
    elif n[0].kind in nkCallKinds and n[0][0].kind == nkSym and
        n[0][0].sym.id in unlented:
      e.expr(n[0])   # (its `lent T` is given as a `T`: see `unlent`)
    elif n.kind == nkHiddenDeref and isOpenArray(n[0].typ): e.expr(n[0])   # (a `var` one's)
    elif n.typ != nil and n.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).kind ==
        tyUncheckedArray:
      e.expr(n[0])   # (`p[]` of a `ptr UncheckedArray[T]`, C's `T *`: the pointer)
    elif e.refBoxed(n[0].typ):
      # (Nim's `ref` of an object that is no class, `TableRef`: what its
      # box holds, see `mNew`)
      "(*__NTC_REF(" & e.cType(n.typ, n) & ", " & e.expr(n[0]) & "))"
    else: "(*" & e.expr(n[0]) & ")"
  of nkTupleConstr:
    var items: seq[string]
    for it in n:
      let v = if it.kind == nkExprColonExpr: it[1] else: it
      let lit = v.skipConv
      if isConstSeq(lit):
        # (what Nim made when compiling, `("a", @[1, 2])` of a const: a
        # seq of the module's, which no one owns)
        let made = e.constSeq(lit, v)
        if made.len == 0: e.fail(v, "a constant seq of these items is not done yet")
        items.add "((__ntc_seq)" & made & ")"
        continue
      let c = if isPy(v.typ): e.stored(v, nil) else: e.expr(v)
      # (lent: a variable that holds the tuple takes references of its own;
      # a seq read into it is copied, as Nim's is)
      items.add c
    "((" & e.cType(n.typ, n) & "){" & (if items.len == 0: "0" else: items.join(", ")) & "})"
  of nkBracket:
    if isOpenArray(n.typ): return e.oaOf(n)   # (`varargs`' items)
    let a = n.typ.skipTypes({tyGenericInst, tyAlias})
    if a.elementType.kind == tyEmpty or isPyItem(a.elementType) and
        not (a.kind in {tySequence, tyArray} and isNStr(a.elementType)):
      # (a `def` proc's `*args`: Python's tuple of them; not a constant
      # seq of strings, Nim's, whose items are its literals)
      var vals: seq[string]
      for it in n: vals.add e.obj(it)
      return e.packTuple(vals, n)
    # (an array's items: a compound literal, which C copies from; so too a
    # constant seq's, as Nim made it at compile time)
    proc item(e: var Emitter; it: PNode): string =
      # (an array item of an array, `[[1, 2], [3, 4]]`: its own braces, as
      # C initializes a row; a compound literal there would be a pointer)
      let k = it.skipConv
      if k.kind == nkBracket and k.typ != nil and
          k.typ.skipTypes({tyGenericInst, tyAlias}).kind == tyArray and
          not isPyItem(k.typ.skipTypes({tyGenericInst, tyAlias}).elementType):
        var inner: seq[string]
        for x in k: inner.add e.item(x)
        "{" & inner.join(", ") & "}"
      elif isConstSeq(k):
        # (a seq that is an item, `[@[1], @[2, 3]]`: the module's own)
        let made = e.constSeq(k, it)
        if made.len == 0: e.fail(it, "a constant seq of these items is not done yet")
        "((__ntc_seq)" & made & ")"
      else: e.expr(it)
    var items: seq[string]
    for it in n: items.add e.item(it)
    if a.kind == tySequence:
      if n.len == 0: e.fail(n, "an empty constant seq is not done yet")
      return "((" & e.decl(a.elementType, "", n).strip & " [" & $n.len & "]){" &
        items.join(", ") & "})"
    if n.len > arrayItemsMax and a.elementType.skipTypes({tyGenericInst, tyAlias}).kind != tyArray:
      # (a long constant's, `colors`' names: C's literal, which owns nothing)
      return "((" & e.decl(a.elementType, "", n).strip & " [" & $n.len & "]){" &
        items.join(", ") & "})"
    "((" & e.decl(a, "", n).strip & "){" & items.join(", ") & "})"
  of nkBracketExpr:
    let a = n[0].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    if a.kind == tyTuple:
      if n[1].kind notin {nkIntLit .. nkUInt64Lit}:
        e.fail(n, "a tuple's item by no constant")
      return e.expr(n[0]) & ".f" & $n[1].intVal
    if isPy(n[0].typ) and not isPy(n.typ) and builtinOf(n[0].typ) == "str" and
        n.typ.skipTypes(abstractRange).kind == tyChar:
      # (`s[i]` of a str: the character, a `Py_UCS4`, as Cython reads it)
      return e.strAt(n[0], n[1], n)
    if isPy(n[0].typ):
      # (`args[i]` of `*args`)
      return e.objTmp("PySequence_GetItem(" & e.expr(n[0]) & ", " &
        e.expr(n[1]) & ")", n)
    if isCSeq(n[0].typ) and constItems(n[0]) == nil:
      let sv = e.seqLv(n[0])
      return e.seqAt(sv, "(Py_ssize_t)(" & e.expr(n[1]) & ")", n[0].typ, n)
    if isOpenArray(oaArg(n[0]).typ) or isOaSlice(oaArg(n[0])):
      let o = e.oaOf(n[0])
      return e.oaAt(o, "(Py_ssize_t)(" & e.expr(n[1]) & ")", n)
    if a.kind in {tyArray, tyPtr, tyUncheckedArray, tyCstring} or
        a.kind == tySequence and constItems(n[0]) != nil:
      # (a `cstring`'s too, C's `char` of its pointer, as Nim's)
      var idx = e.expr(n[1])
      if a.kind == tyArray:
        let first = toInt64(firstOrd(e.conf, a.indexType))
        if a.indexType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar:
          idx = "(unsigned char)(" & idx & ")"   # (Nim's `char` is 0 .. 255)
        if first != 0: idx = "(" & idx & " - " & $first & ")"
      e.expr(n[0]) & "[" & idx & "]"
    else: e.fail(n, "indexing a `" & typeToString(a) & "` is not done yet")
  of nkPar:
    if n.len == 1: "(" & e.expr(n[0]) & ")"
    else: e.fail(n, "a tuple of no type")
  of nkStmtListExpr:
    # (what comes before the value runs first)
    for i in 0 ..< n.len - 1: e.stmt(n[i])
    e.expr(n[^1])
  of nkWhenStmt:
    # (`when nimvm: a else: b` as a value, system's `likely`: `b`, what runs)
    let b = nimvmElse(n)
    if b == nil: e.fail(n, "a `when` that Nim left is not done yet")
    if b.kind in nkCallKinds and b.len == 2 and b[0].kind == nkSym and
        b[0].sym.name.s in ["likelyProc", "unlikelyProc"] and fromSystem(b[0].sym):
      # (Nim's C has a macro of nimbase.h's for each: the compiler's hint)
      return (if b[0].sym.name.s == "likelyProc": "__ntc_likely(" else: "__ntc_unlikely(") &
        e.expr(b[1]) & ")"
    e.expr(b)
  of nkObjConstr:
    if n.len == 1 and n.typ != nil and isPy(n.typ) and e.classOfType(
        n.typ.skipTypes({tyTypeDesc, tyGenericInst, tyAlias})) != nil:
      # (`T()` of a class, in a generic proc's instance: Python's `C()`)
      return e.objTmp("PyObject_CallNoArgs(" & e.classObj(n.typ, n) & ")", n)
    if n.typ != nil and n.typ.skipTypes(abstractInst).kind == tyRef:
      # (`C(f: v)` of a class, Nim's: `new(C)`, which runs no `=cinit` and
      # no `=init`, then each field named, in the order written)
      let c = e.classOfType(n.typ.skipTypes({tyTypeDesc, tyGenericInst, tyAlias}))
      if c == nil and e.refBoxed(n.typ):
        # (Nim's `ref` of an object that is no class, `Timezone`: a box of
        # it, zeroed, then each field named)
        let item = n.typ.skipTypes(abstractInst + {tyAlias}).elementType
        let o = e.objTmp("__ntc_ref_new(&" & e.elemOps(item, n) & ")", n)
        let ict = e.cType(item, n)
        e.boxDefaults(o, item, n)
        for i in 1 ..< n.len:
          let f = n[i]
          if f.kind != nkExprColonExpr or f[0].kind != nkSym:
            e.fail(f, "an object's field given by no name")
          e.assignInto("(*__NTC_REF(" & ict & ", " & o & "))." & memberName(item, f[0].sym),
            f[0].sym.typ, f[1])
        return o
      if c == nil:
        e.fail(n, "`" & typeToString(n.typ) & "(f: v)` of a class that is " &
          "not one of the run's: make it, then set its attributes")
      let t = e.classObj(n.typ, n)
      var made = "__ntc_nim_new(" & t & ")"
      if c.home == e.modName:
        # (of this module's: its tp_new, called at once, as `new(C)`'s)
        made = "__ntc_new_" & c.mang & "((PyTypeObject *)" & t & ", NULL, NULL)"
        let proto = "static PyObject *__ntc_new_" & c.mang &
          "(PyTypeObject *, PyObject *, PyObject *);"
        if proto notin e.protos: e.protos.add proto
      let o = e.objTmp(made, n)
      for i in 1 ..< n.len:
        let f = n[i]
        if f.kind != nkExprColonExpr or f[0].kind != nkSym:
          e.fail(f, "an object's field given by no name")
        let cls = e.fieldClass(n.typ, f[0].sym)
        if cls == nil: e.fail(f, "a field of no class of the run's")
        e.assignInto(e.fieldAccess(cls, o, f[0].sym), f[0].sym.typ, f[1])
      return o
    let name = e.cType(n.typ, n)
    var fields: seq[string]
    for i in 1 ..< n.len:
      let f = n[i]
      if f.kind != nkExprColonExpr or f[0].kind != nkSym:
        e.fail(f, "an object's field given by no name")
      let v = f[1]
      # (lent, as a tuple's literal's: see `nkTupleConstr`)
      var lit = v
      while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
      if lit.kind == nkSym and lit.sym.kind == skConst and lit.sym.astdef != nil:
        lit = lit.sym.astdef   # (a `const` array: its items)
        while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
      if lit.kind == nkBracket and v.typ != nil and
          v.typ.skipTypes(abstractInst + {tyAlias}).kind == tyArray:
        # (an array's items, in braces: C gives a field no array's value)
        var items: seq[string]
        for it in lit: items.add e.expr(it)
        fields.add "." & memberName(n.typ, f[0].sym) & " = {" &
          (if items.len == 0: "0" else: items.join(", ")) & "}"
        continue
      if isConstSeq(lit) and isCSeq(v.typ) and not isNStr(v.typ):
        # (a constant seq of C values, as Nim made it at compile time: a
        # seq of the module's, which no one owns, as a string literal is)
        let made = e.constSeq(lit, n)
        if made.len == 0: e.fail(v, "a constant seq of these items is not done yet")
        fields.add "." & memberName(n.typ, f[0].sym) & " = " & made
        continue
      let c = if isPy(v.typ): e.stored(v, nil) else: e.expr(v)
      fields.add "." & memberName(n.typ, f[0].sym) & " = " & c
    # (a field not given: Nim's default, and so its objects' too)
    var given: seq[string]
    for i in 1 ..< n.len: given.add "." & memberName(n.typ, n[i][0].sym)
    for (p, it) in e.pyItemTypes(n.typ):
      var k = p.find({'.', '['}, 1)
      if k < 0: k = p.len
      let top = p[0 ..< k]
      if top notin given and not isSeqItem(p, it):
        fields.add p & " = " & e.itemDefault(it, n)
    "((" & name & "){" & (if fields.len == 0: "0" else: fields.join(", ")) & "})"
  of nkDotExpr:
    if n[1].kind != nkSym or n[1].sym.kind != skField:
      e.fail(n, "a field of no symbol")
    if e.pyClassOf(n[0].typ) != nil:
      # (a Python class's: an attribute)
      var o = n[0]
      if o.kind in {nkHiddenDeref, nkDerefExpr}: o = o[0]
      let r = e.objTmp("PyObject_GetAttr(" & e.obj(o) & ", " &
        e.konst('n', n[1].sym.name.s) & ")", n)
      return (if isPy(n.typ): r else: e.unboxed(n.typ, r, n))
    if n[1].sym.name.s == "msg" and isNimException(n[0].typ):
      # (a caught exception's message, Nim's: Python's `str` of it)
      var o = n[0]
      if o.kind in {nkHiddenDeref, nkDerefExpr}: o = o[0]
      return e.unboxed(n.typ, e.objTmp("PyObject_Str(" & e.obj(o) & ")", n), n)
    let cls = e.fieldClass(n[0].typ, n[1].sym)
    if cls != nil:
      # (a class's field: in its struct, through the object)
      var o = n[0]
      if o.kind in {nkHiddenDeref, nkDerefExpr}: o = o[0]
      return e.fieldAccess(cls, e.expr(o), n[1].sym)
    e.expr(n[0]) & "." & memberName(n[0].typ, n[1].sym)
  of nkLambda, nkDo: e.closureValue(n[namePos].sym, n)
  of nkCurly: e.setValue(n)
  of nkCheckedFieldExpr: e.expr(n[0])   # (unchecked: see `dropFieldChecks`)
  of nkIfExpr, nkIfStmt, nkCaseStmt, nkBlockExpr, nkBlockStmt, nkTryStmt:
    # (a value made by statements: into a temporary, first; an object's,
    # the function's to release. `(try: a except E: b)` too, where it is
    # an argument or an item)
    if n.kind == nkTryStmt and (n.typ == nil or n.typ.isVoid):
      e.fail(n, "no C yet for " & $n.kind)
    if isPy(n.typ):
      let t = e.objVar
      e.assignInto(t, n.typ, n)
      return t
    if isCSeq(n.typ):
      let t = e.seqVar   # (the function's, freed as it ends)
      e.assignInto(t, n.typ, n)
      return t
    let t = e.tmp
    # (one that holds objects or seqs: the function's, zeroed first, which
    # each branch gives its own and the function's end releases)
    if e.ownsItems(n.typ): e.tupleLocal(t, n.typ, n)
    else: e.ln e.hoist(e.decl(n.typ, t, n), "")
    e.assignInto(t, n.typ, n)
    t
  else: e.fail(n, "no C yet for " & $n.kind)

proc expr(e: var Emitter; n: PNode): string =
  ## The C of `n`; of a Nim string, a `__ntc_seq`, converted where what
  ## makes it is Python's (see `objMade`).
  if n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and n.len == 2 and
      n.typ != nil and n.typ.skipTypes(abstractInst).kind == tyProc and
      n.typ.skipTypes(abstractInst).callConv == ccClosure:
    # (a proc that is no closure, or a lambda that is none, where one is
    # expected)
    let given =
      if n[1].kind == nkSym and n[1].sym.kind in {skProc, skFunc}: n[1].sym
      elif n[1].kind in {nkLambda, nkDo} and n[1][namePos].kind == nkSym and
          n[1][namePos].sym.id in e.innerOf: n[1][namePos].sym
      else: nil
    if given != nil and given.id notin e.nestedOf:
      return e.procAsClosure(given, n.typ.skipTypes(abstractInst), n)
    if given == nil and n[1].typ != nil and n[1].kind != nkNilLit and
        (let ft = n[1].typ.skipTypes(abstractInst);
         ft.kind == tyProc and ft.callConv != ccClosure):
      # (a variable of such a proc: its function pointer)
      return e.pointerAsClosure(n[1], n.typ.skipTypes(abstractInst), n)
  if isNStr(n.typ) and n.typ.kind != tyVar and e.objMade(n):
    return e.strOf(e.exprRaw(n), n)
  e.exprRaw(n)

# ---------------------------------------------------------------------------
# statements

proc body(e: var Emitter; n: PNode) =
  inc e.fn.ind
  e.stmt(n)
  dec e.fn.ind

proc setObj(e: var Emitter; dst, c: string) =
  ## `dst`, which holds a reference, takes one of the object `c`.
  e.ln "__NTC_SET(" & dst & ", Py_NewRef(" & c & "));"

proc viewSource(n: PNode): PNode =
  ## The object of `pyView[T](x)` or of the converter to a view, or nil.
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkStmtListExpr} and n.len > 0: n = n[^1]
  if n.kind in nkCallKinds and n.len == 2 and n[0].kind == nkSym and
      (n[0].sym.name.s == "pyView" or n[0].sym.kind == skConverter and
       n[0].sym.name.s.startsWith("pyView")) and isPy(n[1].typ):
    return n[1]
  nil

proc bindView(e: var Emitter; v: PSym; src: PNode; n: PNode) =
  ## The memory view `v` of the object `src`: its buffer, held to the
  ## function's end (or the view's next), as Cython's `T[:]`.
  let name = e.localName(v)
  var b = e.fn.viewBufs.getOrDefault(v.id)
  if b.len == 0:
    b = "__ntc_vb_" & name
    e.fn.viewBufs[v.id] = b
    e.fn.decls.add "Py_buffer " & b & " = {0};"
  let item = v.typ.skipTypes(abstractVar + {tyGenericInst, tyAlias}).elementType.
    skipTypes({tyAlias}).elementType
  let writable = not (item.kind == tyGenericInst and item.genericHead.sym != nil and
    item.genericHead.sym.name.s in ["Const", "Cconst"])
  let o = e.obj(src)
  e.ln "if (" & b & ".obj) PyBuffer_Release(&" & b & ");"
  e.chk("PyObject_GetBuffer(" & o & ", &" & b & ", " &
    (if writable: "PyBUF_WRITABLE" else: "PyBUF_SIMPLE") & ") < 0", n)
  e.ln name & " = (" & e.cType(v.typ, n) & ")" & b & ".buf;"

proc sliceKey(e: Emitter; key: PNode): PNode =
  ## `a .. b` (or `a ..< b`) of `x[a .. b]`, past Nim's conversions, or nil.
  var key = key
  while key.kind in {nkHiddenStdConv, nkHiddenSubConv} and key.len == 2 or
      key.kind == nkStmtListExpr and key.len == 2 and key[0].kind == nkEmpty:
    key = key[^1]
  if key.kind in nkCallKinds and key.len == 3 and key[0].kind == nkSym and
      key[0].sym.name.s in ["..", "..<"]:
    return key
  nil

proc nimSlice(e: var Emitter; key: PNode; len: string): (string, string) =
  ## The first and last index of `x[a .. b]` of Nim's string or seq, whose
  ## length is `len`: `^k` is `len - k`, as Nim's `^^` makes it.
  let key = e.sliceKey(key)
  proc bound(e: var Emitter; x: PNode; len: string): string =
    var y = x
    while y.kind in {nkHiddenStdConv, nkHiddenSubConv} and y.len == 2: y = y[1]
    result = e.cVar("Py_ssize_t")
    if isBackwards(y):
      e.ln result & " = " & len & " - (Py_ssize_t)(" & e.expr(backwardsOf(y)) & ");"
    else: e.ln result & " = (Py_ssize_t)(" & e.expr(x) & ");"
  let a = e.bound(key[1], len)
  let b = e.bound(key[2], len)
  (a, if key[0].sym.name.s == "..<": "(" & b & " - 1)" else: b)

proc cRange(e: var Emitter; key: PNode): (string, string) =
  ## A slice's first index and the one past its last, as C's.
  var incl = key[0].sym.name.s == ".."
  var hi = key[2]
  if incl and hi.kind in nkCallKinds and hi.len >= 2 and hi[0].kind == nkSym and
      hi[0].sym.magic == mPred:
    incl = false
    hi = hi[1]
  ("(Py_ssize_t)(" & e.expr(key[1]) & ")",
   "((Py_ssize_t)(" & e.expr(hi) & ")" & (if incl: " + 1)" else: ")"))

proc isCursor(e: Emitter; s: PSym): bool =
  ## Whether `s` is a `{.cursor.}` local that nimext borrows: a seq of C values
  ## or a Python object (not one a closure shares, which its env holds).
  (sfCursor in s.flags or s.id in e.fn.narrowed) and s.kind in {skVar, skLet} and
    sfGlobal notin s.flags and
    (isCSeq(s.typ) or isPy(s.typ)) and s.id notin e.envField and not e.fn.gen

proc cursorInto(e: var Emitter; dst: string; t: PType; src: PNode) =
  ## `dst = src` of a cursor: the value, borrowed. A new one (a call's), which
  ## nothing else would hold, the cursor's owner `dst__own` holds until the
  ## cursor gets another, so that it outlives the statement.
  case src.kind
  of nkIfExpr, nkIfStmt, nkCaseStmt:
    e.branches(src, proc (e: var Emitter; b: PNode) = e.cursorInto(dst, t, b))
    return
  of nkStmtListExpr, nkStmtList:
    for i in 0 ..< src.len - 1: e.stmt(src[i])
    e.cursorInto(dst, t, src[^1])
    return
  else: discard
  if src.typ.isVoid or src.kind in {nkReturnStmt, nkRaiseStmt, nkBreakStmt,
      nkContinueStmt, nkDiscardStmt}:
    e.stmt(src)
    return
  let own = dst & "__own"
  if isCSeq(t):
    let c = e.seqLv(src)
    if c in e.fn.seqTmps:
      if own notin e.fn.seqDecl:
        e.fn.seqDecl.incl own
        e.fn.decls.add "__ntc_seq " & own & " = {0};"
        e.fn.seqVars.add own
      e.ln "__ntc_seq_move(&" & own & ", &" & c & ");"
      e.ln dst & " = " & own & ";"
    else: e.ln dst & " = " & c & ";"
  else:
    let c = e.expr(src)
    let k = e.fn.scopes[^1].find(c)
    if k >= 0:
      if own notin e.fn.objVars:
        e.fn.decls.add "PyObject *" & own & " = NULL;"
        e.fn.objVars.add own
      e.fn.scopes[^1].delete k
      e.ln "__NTC_SET(" & own & ", " & c & ");"
      e.ln c & " = NULL;"
      e.ln dst & " = " & own & ";"
    else: e.ln dst & " = " & c & ";"

proc rebinds(n: PNode; s: PSym): bool =
  ## Whether code gives the variable `s` another value: an assignment, or
  ## its address taken (a `var` parameter's too, as `x += n` passes it).
  if n == nil: return false
  case n.kind
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    if n[0].kind == nkSym and n[0].sym.id == s.id: return true
  of nkHiddenAddr, nkAddr:
    if n.len > 0 and n[0].kind == nkSym and n[0].sym.id == s.id: return true
  of nkCallKinds:
    for i in 1 ..< n.len:
      let a = varArg(n, i)
      if a != nil and a.sym.id == s.id: return true
  else: discard
  for i in 0 ..< n.safeLen:
    if rebinds(n[i], s): return true

proc unpackTo(e: var Emitter; name: string; typ: PType; value: PNode; n: PNode) =
  ## `name`, a tuple of the function's, given the items of the object that
  ## `value` unpacks, prelude.nim's `pyUnpack[S](obj)`: of exactly as many,
  ## each held by the tuple to the end.
  let t = typ.skipTypes({tyGenericInst, tyAlias, tySink})
  let k = t.kidsLen
  if e.ownsItems(t): e.tupleLocal(name, typ, n)
  elif name notin e.fn.seqDecl:
    e.fn.seqDecl.incl name
    e.fn.decls.add e.cType(t, n) & " " & name & " = {0};"
  inc e.fn.tmps
  let u = "__ntc_u" & $e.fn.tmps
  e.ln "{ PyObject *" & u & "[" & $k & "];"
  inc e.fn.ind
  e.push
  e.chk("__ntc_unpack(" & e.obj(value[1]) & ", " & $k & ", " & u & ") < 0", n)
  e.pop
  for i in 0 ..< k:
    let f = name & ".f" & $i
    if isPy(t[i]): e.ln "__NTC_SET(" & f & ", " & u & "[" & $i & "]);"
    else:
      # (a C item: converted, its object given back)
      e.ln "{ int __r = 0; " & e.unboxTuple(t[i], u & "[" & $i & "]", f, "__r = -1", n) &
        " Py_DECREF(" & u & "[" & $i & "]); if (__r < 0) " & e.failGoto(n) & " }"
  dec e.fn.ind
  e.ln "}"

proc declareLocal(e: var Emitter; s: PSym; value: PNode; n: PNode) =
  if isPyClassOf(s.typ) and s.kind == skLet and s.name.s.endsWith("PyClass") and
      s.name.s[0 ..< ^7] in e.localPyImports:
    return   # (`from py/m import C` in a proc: each use imports it, see `expr`)
  let name = e.localName(s)
  let t = s.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  if value != nil and viewSource(value) != nil:
    e.ln e.hoist(e.decl(s.typ, name, n), "NULL")
    e.bindView(s, viewSource(value), n)
    return
  if value != nil and preludeName(value) == "pyUnpack" and t.kind == tyTuple:
    # (`let (a, b) = obj`, which Nim reads from a tuple: Python's unpacking,
    # of exactly as many items, each held by the tuple to the end)
    e.unpackTo(name, s.typ, value, n)
    return
  if value != nil and isPy(s.typ) and s.kind in {skVar, skLet} and sfGlobal notin s.flags:
    # (`x` inside `if x of C:`, as the checker writes it, `var x =
    # pyNarrowed(x, C)`, which nothing in the branch assigns: of a
    # parameter, a `let` or one narrowed so already, which holds the object
    # for as long, that one's reference, borrowed. One that the proc gives
    # another value, as a `var x = x` of the source's own may be, holds its
    # own)
    var v = value
    while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkStmtListExpr, nkStmtList} and
        v.len > 0: v = v[^1]
    if preludeName(v) == "pyNarrowedTo" and v.len > 1: v = v[1]
    while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2: v = v[1]
    if v.kind == nkSym and v.sym.name.s == s.name.s and v.sym.id != s.id and
        isPy(v.sym.typ) and v.sym.id notin e.envField and
        (v.sym.kind in {skParam, skLet} and sfGlobal notin v.sym.flags or
         v.sym.id in e.fn.narrowed) and
        e.fn.sym != nil and e.fn.sym.ast != nil and e.fn.sym.ast.len > bodyPos and
        not rebinds(e.fn.sym.ast[bodyPos], s):
      e.fn.narrowed.incl s.id
  if e.isCursor(s):
    # (`{.cursor.}`: borrowed, as in Nim; never freed or copied)
    if name notin e.fn.seqDecl:
      e.fn.seqDecl.incl name
      e.fn.decls.add (if isCSeq(s.typ): "__ntc_seq " else: "PyObject *") & name &
        (if isCSeq(s.typ): " = {0};" else: " = NULL;")
    if value == nil or value.kind == nkEmpty:
      e.ln name & (if isCSeq(s.typ): " = (__ntc_seq){0};" else: " = Py_None;")
    else: e.cursorInto(name, s.typ, value)
    return
  if s.typ.kind == tyVar and isCSeq(s.typ) and s.kind == skResult:
    # (a `var` seq's result: where the seq is, another's)
    if name notin e.fn.seqDecl:
      e.fn.seqDecl.incl name
      e.fn.decls.add "__ntc_seq *" & name & " = NULL;"
    return
  if isCSeq(s.typ):
    e.seqOfArrays(s.typ, n)
    # (declared first, as the function's objects are, and freed as it ends;
    # its result is returned)
    # (a generator's: its frame's, freed with it)
    if s.id in e.envField: discard   # (its env's, which frees it)
    elif name notin e.fn.seqDecl:
      e.fn.seqDecl.incl name
      e.fn.decls.add "__ntc_seq " & name & " = {0};"
      # (not a view's, `lent`: its items are another's, which frees them)
      if (e.fn.resultSym == nil or s.id != e.fn.resultSym.id) and not isLentSeq(s.typ):
        e.fn.seqVars.add name
    if isLentSeq(s.typ) and (value == nil or value.kind == nkEmpty): discard
    elif value == nil or value.kind == nkEmpty: e.ln "__ntc_seq_free(&" & name & ");"
    else: e.assignInto(name, s.typ, value)
    return
  if s.id in e.envField:
    # (one that closures share: its env's field, declared there)
    if isPy(s.typ):
      if value == nil or value.kind == nkEmpty: e.setObj(name, e.localDefault(s.typ, n))
      else: e.assignInto(name, s.typ, value)
    elif value == nil or value.kind == nkEmpty:
      e.ln "memset(&" & name & ", 0, sizeof(" & name & "));"
    elif t.kind == tyArray:
      e.ln "memcpy(" & name & ", " & e.expr(value) & ", sizeof(" & name & "));"
    else: e.ln name & " = " & e.expr(value) & ";"
    return
  if isPy(s.typ):
    # (declared first, as every object of the function is: see `objVar`)
    if name notin e.fn.objVars and
        (e.fn.resultSym == nil or s.id != e.fn.resultSym.id):
      e.fn.decls.add "PyObject *" & name & " = NULL;"
      e.fn.objVars.add name
    if value == nil or value.kind == nkEmpty:
      # (none where what follows gives it its value first: see `setFirsts`)
      if s.id notin e.fn.setFirst: e.setObj(name, e.localDefault(s.typ, n))
    else: e.assignInto(name, s.typ, value)
    return
  if s.kind == skLet and t.kind == tyTuple and value != nil:
    let k = e.constTuple(value)
    if k.len > 0: e.fn.constTuples[s.id] = k
  if e.ownsItems(t) and s.id notin e.fn.constTuples:
    # (a tuple of objects: they are its own; but a `let` of literals', the
    # module's constants, lent)
    if s.id in e.envField:
      e.fail(n, "a tuple of objects that a closure shares is not done yet")
    e.tupleLocal(name, s.typ, n,
      owns = e.fn.resultSym == nil or s.id != e.fn.resultSym.id)
    if value == nil or value.kind == nkEmpty: e.clearTuple(name, s.typ, n)
    else: e.assignInto(name, s.typ, value)
    return
  if value == nil or value.kind == nkEmpty:
    # Nim's variables start out zeroed
    if t.kind in {tyArray, tyObject, tyTuple} or e.bigSet(t) > 0: e.ln e.hoist(e.decl(s.typ, name, n), "{0}")
    else: e.ln e.hoist(noAlias(s, e.decl(s.typ, name, n), name), "0")
  elif t.kind == tyArray:
    e.ln e.hoist(e.decl(s.typ, name, n), "")
    e.ln "memcpy(" & name & ", " & e.expr(value) & ", sizeof(" & name & "));"
  else:
    e.ln e.hoist(noAlias(s, e.decl(s.typ, name, n), name), e.expr(value))


# Copies. Nim's `seq` is a value, and so a `PyList` is, as the README has
# it ("A `seq` is a value"): one read from a variable, a
# field, an item or a `lent` call is copied where it is stored, unless Nim
# would move it, the proc's own variable read for the last time.

proc pathTo(n, target: PNode; path: var seq[PNode]): bool =
  path.add n
  if n == target: return true
  for i in 0 ..< n.safeLen:
    if n[i] != nil and pathTo(n[i], target, path): return true
  discard path.pop()

proc declaresSym(n: PNode; s: PSym): bool =
  if n.kind in {nkIdentDefs, nkVarTuple, nkForStmt}:
    for i in 0 ..< n.len - (if n.kind == nkForStmt: 2 else: 2):
      if n[i].kind == nkSym and n[i].sym.id == s.id: return true
  for i in 0 ..< n.safeLen:
    if declaresSym(n[i], s): return true

proc lastRead(e: Emitter; n: PNode; s: PSym): bool =
  ## Whether `n`, a read of the proc's own variable `s`, is its last (not in
  ## a loop that the variable outlives).
  if e.fn.sym == nil: return false
  let body = e.fn.sym.ast[bodyPos]
  var path: seq[PNode]
  if not pathTo(body, n, path): return false
  for i in countdown(path.high - 1, 0):
    if path[i].kind in {nkWhileStmt, nkForStmt}:
      if not declaresSym(path[i][^1], s): return false
      break
  var seen = false
  proc later(x: PNode): bool =
    if x == n:
      seen = true
      return false
    if x.kind == nkSym: return seen and x.sym.id == s.id
    for i in 0 ..< x.safeLen:
      if later(x[i]): return true
  not later(body)

proc fresh(n: PNode): bool =
  ## A value nothing else holds, or a literal or variable.
  case n.kind
  of nkCharLit .. nkTripleStrLit, nkNilLit, nkSym: true
  of nkHiddenStdConv, nkHiddenSubConv, nkConv: n.len == 2 and fresh(n[1])
  of nkCallKinds:
    n[0].kind == nkSym and n[0].sym.name.s in ["pyMade", "pyLit"]
  else: false

proc replacedNext(e: Emitter; value: PNode): bool =
  ## `let b = self.xs` with `self.xs = PyList()` next: the location gets
  ## another value before anything reads it, so no copy is seen.
  if e.fn.sym == nil: return false
  var path: seq[PNode]
  if not pathTo(e.fn.sym.ast[bodyPos], value, path) or path.len < 3: return false
  var stmt, list: PNode
  if path[^2].kind == nkIdentDefs and path[^2][^1] == value and path.len >= 4 and
      path[^3].kind in {nkVarSection, nkLetSection}:
    (stmt, list) = (path[^3], path[^4])
  elif path[^2].kind in {nkAsgn, nkFastAsgn} and path[^2][1] == value:
    (stmt, list) = (path[^2], path[^3])
  else: return false
  if list.kind notin {nkStmtList, nkStmtListExpr}: return false
  var i = 0
  while i < list.len and list[i] != stmt: inc i
  inc i
  while i < list.len and list[i].kind == nkCommentStmt: inc i
  if i >= list.len: return false
  let next = list[i]
  next.kind in {nkAsgn, nkFastAsgn} and renderTree(next[0]) == renderTree(value) and
    fresh(next[1])

proc isByteArray(t: PType): bool =
  ## Whether `t` is prelude.nim's `bytearray`, a value as a list is.
  t != nil and typeToString(t.skipTypes({tyVar, tyLent, tySink, tyAlias})) in
    ["PyByteArray", "Bytearray"]

proc byteArrayOf(n: PNode): PNode =
  ## The bytearray that `n`, a `ptr cchar` prelude.nim's converter made of one,
  ## points into; else nil.
  var x = n
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and x.len == 2: x = x[1]
  if x.kind != nkHiddenCallConv or x.len != 2: return nil
  var o = x[1]
  while o.kind in {nkHiddenStdConv, nkHiddenSubConv} and o.len == 2: o = o[1]
  if isByteArray(o.typ): o else: nil

proc onlyRead(e: Emitter; s: PSym): bool =
  ## Whether the proc only reads the list `s`, a local: its `len`, a loop
  ## over it, `in` and comparisons of it, an item read, `echo` and `$` of it
  ## (as the translator's `onlyRead`). Not where it is changed, given back,
  ## stored, passed on or read by a closure.
  if e.fn.sym == nil: return false
  const looks = ["len", "high", "low", "items", "pairs", "contains", "==", "!=",
    "<", "<=", "$", "echo"]
  const values = ["==", "!=", "<", "<=", "$", "echo", "len", "+", "-", "*", "div",
    "mod", "/", "contains", "not"]
  var ok = true
  proc up(path: seq[PNode]; i: var int) =
    # (past Nim's conversions and an `echo`'s array)
    while i >= 0 and path[i].kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv,
        nkBracket, nkHiddenCallConv, nkPar}:
      dec i
  proc callee(n: PNode): string =
    if n.kind in nkCallKinds and n.len > 0 and n[0].kind == nkSym: n[0].sym.name.s
    else: ""
  proc walk(n: PNode; path: var seq[PNode]; inProc: bool) =
    if not ok: return
    if n.kind == nkSym:
      if n.sym.id != s.id: return
      var i = path.high
      if i >= 0 and path[i].kind == nkIdentDefs and path[i][0] == n: return   # (its own)
      if inProc: ok = false; return
      if i >= 0 and path[i].kind == nkIdentDefs and path[i].len == 3 and
          path[i][^1] == n and path[i][0].kind == nkSym and
          path[i][0].sym.kind in {skVar, skLet}:
        # (given to another that only reads it: `var zs = ys`)
        if not e.onlyRead(path[i][0].sym): ok = false
        return
      up(path, i)
      if i < 0: ok = false; return
      let p = path[i]
      let f = callee(p)
      if f == "[]" and fromPrelude(p[0].sym):
        # (an item, read as a value)
        var j = i - 1
        up(path, j)
        if j < 0 or not (callee(path[j]) in values or
            path[j].kind in {nkAsgn, nkFastAsgn} and path[j][0] != p or
            path[j].kind == nkIdentDefs or path[j].kind == nkIfStmt):
          ok = false
      elif f notin looks:
        ok = false
      return
    if n.kind in {nkCharLit .. nkTripleStrLit, nkEmpty, nkNilLit, nkType}: return
    let nested = inProc or n.kind in {nkLambda, nkDo, nkProcDef, nkFuncDef,
      nkIteratorDef, nkMethodDef, nkConverterDef}
    path.add n
    for i in 0 ..< n.safeLen:
      if n[i] != nil: walk(n[i], path, nested)
    discard path.pop()
  var path: seq[PNode]
  walk(e.fn.sym.ast[bodyPos], path, false)
  ok

proc sharedList(e: Emitter; value, v: PNode): bool =
  ## `let ys = xs` (or `var`) of a list that `xs`, a parameter or a `let`,
  ## holds, and that `ys` only reads (see `onlyRead`): shared, where Nim's
  ## copy could never be seen.
  if v.kind != nkSym or e.fn.sym == nil: return false
  let src = v.sym
  if not (src.kind == skParam and src.typ.kind != tySink or
          src.kind == skLet and sfGlobal notin src.flags):
    return false
  var path: seq[PNode]
  if not pathTo(e.fn.sym.ast[bodyPos], value, path) or path.len < 3: return false
  let d = path[^2]
  if d.kind != nkIdentDefs or d.len != 3 or d[^1] != value or d[0].kind != nkSym or
      d[0].sym.kind notin {skVar, skLet} or sfGlobal in d[0].sym.flags:
    return false
  e.onlyRead(d[0].sym)

proc needsCopy(e: Emitter; value: PNode; dest: PType): bool =
  ## Whether storing `value` (as a `dest`; nil, as its own type) takes a
  ## copy of it.
  proc copied(t: PType): bool =
    # (a `bytearray`, and Nim's `seq` of objects, a list: values; a
    # `PyList` is a reference, as Python's list is)
    isByteArray(t) or t != nil and isPy(t) and
      t.skipTypes(abstractRange + {tyGenericInst, tyAlias, tyVar, tyLent}).kind == tySequence
  if dest != nil and not copied(dest): return false
  var v = value
  while v.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and v.len == 2 or
      v.kind == nkHiddenDeref:
    v = v[^1]   # (and a `lent` loop variable's item: a location)
  if not copied(v.typ): return false
  case v.kind
  of nkSym:
    let s = v.sym
    if s.kind notin {skVar, skLet, skParam, skForVar, skConst, skResult, skTemp}:
      return false
    if s.kind == skParam and s.typ.kind == tySink:
      return false   # (the proc's own, to keep)
    if s.kind in {skVar, skLet, skResult, skTemp} and sfGlobal notin s.flags and
        sfCursor notin s.flags and e.lastRead(v, s):
      return false   # (moved)
    if e.sharedList(value, v): return false
  of nkDotExpr, nkBracketExpr, nkCheckedFieldExpr: discard
  of nkCallKinds:
    # (an item of a list of lists, prelude.nim's `[]`: Nim's `lent`, as the
    # translator copies it)
    if v[0].kind == nkSym and fromPrelude(v[0].sym) and v[0].sym.name.s == "[]": discard
    elif v[0].kind != nkSym or v[0].sym.typ == nil or
        v[0].sym.typ.returnType == nil or
        v[0].sym.typ.returnType.kind != tyLent:
      return false
  else: return false
  not e.replacedNext(v)

proc stored(e: var Emitter; value: PNode; dest: PType): string =
  ## `value` as an object to store as a `dest`: a copy, where Nim's is.
  let c = e.expr(value)
  if e.needsCopy(value, dest):
    e.objTmp((if isByteArray(value.typ): "PyByteArray_FromObject(" else: "PySequence_List(") &
      c & ")", value)
  else: c

proc movedItem(e: var Emitter; src: PNode): string =
  ## The C item that `src` reads, an object of a tuple the proc owns, when
  ## nothing reads the tuple after (and not in a loop it outlives); else "".
  if src.kind != nkBracketExpr or src.len != 2 or src[0].kind != nkSym or
      src[1].kind notin {nkIntLit .. nkUInt64Lit} or not isPy(src.typ):
    return ""
  let s = src[0].sym
  if s.kind notin {skLet, skVar, skTemp} or sfGlobal in s.flags or
      s.typ.skipTypes({tyGenericInst, tyAlias, tySink}).kind != tyTuple or
      s.id in e.envField or s.id in e.fn.constTuples or
      e.fn.resultSym != nil and s.id == e.fn.resultSym.id:
    return ""
  let name = e.localName(s)
  if name & "#owned" notin e.fn.seqDecl or e.fn.sym == nil: return ""
  # (as `lastRead`, but of the item: a later read of another is none)
  let body = e.fn.sym.ast[bodyPos]
  var path: seq[PNode]
  if not pathTo(body, src, path): return ""
  for i in countdown(path.high - 1, 0):
    if path[i].kind in {nkWhileStmt, nkForStmt}:
      if not declaresSym(path[i][^1], s): return ""
      break
  let k = src[1].intVal
  var seen = false
  proc later(x: PNode): bool =
    if x == src:
      seen = true
      return false
    if seen and x.kind == nkBracketExpr and x.len == 2 and x[0].kind == nkSym and
        x[0].sym.id == s.id and x[1].kind in {nkIntLit .. nkUInt64Lit}:
      return x[1].intVal == k
    if x.kind == nkSym: return seen and x.sym.id == s.id
    for i in 0 ..< x.safeLen:
      if later(x[i]): return true
  if later(body): return ""
  name & ".f" & $k

proc assignInto(e: var Emitter; dst: string; t: PType; src: PNode) =
  ## `dst = src`, where `src` may be a value that statements make (an `if`
  ## or `case` of values): the assignment goes into each of its branches.
  if t != nil and t.kind notin {tyVar, tyLent, tyPtr, tyPointer} and
      src.kind == nkHiddenAddr and src.len == 1 and not isCSeq(t) and not isPy(t) and
      e.fn.sym != nil and e.fn.sym.id in unlented:
    # (the result of a proc whose `lent T` is given as a `T`: see `unlent`)
    e.assignInto(dst, t, src[0])
    return
  if t != nil and t.kind == tyVar and isCSeq(t) and src.kind in {nkHiddenAddr, nkAddr}:
    # (a `var` seq's result: where `src` is)
    e.ln dst & " = &" & e.seqLv(src[0]) & ";"
    return
  case src.kind
  of nkIfExpr, nkIfStmt, nkCaseStmt:
    e.branches(src, proc (e: var Emitter; b: PNode) = e.assignInto(dst, t, b))
  of nkStmtListExpr, nkStmtList:
    for i in 0 ..< src.len - 1:
      if src[i].kind == nkDefer:
        # (`defer: x` before the value: `x` runs as the rest ends, see
        # `stmtList`)
        let rest = newNodeIT(src.kind, src[i].info, src.typ)
        for j in i + 1 ..< src.len: rest.add src[j]
        e.finallyStmt(newTree(nkTryStmt, rest, newTree(nkFinally, src[i][0])),
          proc (e: var Emitter; b: PNode) = e.assignInto(dst, t, b))
        return
      e.stmt(src[i])
    e.assignInto(dst, t, src[^1])
  of nkTryStmt:
    # (`try: a except E: b` as a value: each one's)
    if src[^1].kind == nkFinally: e.fail(src, "a `try` of a `finally` as a value is not done yet")
    e.tryStmt(src, proc (e: var Emitter; b: PNode) = e.assignInto(dst, t, b))
  of nkBlockExpr, nkBlockStmt:
    e.ln "{"
    inc e.fn.ind
    e.assignInto(dst, t, src[1])
    dec e.fn.ind
    e.ln "}"
  of nkHiddenCallConv:
    if isPy(t) and src.len == 2 and src[0].kind == nkSym and fromPrelude(src[0].sym) and
        src[0].sym.name.s == "toPyStr" and
        src[1].kind in {nkIfExpr, nkIfStmt, nkCaseStmt, nkStmtListExpr, nkBlockExpr}:
      # (a `string` made by statements, where a `PyStr` is expected: each
      # branch's, as a `str`)
      e.assignInto(dst, t, src[1])
    else: e.assignValue(dst, t, src)
  else: e.assignValue(dst, t, src)

proc assignValue(e: var Emitter; dst: string; t: PType; src: PNode) =
  ## `dst = src` of a value that no statements make (see `assignInto`).
  if src.typ.isVoid or src.kind in {nkReturnStmt, nkRaiseStmt, nkBreakStmt,
      nkContinueStmt, nkDiscardStmt, nkAsgn, nkFastAsgn}:
    e.stmt(src)   # (a branch that leaves, or is no value)
  elif t.skipTypes({tyGenericInst, tyAlias, tySink}).kind == tyArray and
      not e.ownsItems(t):
    # (by the type's size: `dst` may be a `var` array's pointer)
    e.ln "memcpy(" & dst & ", " & e.expr(src) & ", sizeof(" & e.decl(t, "", src).strip & "));"
  elif isLentSeq(t):
    # (a view: the seq, its items borrowed)
    var v = src
    while v.kind in {nkHiddenAddr, nkAddr} and v.len == 1: v = v[0]
    e.ln dst & " = " & e.seqLv(v) & ";"
  elif isCSeq(t):
    e.seqAssign(dst, t, src)
  elif e.ownsItems(t):
    var lit = src
    while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2: lit = lit[1]
    let a = t.skipTypes({tyGenericInst, tyAlias, tySink})
    if a.kind == tyArray and lit.kind == nkBracket and lit.len > 0 and isPy(a.elementType):
      # (an array of objects, of its literal, `[a, b]`: C's array of them,
      # lent as a tuple's are; alone, the literal is `*args`' tuple)
      var items: seq[string]
      for it in lit: items.add e.obj(it)
      e.copyTuple(dst, "((" & e.decl(a, "", src).strip & "){" & items.join(", ") & "})", t, src)
    else:
      e.copyTuple(dst, e.expr(src), t, src)
  elif isPy(t) and (let f = e.movedItem(src); f.len > 0):
    # (the last read of a tuple's item, the proc's own: taken, as Nim's
    # `let (a, b) = t` moves it)
    e.ln "__NTC_SET(" & dst & ", " & f & ");"
    e.ln f & " = NULL;"
  elif isPy(t):
    let c = if isPy(src.typ) or src.typ == nil or
                 src.typ.skipTypes(abstractVarRange).kind != tyString: e.stored(src, t)
            else: e.obj(src)
    let k = e.fn.scopes[^1].find(c)
    if k >= 0 and c != dst:
      # (a new object the statement holds: `dst` takes it over)
      e.fn.scopes[^1].delete k
      e.ln "__NTC_SET(" & dst & ", " & c & ");"
      e.ln c & " = NULL;"
    else: e.setObj(dst, c)
  else:
    let c = e.expr(src)
    # (not a variable to itself, `let y = if c: f(y) else: y`: C warns)
    if c != dst: e.ln dst & " = " & c & ";"

proc pyField(e: Emitter; n: PNode): (PNode, PSym) =
  ## A Python class's attribute that `n` is: the object and the field.
  var n = n
  if n.kind == nkHiddenAddr: n = n[0]
  if n.kind == nkDotExpr and n[1].kind == nkSym and n[1].sym.kind == skField and
      e.pyClassOf(n[0].typ) != nil:
    var o = n[0]
    if o.kind in {nkHiddenDeref, nkDerefExpr}: o = o[0]
    return (o, n[1].sym)

proc setAttr(e: var Emitter; o: PNode; f: PSym; value: string; n: PNode) =
  e.chk("PyObject_SetAttr(" & e.obj(o) & ", " & e.konst('n', f.name.s) & ", " &
    value & ") < 0", n)

proc assign(e: var Emitter; dst, src: PNode) =
  if dst.kind == nkSym and viewSource(src) != nil:
    e.bindView(dst.sym, viewSource(src), src)   # (`view = obj`)
    return
  if dst.kind == nkDotExpr and dst[1].kind == nkSym and dst[1].sym.name.s == "msg" and
      isNimException(dst[0].typ):
    # (`e.msg = s` of an exception of Nim's, one `new` made: Python's, whose
    # message is its one argument)
    var o = dst[0]
    if o.kind in {nkHiddenDeref, nkDerefExpr}: o = o[0]
    let args = e.objTmp("PyTuple_Pack(1, " & e.obj(src) & ")", dst)
    e.chk("PyObject_SetAttr(" & e.obj(o) & ", " & e.konst('n', "args") & ", " & args &
      ") < 0", dst)
    return
  let (o, f) = e.pyField(dst)
  if f != nil:
    e.setAttr(o, f, (if isPy(f.typ): e.stored(src, f.typ) else: e.obj(src)), dst)
    return
  if dst.kind == nkSym and e.isCursor(dst.sym):
    e.cursorInto(e.localName(dst.sym), dst.typ, src)
    return
  if isNStr(dst.typ) and dst.kind != nkSym and e.objMade(dst):
    # (a Nim string in a tuple or an object: Python's str of it)
    e.setObj(e.exprRaw(dst), e.obj(src))
    return
  if dst.kind == nkBracketExpr and isNStr(dst[0].typ) and e.objMade(dst[0]):
    # (`t[0][i] = c` of a string a tuple holds: in a copy, which it then
    # holds)
    let tmp = e.expr(dst[0])
    let v = e.expr(src)
    e.ln e.seqAt(tmp, "(Py_ssize_t)(" & e.expr(dst[1]) & ")", dst[0].typ, dst) & " = " & v & ";"
    e.setObj(e.exprRaw(dst[0]), e.objTmp("__ntc_nstr_box(" & tmp & ")", dst))
    return
  e.assignInto((if dst.kind == nkSym and dst.sym.id in e.fn.deleted: e.localName(dst.sym)
                else: e.expr(dst)), dst.typ, src)
  if dst.kind == nkSym and dst.sym.id in e.pyGlobals:
    e.mirrorGlobal(dst.sym, dst)

proc condValue(e: var Emitter; n: PNode): string =
  ## A condition's C value, its temporaries given back.
  e.push
  let c = e.expr(n)
  if e.fn.scopes[^1].len > 0:
    result = e.cVar("int")
    e.ln result & " = " & c & ";"
  else: result = c
  e.pop

proc caseCond(e: var Emitter; sel: string; b: PNode): string =
  ## Whether `sel` is one of the values an `of` branch names.
  var conds: seq[string]
  for i in 0 ..< b.len - 1:
    let v = b[i]
    if isNStr(v.typ) and v.kind in {nkStrLit .. nkTripleStrLit}:
      # (a Nim string's: its bytes)
      conds.add "__ntc_nstr_eqc(" & sel & ", " & cstr(v.strVal) & ", " & $v.strVal.len & ")"
    elif v.kind == nkRange:
      conds.add e.rangeTest(sel, v, v[0].typ)
    else: conds.add sel & " == " & e.expr(v)
  conds.join(" || ")

proc branches(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode)) =
  ## An `if` or `case`, with `each` for what each branch does.
  if n.kind == nkCaseStmt:
    let sel = e.tmp
    e.ln e.hoist(e.decl(n[0].typ, sel, n), e.expr(n[0]))
    var first = true
    for i in 1 ..< n.len:
      let b = n[i]
      case b.kind
      of nkOfBranch:
        if not first and i == n.len - 1:
          # (the last of a `case` that covers each value: what is left, so C
          # sees no way past them all)
          e.ln "else { /* " & e.caseCond(sel, b).replace("*/", "* /") & " */"
        else:
          e.ln (if first: "if (" else: "else if (") & e.caseCond(sel, b) & ") {"
        first = false
      of nkElifBranch:
        e.ln (if first: "if (" else: "else if (") & e.expr(b[0]) & ") {"
        first = false
      else:
        e.ln(if first: "{" else: "else {")
      inc e.fn.ind
      each(e, b[^1])
      dec e.fn.ind
      e.ln "}"
    return
  var opened = 0   # (an `elif` whose condition takes statements: in `else`)
  for i, b in n:
    if b.kind == nkElifBranch or b.kind == nkElifExpr:
      var (lines, c) = e.capture(proc (e: var Emitter): string = e.condValue(b[0]))
      # (one Nim folded, as of a constant set's `in`: C's, said to be so)
      if c in ["0", "1"]: c = "(" & c & ")"
      if i == 0:
        e.fn.lines.add lines
        e.ln "if (" & c & ") {"
      elif lines.len == 0: e.ln "else if (" & c & ") {"
      else:
        e.ln "else {"
        inc e.fn.ind
        inc opened
        for l in lines: e.fn.lines.add "  " & l
        e.ln "if (" & c & ") {"
    else:
      e.ln "else {"
    inc e.fn.ind
    each(e, b[^1])
    dec e.fn.ind
    e.ln "}"
  for _ in 1 .. opened:
    dec e.fn.ind
    e.ln "}"

proc ownedLocal(e: var Emitter; s: PSym): string =
  ## An object variable of the function, declared first (see `objVar`).
  result = e.localName(s)
  if result notin e.fn.objVars:
    e.fn.decls.add "PyObject *" & result & " = NULL;"
    e.fn.objVars.add result

proc loopLocal(e: var Emitter; v: PSym; n: PNode): string =
  ## A loop's variable of a C value, declared where it is: what an item
  ## converts into. (A Nim string's is the function's, freed as it ends,
  ## and Nim's `lent` of one too: see `isLentSeq`.)
  let name = e.localName(v)
  if not isCSeq(v.typ):
    e.ln e.hoist(e.decl(v.typ, name, n), "")
    return name
  if v.typ.kind == tyVar: e.fail(n, "a `var` string of a Python container's is not done yet")
  if name notin e.fn.seqDecl:
    e.fn.seqDecl.incl name
    e.fn.decls.add "__ntc_seq " & name & " = {0};"
    e.fn.seqVars.add name
  name

proc pyLoop(e: var Emitter; src: PNode; vars: seq[PSym]; body, n: PNode; srcC = "";
            counter: PSym = nil; dictWalk = "") =
  ## A `for` over a Python object, as Python's: an iterator, and each item
  ## it gives, unpacked into several names (each converted to its type).
  ## With `counter`, `enumerate`'s: it counts the items from 0. With
  ## `dictWalk`, "items" (a key and a value), "keys" or "values" of `src`:
  ## an exact dict's own, by PyDict_Next, as Cython walks one.
  let dictItems = dictWalk.len > 0
  if vars.len == 1 and not isPy(vars[0].typ) and builtinOf(src.typ) == "str" and
      vars[0].typ.skipTypes(abstractRange).kind == tyChar and srcC.len == 0:
    # (a str's characters: `Py_UCS4`s, as Cython infers them, which a
    # `char` cannot hold; `$c` is the str of one)
    let v = vars[0]
    e.fn.ucs4.incl v.id
    let o = e.obj(src)
    let (len, i) = (e.cVar("Py_ssize_t"), e.tmp)
    e.ln len & " = PyUnicode_GetLength(" & o & ");"
    e.chk(len & " < 0", n)
    e.ln "for (" & e.forInit("Py_ssize_t", [(i, "0")]) & "; " & i & " < " & len & "; " & i & "++) {"
    e.ln "  " & e.hoist("Py_UCS4 " & e.localName(v), "PyUnicode_ReadChar(" & o & ", " & i & ")")
    e.body(body)
    e.ln "}"
    return
  if vars.len == 1 and isPy(vars[0].typ) and builtinOf(unwrapArg(src).typ) == "bytes" and
      srcC.len == 0 and counter == nil and not dictItems and vars[0].id notin e.envField:
    # (a bytes' items, from its buffer, as Cython walks one: each a small
    # int, which Python keeps made)
    # (one only read as a C number, `int(c)`, is the byte itself, as
    # Cython's `char`)
    let o = e.obj(unwrapArg(src))
    let asByte = onlyCNumber(body, vars[0])
    let (p, len, i) = (e.cVar("const char *"), e.cVar("Py_ssize_t"), e.tmp)
    e.ln p & " = PyBytes_AsString(" & o & ");"
    e.chk("!" & p, n)
    e.ln len & " = PyBytes_Size(" & o & ");"
    e.ln "for (" & e.forInit("Py_ssize_t", [(i, "0")]) & "; " & i & " < " & len & "; " & i & "++) {"
    if asByte:
      let c = e.cVar("unsigned char")
      e.ln "  " & c & " = (unsigned char)" & p & "[" & i & "];"
      e.fn.cBytes[vars[0].id] = c
    else:
      e.ln "  __NTC_SET(" & e.ownedLocal(vars[0]) & ", PyLong_FromLong((unsigned char)" &
        p & "[" & i & "]));"
    e.body(body)
    e.ln "}"
    if asByte: e.fn.cBytes.del vars[0].id
    return
  for v in vars:
    if vars.len == 1 and not isPy(v.typ) and builtinOf(src.typ) in ["str", "bytes"]:
      e.fail(n, "a `for` over a `" & builtinOf(src.typ) & "`'s characters is not done yet")
  # (a tuple of C numbers made for the loop, `for x in (a, b, i)`: a C
  # array of them, each made an object in its turn, not a tuple)
  var lit = src
  while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv} and lit.len == 2:
    lit = lit[1]
  if srcC.len == 0 and counter == nil and vars.len == 1 and
      lit.kind in {nkTupleConstr, nkBracket} and lit.len > 0:
    var ct = ""
    var boxer = ""
    for it in lit:
      if it.typ == nil or isPy(it.typ): ct = "-"; break
      let k = it.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
      let (c, b) =
        if k in {tyInt .. tyInt64}: ("long long", "__NTC_FROM_LL")
        elif k in {tyUInt .. tyUInt64}: ("unsigned long long", "__NTC_FROM_ULL")
        elif k in {tyFloat .. tyFloat64}: ("double", "PyFloat_FromDouble")
        else: ("-", "")
      if ct.len > 0 and ct != c: ct = "-"; break
      (ct, boxer) = (c, b)
    if ct != "-":
      var vals: seq[string]
      for it in lit: vals.add "(" & ct & ")(" & e.expr(it) & ")"
      let (arr, at) = (e.tmp, e.tmp)
      let v = vars[0]
      let h = if isPy(v.typ): e.ownedLocal(v) else: e.objVar
      e.ln "{ " & ct & " " & arr & "[] = {" & vals.join(", ") & "};"
      e.ln "for (" & e.forInit("Py_ssize_t", [(at, "0")]) & "; " & at & " < " & $lit.len &
        "; " & at & "++) {"
      inc e.fn.ind
      e.ln "__NTC_SET(" & h & ", " & boxer & "(" & arr & "[" & at & "]));"
      e.chk("!" & h, n)
      if isPy(v.typ): e.checked(h, v.typ, n)
      else: e.ln e.unbox(v.typ, h, e.loopLocal(v, n), e.failGoto(n), n)
      dec e.fn.ind
      e.body(body)
      e.ln "}"
      e.ln "}"
      return
  let iter = e.objVar
  let count = if counter != nil: e.cVar("Py_ssize_t") else: ""
  # (an exact list or tuple by its index, as Cython walks one, and as a
  # list's iterator does: the size again at each step; else its iterator)
  let (mode, at) =
    if srcC.len == 0 and not dictItems: (e.cVar("int"), e.cVar("Py_ssize_t"))
    else: ("", "")
  let (size, pos) = if dictItems: (e.cVar("Py_ssize_t"), e.cVar("Py_ssize_t")) else: ("", "")
  let o = if srcC.len > 0: srcC else: e.obj(src)
  e.push
  if dictItems:
    e.ln pos & " = 0;"
    e.ln "__NTC_SET(" & iter & ", __ntc_items_iter(" & o & ", " & e.konst('n', dictWalk) &
      ", &" & size & "));"
  elif mode.len > 0:
    e.ln mode & " = PyList_CheckExact(" & o & ") ? 1 : PyTuple_CheckExact(" & o & ") ? 2 : 0;"
    e.ln at & " = 0;"
    e.ln "__NTC_SET(" & iter & ", " & mode & " ? Py_NewRef(" & o & ") : PyObject_GetIter(" & o & "));"
  else:
    e.ln "__NTC_SET(" & iter & ", PyObject_GetIter(" & o & "));"
  e.pop
  e.chk("!" & iter, n)
  if counter != nil: e.ln count & " = 0;"
  var holders: seq[string]
  for v in vars:
    holders.add(if isPy(v.typ): e.ownedLocal(v) else: e.objVar)
  let k = e.tmp
  e.ln "for (;;) {"
  inc e.fn.ind
  if dictItems:
    let u = e.tmp
    e.ln "PyObject *" & u & "[2];"
    let (kp, vp) = case dictWalk
                   of "keys": ("&" & u & "[0]", "NULL")
                   of "values": ("NULL", "&" & u & "[0]")
                   else: ("&" & u & "[0]", "&" & u & "[1]")
    e.ln "{ int __r = __ntc_items_next(" & iter & ", " & size & ", &" & pos & ", " & kp &
      ", " & vp & ");"
    e.ln "  if (__ntc_unlikely(__r < 0)) " & e.failGoto(n)
    e.ln "  if (!__r) break;"
    e.ln "}"
    for i, h in holders: e.ln "__NTC_SET(" & h & ", " & u & "[" & $i & "]);"
  elif mode.len > 0:
    e.ln "PyObject *" & k & ";"
    e.ln "if (" & mode & " == 1) {"
    e.ln "  if (" & at & " >= PyList_Size(" & iter & ")) break;"
    e.ln "  " & k & " = PyList_GetItemRef(" & iter & ", " & at & "++);"
    e.ln "  " & "if (__ntc_unlikely(!" & k & ")) " & e.failGoto(n)
    e.ln "} else if (" & mode & " == 2) {"
    e.ln "  if (" & at & " >= PyTuple_Size(" & iter & ")) break;"
    e.ln "  " & k & " = Py_NewRef(PyTuple_GetItem(" & iter & ", " & at & "++));"
    e.ln "} else {"
    e.ln "  " & k & " = PyIter_Next(" & iter & ");"
    e.ln "  if (!" & k & ") {"
    e.ln "    if (__ntc_unlikely(PyErr_Occurred())) " & e.failGoto(n)
    e.ln "    break;"
    e.ln "  }"
    e.ln "}"
  else:
    e.ln "PyObject *" & k & " = PyIter_Next(" & iter & ");"
    e.ln "if (!" & k & ") {"
    e.chk("PyErr_Occurred()", n)
    e.ln "  break;"
    e.ln "}"
  if dictItems: discard
  elif vars.len == 1:
    e.ln "__NTC_SET(" & holders[0] & ", " & k & ");"
  else:
    let u = e.tmp
    e.ln "{ PyObject *" & u & "[" & $vars.len & "]; int __r = __ntc_unpack(" & k &
      ", " & $vars.len & ", " & u & "); Py_DECREF(" & k & ");"
    e.ln "  if (__r < 0) " & e.failGoto(n)
    for i, h in holders: e.ln "  __NTC_SET(" & h & ", " & u & "[" & $i & "]);"
    e.ln "}"
  for i, v in vars:
    if isPy(v.typ): e.checked(holders[i], v.typ, n)
    else: e.ln e.unbox(v.typ, holders[i], e.loopLocal(v, n), e.failGoto(n), n)
  if counter != nil:
    # (the count, then the next: a `continue` counts too)
    if isPy(counter.typ):
      let h = e.ownedLocal(counter)
      e.ln "__NTC_SET(" & h & ", PyLong_FromSsize_t(" & count & "));"
      e.chk("!" & h, n)
    else:
      e.ln e.hoist(e.decl(counter.typ, e.localName(counter), n),
        e.castTo(counter.typ, count, n))
    e.ln count & "++;"
  dec e.fn.ind
  e.body(body)
  e.ln "}"
  e.ln "Py_CLEAR(" & iter & ");"

proc patternKids(p: PNode): seq[PNode] =
  for c in p:
    if c.kind != nkEmpty: result.add c

proc assignPattern(e: var Emitter; o: string; pats: seq[PNode]; n: PNode) =
  ## The object `o` (a reference this takes) into the names of `pats`:
  ## one name, or Python's unpacking of as many items, nested as written.
  if pats.len == 1 and pats[0].kind != nkSym:
    # (`for (a, b) in xs`: one pattern, which is the items)
    e.assignPattern(o, patternKids(pats[0]), n)
    return
  if pats.len == 1 and pats[0].kind == nkSym:
    let v = pats[0].sym
    if isPy(v.typ):
      let h = e.ownedLocal(v)
      e.ln "__NTC_SET(" & h & ", " & o & ");"
      e.checked(h, v.typ, n)
    elif e.ownsItems(v.typ):
      # (a tuple of objects: references of its own, as `o` goes)
      e.tupleLocal(e.localName(v), v.typ, n)
      e.ln "{ int __r = 0; " & e.unboxTuple(v.typ, o, e.localName(v), "__r = -1", n) &
        " Py_DECREF(" & o & "); if (__r < 0) " & e.failGoto(n) & " }"
    else:
      e.ln "{ int __r = 0; " & e.unbox(v.typ, o, e.loopLocal(v, n), "__r = -1", n) &
        " Py_DECREF(" & o & "); if (__r < 0) " & e.failGoto(n) & " }"
    return
  inc e.fn.tmps
  let u = "__ntc_u" & $e.fn.tmps
  e.fn.decls.add "PyObject *" & u & "[" & $pats.len & "];"
  e.ln "{ int __r = __ntc_unpack(" & o & ", " & $pats.len & ", " & u & "); Py_DECREF(" & o & ");"
  e.ln "  if (__r < 0) " & e.failGoto(n) & " }"
  for i, p in pats:
    let item = u & "[" & $i & "]"
    if p.kind == nkSym: e.assignPattern(item, @[p], n)
    else: e.assignPattern(item, patternKids(p), n)

proc pyLoopPattern(e: var Emitter; src: PNode; pats: seq[PNode]; body, n: PNode) =
  ## A `for` over a Python object whose items unpack into nested names
  ## (`for k, (a, b) in xs`).
  let iter = e.objVar
  e.push
  e.ln "__NTC_SET(" & iter & ", PyObject_GetIter(" & e.obj(src) & "));"
  e.pop
  e.chk("!" & iter, n)
  let k = e.tmp
  e.ln "for (;;) {"
  inc e.fn.ind
  e.ln "PyObject *" & k & " = PyIter_Next(" & iter & ");"
  e.ln "if (!" & k & ") {"
  e.chk("PyErr_Occurred()", n)
  e.ln "  break;"
  e.ln "}"
  e.assignPattern(k, pats, n)
  dec e.fn.ind
  e.body(body)
  e.ln "}"
  e.ln "Py_CLEAR(" & iter & ");"

proc itemPtr(e: var Emitter; item: PType; name: string; n: PNode): string =
  ## A pointer to an array's item, declared: `T *p`, or of an item that is
  ## an array itself, `T (*p)[n]`.
  if item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray:
    e.decl(item, "(*" & name & ")", n)
  else: e.decl(item, "*" & name, n)


var unpackIds = IdGenerator(module: 0x3FFF_FFF0, symId: 0)
  ## (the tuples of loops that unpack one, `for a, b in xs`: no module's)

proc unpackInto(e: var Emitter; xv: PSym; viaPtr: bool; n: PNode) =
  ## The names `for a, b in xs.items` unpacks each item into: its fields,
  ## lent, as Nim's are (a string or an object not copied).
  if xv.id notin e.fn.unpacked: return
  let vars = e.fn.unpacked[xv.id]
  e.fn.unpacked.del xv.id
  let src = if viaPtr: "(*" & e.localName(xv) & ")" else: e.localName(xv)
  for i, v in vars:
    let t = v.typ.skipTypes({tyLent, tyVar})
    if v.typ.kind in {tyLent, tyVar} and not isLentSeq(v.typ) and not isPy(t):
      # (a C value's `lent`, which Nim reads through: the field itself)
      e.ln e.hoist(e.itemPtr(t, e.localName(v), n), "&" & src & ".f" & $i)
    else: e.ln e.hoist(e.decl(t, e.localName(v), n), src & ".f" & $i)

proc seqLoop(e: var Emitter; src: PNode; iv, xv: PSym; body, n: PNode; pair: PSym = nil) =
  ## `for x in s` or `for i, x in s` of a seq of C values: as many as it
  ## has as the loop starts, each item read as Nim's `[]` reads it, checked
  ## against the length it has then. Of `mitems` or `mpairs`, `x` is the
  ## item itself, a pointer to it in the seq's items.
  let st = seqArg(src).typ
  e.seqOfArrays(st, n)
  let ct = e.cType(seqItem(st), n)
  # (the function's, which a generator's frame keeps between its yields)
  let (p, k, len) = (e.cVar("__ntc_seq *"), e.cVar("Py_ssize_t"), e.cVar("Py_ssize_t"))
  e.ln "{"
  inc e.fn.ind
  var sv = e.seqLv(src)
  if sv.startsWith("__NTC_LIT(") or sv.startsWith("(("):
    let held = e.cVar("__ntc_seq")   # (a literal's: no variable's)
    e.ln held & " = " & sv & ";"
    sv = held
  e.ln p & " = &" & sv & ";"
  e.ln len & " = " & p & "->len;"
  e.ln "for (" & k & " = 0; " & k & " < " & len & "; " & k & "++) {"
  inc e.fn.ind
  let c = e.cVar("Py_ssize_t")
  e.ln c & " = __ntc_ix(" & k & ", " & p & "->len);"
  e.chk(c & " < 0", n)
  if iv != nil:
    e.ln e.hoist(e.decl(iv.typ, e.localName(iv), n), e.castTo(iv.typ, k, n))
  let item = "__NTC_ITEMS(" & ct & ", *" & p & ")[" & c & "]"
  if pair != nil:
    # (`for it in a.pairs`, of one variable: a tuple of the index and the
    # item, the seq's own, as the item of `for x in a` is)
    if ownsObjs(st): e.fail(n, "a `for` of one variable over the `pairs` of a seq of Python objects is not done yet")
    e.ln e.hoist(e.decl(pair.typ, e.localName(pair), n),
      "((" & e.cType(pair.typ, n) & "){" & k & ", " & item & "})")
    e.unpackInto(pair, false, n)
  elif ownsObjs(st) and xv.typ.kind == tyVar:
    # (the item itself: a pointer to it, read through, as a `var` one's)
    e.fn.itemPtrs.incl xv.id
    e.ln e.hoist("PyObject **" & e.localName(xv), "&" & item)
  elif ownsObjs(st):
    e.ln e.hoist("PyObject *" & e.localName(xv), item)   # (lent: the seq's)
  elif xv.typ.kind == tyLent and not isLentSeq(xv.typ):
    # (Nim's `lent T`, which it reads through a pointer: to a copy of the
    # item, which the body's changes to the seq leave be)
    let copy = e.tmp
    e.ln e.hoist(ct & " " & copy, item)
    e.ln e.hoist(ct & " *" & e.localName(xv), "&" & copy)
    e.unpackInto(xv, true, n)
  elif xv.typ.kind == tyVar:
    e.ln e.hoist(e.itemPtr(seqItem(st), e.localName(xv), n), "&" & item)
    e.unpackInto(xv, true, n)
  else:
    e.ln e.hoist(e.decl(xv.typ, e.localName(xv), n), item)
    e.unpackInto(xv, false, n)
  dec e.fn.ind
  e.body(body)
  e.ln "}"
  dec e.fn.ind
  e.ln "}"

proc oaLoop(e: var Emitter; src: PNode; iv, xv: PSym; body, n: PNode) =
  ## `for x in xs` or `for i, x in xs` (and `mitems`, `mpairs`, whose `x` is
  ## the item itself) of an openArray: each of its items.
  let o = e.oaOf(src)
  let item = oaArg(src).typ.skipTypes({tyGenericInst, tyAlias, tySink, tyVar, tyLent}).elementType
  let k = e.tmp
  e.ln "for (" & e.forInit("Py_ssize_t", [(k, "0")]) & "; " & k & " < " & o & ".len; " &
    k & "++) {"
  inc e.fn.ind
  if iv != nil:
    e.ln e.hoist(e.decl(iv.typ, e.localName(iv), n), e.castTo(iv.typ, k, n))
  let name = e.localName(xv)
  if isPy(item) and xv.typ.kind == tyVar:
    e.fn.itemPtrs.incl xv.id
    e.ln e.hoist("PyObject **" & name, "&" & o & ".p[" & k & "]")
  elif isPy(item):
    e.ln e.hoist("PyObject *" & name, o & ".p[" & k & "]")   # (lent)
  elif xv.typ.kind == tyVar or xv.typ.kind == tyLent and not isLentSeq(xv.typ):
    let p = if item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray: e.decl(item, "(*" & name & ")", n)
            else: e.decl(item, "*" & name, n)
    e.ln e.hoist(p, "&" & o & ".p[" & k & "]")
    e.unpackInto(xv, true, n)
  elif item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray:
    e.ln e.hoist(e.decl(item, name, n), "")
    e.ln "memcpy(" & name & ", " & o & ".p[" & k & "], sizeof(" & name & "));"
  else:
    e.ln e.hoist(e.decl(item, name, n), o & ".p[" & k & "]")
    e.unpackInto(xv, false, n)
  dec e.fn.ind
  e.body(body)
  e.ln "}"

proc arrayOf(e: var Emitter; a: PNode): string =
  ## An array to loop over, as a pointer to its first item (of `mitems`'s
  ## `var` one, the array itself, not its address).
  let x = if a.kind == nkHiddenAddr and a.len == 1: a[0] else: a
  # (a `var` array's pointer to it: the array)
  if x.typ != nil and x.typ.kind == tyVar: "(*" & e.expr(x) & ")" else: e.expr(x)

proc pairsLoop(e: var Emitter; n: PNode) =
  ## `for i, x in a`, over an array: its indexes and items.
  let call = n[2]
  if isPy(call[1].typ):
    e.pyLoop(call[1], @[n[0].sym, n[1].sym], n[3], n)
    return
  if isCSeq(seqArg(call[1]).typ) and constItems(seqArg(call[1])) == nil:
    e.seqLoop(call[1], n[0].sym, n[1].sym, n[3], n)
    return
  if isOpenArray(oaArg(call[1]).typ) or isOaSlice(oaArg(call[1])):
    e.oaLoop(call[1], n[0].sym, n[1].sym, n[3], n)
    return
  let a = call[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
  let (first, last) = e.arrayBounds(call[1])
  if last < first - 1: e.fail(n, "a `for` over a `" & typeToString(a) & "` is not done yet")
  let len = last - first + 1
  let (k, p) = (e.tmp, e.tmp)
  let (iv, xv) = (n[0].sym, n[1].sym)
  let item = a.elementType
  e.ln "{"
  inc e.fn.ind
  e.ln e.hoist(e.itemPtr(item, p, n), e.arrayOf(call[1]))
  e.ln "for (" & e.forInit("Py_ssize_t", [(k, "0")]) & "; " & k & " < " & $len & "; " & k & "++) {"
  e.ln "  " & e.hoist(e.decl(iv.typ, e.localName(iv), n),
    e.castTo(iv.typ, k & " + " & $first, n))
  if xv.typ.kind == tyVar or xv.typ.kind == tyLent and not isLentSeq(xv.typ):
    e.ln "  " & e.hoist(e.itemPtr(item, e.localName(xv), n), "&" & p & "[" & k & "]")
  elif item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray:
    e.ln "  " & e.hoist(e.decl(item, e.localName(xv), n), "")
    e.ln "  memcpy(" & e.localName(xv) & ", " & p & "[" & k & "], sizeof(" &
      e.localName(xv) & "));"
  else:
    e.ln "  " & e.hoist(e.decl(item, e.localName(xv), n), p & "[" & k & "]")
  e.body(n[3])
  e.ln "}"
  dec e.fn.ind
  e.ln "}"

proc libIterator(e: Emitter; s: PSym): bool =
  ## Whether `s` is an inline iterator of `libModules` or
  ## `plainLibModules`, of a body: nimext inlines it, as Nim does.
  let m = moduleOf(s)
  s.kind == skIterator and m != nil and
    e.nimSourced(m) and
    s.typ != nil and s.typ.callConv != ccClosure and
    e.homeFile(s) notin e.run.modules and
    s.ast != nil and s.ast.len > bodyPos and s.ast[bodyPos].kind != nkEmpty

proc ownSyms(n: PNode; owner: PSym; acc: var seq[int]) =
  ## The ids of the locals of `owner` that `n` names.
  if n == nil: return
  if n.kind == nkSym:
    if n.sym.owner == owner and n.sym.kind in {skParam, skVar, skLet, skForVar, skTemp}:
      acc.add n.sym.id
    return
  for i in 0 ..< n.safeLen: ownSyms(n[i], owner, acc)

proc inlineFor(e: var Emitter; n: PNode) =
  ## `for v in it(args): body` of an iterator of Nim's library: its body
  ## here, its parameters the arguments, and at each `yield x`, `v = x` and
  ## `body`. A `break` in `body` leaves it all, and a `continue` goes to
  ## that `yield`'s end.
  let call = n[^2]
  let it = call[0].sym
  let ft = it.typ
  let exit = "__ntc_Lb" & e.tmp[6 .. ^1]
  e.fn.blocks.add BlockAt(label: exit, scopes: e.fn.scopes.len,
    unwind: e.fn.unwind.len, loops: e.fn.loops)
  var vars: seq[PSym]
  var body = n[^1]
  for i in 0 ..< n.len - 2:
    if n[i].kind == nkVarTuple and n[i].len >= 2 and n[i][0].kind == nkSym and
        ft.returnType != nil:
      # (`for k, (a, b) in pairs(t)`: the tuple in a variable of its own,
      # and its items named as the body begins, as `let (a, b) = v` does)
      var vt = ft.returnType
      if n.len - 2 > 1:
        let rt = vt.skipTypes({tyGenericInst, tyAlias})
        vt = if rt.kind == tyTuple and i < rt.kidsLen: rt[i] else: nil
      if vt != nil and vt.kind notin {tyVar, tyLent} and
          vt.skipTypes({tyGenericInst, tyAlias}).kind == tyTuple:
        let tv = newSym(skForVar, n[i][0].sym.name, unpackIds, n[i][0].sym.owner, n[i].info)
        tv.typ = vt
        let unpack = copyNode(n[i])
        for j in 0 ..< n[i].len - 1: unpack.add n[i][j]
        unpack.add newNodeI(nkEmpty, n[i].info)
        unpack.add newSymNode(tv, n[i].info)
        body = newTreeI(nkStmtList, body.info, newTreeI(nkLetSection, n[i].info, unpack), body)
        vars.add tv
        continue
    if n[i].kind != nkSym: e.fail(n, "a `for` over `" & it.name.s & "` that unpacks is not done yet")
    vars.add n[i].sym
  # (its locals named afresh: it may be inlined in itself)
  var ids: seq[int]
  ownSyms(it.ast, it, ids)
  var saved: seq[(int, string)]
  for id in ids:
    if id in e.fn.names:
      saved.add (id, e.fn.names[id])
      e.fn.names.del id
  e.ln "{"
  inc e.fn.ind
  for i in 1 ..< call.len:
    if i >= ft.n.len or ft.n[i].kind != nkSym: continue
    let p = ft.n[i].sym
    if isMarker(p.typ): continue
    # (the caller's value, as a call passes it: borrowed, not freed here)
    e.ln e.decl(p.typ, e.localName(p), call[i]) & " = " & e.expr(call[i]) & ";"
  e.fn.inl.add InlineFor(vars: vars, body: body, blockAt: e.fn.blocks.high,
    loops: e.fn.loops)
  e.stmt(it.ast[bodyPos])
  discard e.fn.inl.pop()
  dec e.fn.ind
  e.ln "}"
  for id in ids: e.fn.names.del id
  for (id, name) in saved: e.fn.names[id] = name
  let b = e.fn.blocks.pop()
  if b.used: e.ln exit & ":;"

proc inlineYield(e: var Emitter; n: PNode) =
  ## An inlined iterator's `yield x` (see `inlineFor`): the loop's
  ## variables given `x`, and its body.
  let fr = e.fn.inl.pop()
  let label = "__ntc_Lc" & e.tmp[6 .. ^1]
  e.ln "{"
  inc e.fn.ind
  var x = n[0]
  if fr.vars.len == 1:
    e.declareLocal(fr.vars[0], x, n)
  else:
    while x.kind in {nkHiddenStdConv, nkHiddenSubConv} and x.len == 2: x = x[1]
    let xt = x.typ.skipTypes(abstractInst + {tyAlias})
    if x.kind == nkSym and xt.kind == tyTuple and xt.len == fr.vars.len:
      # (a tuple variable's: each of its items)
      for i, v in fr.vars:
        e.declareLocal(v, newTreeIT(nkBracketExpr, x.info, xt[i], x,
          newIntNode(nkIntLit, i)), n)
    else:
      if x.kind != nkTupleConstr or x.len != fr.vars.len:
        e.fail(n, "a `yield` of a tuple that a `for` unpacks is not done yet")
      for i, v in fr.vars:
        e.declareLocal(v, (if x[i].kind == nkExprColonExpr: x[i][1] else: x[i]), n)
  # (the loop's body sees the blocks around the `for`, not the iterator's)
  let outer = e.fn.blocks[0 .. ^1]
    # (a copy of its own: Nim may make a `let` of them a view, which an
    # iterator inlined in this body would then shorten)
  e.fn.blocks.setLen(fr.blockAt + 1)
  e.fn.blocks[^1].cont = label
  e.fn.blocks[^1].contScopes = e.fn.scopes.len
  e.fn.blocks[^1].contUnwind = e.fn.unwind.len
  e.fn.blocks[^1].contUsed = false
  let loops = e.fn.loops
  e.fn.loops = fr.loops
  e.stmt(fr.body)
  e.fn.loops = loops
  let mine = e.fn.blocks[^1]
  e.fn.blocks = outer
  e.fn.blocks[fr.blockAt].used = mine.used
  if mine.contUsed: e.ln label & ":;"
  dec e.fn.ind
  e.ln "}"
  e.fn.inl.add fr

proc forStmt(e: var Emitter; n: PNode) =
  ## A `for` over system's iterators of numbers and of an array's items, or
  ## over a Python object (`items`, `pairs` and prelude.nim's `pyEach` of one:
  ## each item, unpacked into the names).
  block:
    # (a loop's variable that a closure shares, its env's: the loop has one
    # of the function's own, which the env's is given as each turn starts)
    var given: seq[(PSym, PSym)]
    var loop = newNodeI(nkForStmt, n.info)
    for i in 0 ..< n.len - 2:
      var names = n[i]
      if names.kind == nkVarTuple: names = copyNode(names)
      for k in 0 ..< (if n[i].kind == nkVarTuple: n[i].len else: 1):
        let x = if n[i].kind == nkVarTuple: n[i][k] else: n[i]
        var mine = x
        if x.kind == nkSym and x.sym.id in e.envField:
          let own = newSym(skForVar, x.sym.name, unpackIds, x.sym.owner, x.info)
          own.typ = x.sym.typ
          given.add (x.sym, own)
          mine = newSymNode(own, x.info)
        if n[i].kind == nkVarTuple: names.add mine
        else: names = mine
      loop.add names
    if given.len > 0:
      var body = newNodeI(nkStmtList, n[^1].info)
      for (shared, own) in given:
        body.add newTreeI(nkLetSection, n[^1].info, newTreeI(nkIdentDefs, n[^1].info,
          newSymNode(shared, n[^1].info), newNodeI(nkEmpty, n[^1].info),
          newSymNode(own, n[^1].info)))
      body.add n[^1]
      loop.add n[^2]
      loop.add body
      e.forStmt(loop)
      return
  block:
    let call = n[^2]
    if call.kind in nkCallKinds and call[0].kind == nkSym and e.libIterator(call[0].sym):
      e.inlineFor(n)
      return
    var vars: seq[PSym]
    for i in 0 ..< n.len - 2:
      if n[i].kind == nkSym: vars.add n[i].sym
    # (`for (a, b) in xs`, one tuple of names: as `for a, b in xs`)
    var flat = vars
    if n.len == 3 and n[0].kind == nkVarTuple:
      for i in 0 ..< n[0].len - 1:
        if n[0][i].kind == nkSym: flat.add n[0][i].sym
      if flat.len != n[0].len - 1: flat.setLen 0
    if flat.len >= 2 and (vars.len == n.len - 2 or vars.len == 0) and
        call.kind in nkCallKinds and
        call.len == 2 and call[0].kind == nkSym and call[0].sym.name.s in ["items", "mitems"] and
        (fromSystem(call[0].sym) or e.fromLibrary(call[0].sym)) and call.typ != nil and
        not isPy(call[1].typ) and
        (let tt = call.typ.skipTypes({tyLent, tyVar, tyGenericInst, tyAlias});
         tt.kind == tyTuple and tt.kidsLen == flat.len):
      # (`for a, b in xs.items` of tuples: each item, its fields named)
      let tv = newSym(skForVar, flat[0].name, unpackIds, flat[0].owner, n.info)
      tv.typ = call.typ
      e.fn.unpacked[tv.id] = flat
      e.forStmt(newTreeI(nkForStmt, n.info, newSymNode(tv), call, n[^1]))
      if tv.id in e.fn.unpacked: e.fail(n, "a `for` that unpacks a `" &
        typeToString(call[1].typ) & "`'s items is not done yet")
      return
    if vars.len == n.len - 2 and call.kind in nkCallKinds and call[0].kind == nkSym and
        call[0].sym.kind == skIterator and not call[0].sym.hasPragma(["def"]) and
        not fromPrelude(call[0].sym) and not fromSystem(call[0].sym) and
        call[0].sym.ast != nil and e.homeFile(call[0].sym) == e.ownFile and
        call[0].sym.owner != nil and call[0].sym.owner.kind == skModule and
        call[0].sym.owner.name.s != "nimext_shared" and
        not (call[0].sym.name.s == "items" and e.methodClass(call[0].sym) != nil):
      # (one of the module's own iterators: its generator, as the translator's)
      let g = e.objTmp(e.procName(call[0].sym) & "(" & e.callArgs(call) & ")", n)
      e.pyLoop(call, vars, n[^1], n, g)
      return
    if vars.len == 1 and n.len == 3 and call.kind in nkCallKinds and call.len == 2 and
        call[0].kind == nkSym and call[0].sym.name.s == "items" and fromPrelude(call[0].sym):
      # (`for v in d.values()` and `for k in d.keys()` of a dict: by
      # PyDict_Next, as Cython walks one, with no list made)
      var part = call[1]
      while part.kind in {nkHiddenStdConv, nkHiddenSubConv} and part.len == 2: part = part[1]
      if part.kind in nkCallKinds and part.len == 2 and part[0].kind == nkSym and
          part[0].sym.name.s in ["values", "keys"] and fromPrelude(part[0].sym):
        var d = part[1]
        while d.kind in {nkHiddenStdConv, nkHiddenSubConv} and d.len == 2: d = d[1]
        if builtinOf(d.typ) == "dict":
          e.pyLoop(d, vars, n[^1], n, dictWalk = part[0].sym.name.s)
          return
    if vars.len == n.len - 2 and call.kind in nkCallKinds and call.len == 2 and
        call[0].kind == nkSym and isPy(call[1].typ) and
        call[0].sym.name.s in ["items", "mitems", "pairs", "pyEach"] and
        (fromPrelude(call[0].sym) or e.homeFile(call[0].sym) != e.ownFile or
         call[0].sym.name.s == "items" and e.methodClass(call[0].sym) != nil):
      var src = call[1]
      while src.kind in {nkHiddenStdConv, nkHiddenSubConv} and src.len == 2: src = src[1]
      if vars.len == 2 and (fromPrelude(call[0].sym) or e.homeFile(call[0].sym) != e.ownFile) and
          call[0].sym.name.s == "pairs":
        # (`for a, b in x`, as the translator writes it: a dict's `items()`,
        # a list's or tuple's `enumerate`, or else each item unpacked)
        let b = builtinOf(src.typ)
        let t = src.typ.skipTypes({tyVar, tyLent, tySink, tyAlias})
        if b == "dict":
          e.pyLoop(src, vars, n[^1], n, dictWalk = "items")
          return
        if b == "str" and not isPy(vars[1].typ) and
            vars[1].typ.skipTypes(abstractRange).kind == tyChar and not isPy(vars[0].typ):
          # (`for i, c in s`: each index, and the `Py_UCS4` there)
          e.fn.ucs4.incl vars[1].id
          let o = e.obj(src)
          let len = e.cVar("Py_ssize_t")
          let k = e.tmp
          e.ln len & " = PyUnicode_GetLength(" & o & ");"
          e.chk(len & " < 0", n)
          e.ln "for (" & e.forInit("Py_ssize_t", [(k, "0")]) & "; " & k & " < " & len &
            "; " & k & "++) {"
          e.ln "  " & e.hoist(e.decl(vars[0].typ, e.localName(vars[0]), n),
            e.castTo(vars[0].typ, k, n))
          e.ln "  " & e.hoist("Py_UCS4 " & e.localName(vars[1]),
            "PyUnicode_ReadChar(" & o & ", " & k & ")")
          e.body(n[^1])
          e.ln "}"
          return
        if b in ["list", "tuple"] or (t.kind == tyGenericInst and
            typeToString(t).startsWith("PyListOf[")):
          # (its items, and a count of them, as `enumerate` gives them)
          e.pyLoop(src, @[vars[1]], n[^1], n, counter = vars[0])
          return
      e.pyLoop(call[1], vars, n[^1], n)
      return
    if vars.len != n.len - 2 and call.kind in nkCallKinds and call.len == 2 and
        call[0].kind == nkSym and isPy(call[1].typ) and
        call[0].sym.name.s in ["items", "mitems", "pairs", "pyEach"]:
      var pats: seq[PNode]
      for i in 0 ..< n.len - 2: pats.add n[i]
      e.pyLoopPattern(call[1], pats, n[^1], n)
      return
  if n.len == 4 and n[0].kind == nkSym and n[1].kind == nkVarTuple and
      n[2].kind in nkCallKinds and n[2].len == 2 and n[2][0].kind == nkSym and
      n[2][0].sym.name.s in ["pairs", "mpairs"] and
      (fromPrelude(n[2][0].sym) or e.homeFile(n[2][0].sym) != e.ownFile) and
      not isPy(n[2][1].typ) and n[2].typ != nil and
      (let pt = n[2].typ.skipTypes({tyGenericInst, tyAlias});
       pt.kind == tyTuple and pt.kidsLen == 2):
    # (`for i, (a, b) in xs` of tuples: each item, its fields named)
    var names: seq[PSym]
    for i in 0 ..< n[1].len - 1:
      if n[1][i].kind == nkSym: names.add n[1][i].sym
    var it = n[2].typ.skipTypes({tyGenericInst, tyAlias})[1]
    if it.kind != tyVar and names.len > 0 and names.anyIt(it.typ.kind == tyVar):
      # (`mpairs`: the item itself, as each of its names is)
      let item = it
      it = newType(tyVar, unpackIds, names[0].owner)
      it.rawAddSon item
    let tt = it.skipTypes({tyLent, tyVar, tyGenericInst, tyAlias})
    if names.len == n[1].len - 1 and tt.kind == tyTuple and tt.kidsLen == names.len:
      let tv = newSym(skForVar, names[0].name, unpackIds, names[0].owner, n.info)
      tv.typ = it
      e.fn.unpacked[tv.id] = names
      e.pairsLoop(newTreeI(nkForStmt, n.info, n[0], newSymNode(tv), n[2], n[3]))
      if tv.id in e.fn.unpacked: e.fail(n, "a `for` that unpacks a `" &
        typeToString(n[2][1].typ) & "`'s items is not done yet")
      return
  if n.len == 4 and n[0].kind == nkSym and n[1].kind == nkSym and
      n[2].kind in nkCallKinds and n[2][0].kind == nkSym and
      n[2][0].sym.name.s in ["pairs", "mpairs"] and
      (fromPrelude(n[2][0].sym) or e.homeFile(n[2][0].sym) != e.ownFile):
    e.pairsLoop(n)
    return
  if n.len != 3 or n[0].kind != nkSym: e.fail(n, "a `for` of several variables is not done yet")
  let v = n[0].sym
  let call = n[1]
  if call.kind notin nkCallKinds or call[0].kind != nkSym:
    e.fail(n, "a `for` over no iterator")
  let it = call[0].sym
  if it.owner != nil and it.owner.kind == skModule and it.owner.name.s == "nimext_shared":
    # (a loop over a member that two classes have, of an unchecked value:
    # Python's call, and its iterator)
    var args: seq[DynArg]
    if call.len > 2:
      for a in bracketItems(call[2]): args.add DynArg(kind: 'p', value: e.obj(a))
    let g = e.dynCall("", e.obj(call[1]), attrName(it.name.s), args, n)
    e.pyLoop(call, @[v], n[2], n, g)
    return
  if it.kind == skIterator and not fromPrelude(it) and it.hasPragma(["def"]) and
      e.homeFile(it) != e.ownFile:
    # (another module's generator: called as Python's, a method of its first
    # argument's, or its module's)
    var args: seq[DynArg]
    for i in 1 ..< call.len: args.add DynArg(kind: 'p', value: e.obj(call[i]))
    let home = e.homeFile(it)
    if home notin e.run.modules: e.fail(n, "a generator of a module nimext did not compile")
    let g =
      if call.len > 1 and isPy(call[1].typ) and
          it.typ.n.len > 1 and it.typ.n[1].kind == nkSym and it.typ.n[1].sym.name.s == "self":
        e.dynCall("", args[0].value, attrName(it.name.s), args[1 .. ^1], n)
      else:
        e.dynCall(e.objTmp("PyObject_GetAttr(" & e.importedModule(e.run.modules[home]) &
          ", " & e.konst('n', attrName(it.name.s)) & ")", n), "", "", args, n)
    e.pyLoop(call, @[v], n[2], n, g)
    return
  if it.kind == skIterator and not fromPrelude(it) and it.hasPragma(["def"]):
    # (a generator of the module's: its object, iterated as Python's)
    let g = e.objTmp(e.procName(it) & "(" & e.callArgs(call) & ")", n)
    e.pyLoop(call, @[v], n[2], n, g)
    return
  let name = e.localName(v)
  let k = e.tmp
  let stop = e.tmp
  case it.name.s
  of "..<":
    let t = e.decl(v.typ, "", n).strip
    e.ln "for (" & e.forInit(t, [(k, e.expr(call[1])), (stop, e.expr(call[2]))]) &
      "; " & k & " < " & stop & "; " & k & "++) {"
    e.ln "  " & e.hoist(e.decl(v.typ, name, n), k)
  of "..", "countup", "countdown":
    # (Nim's count in an `int`, past the end, which C would overflow in T)
    let down = it.name.s == "countdown"
    let step = if call.len > 3: e.expr(call[3]) else: "1"
    e.ln "for (" & e.forInit("Py_ssize_t", [(k, "(Py_ssize_t)" & e.expr(call[1])),
      (stop, "(Py_ssize_t)" & e.expr(call[2]))]) & "; " & k &
      (if down: " >= " else: " <= ") & stop & "; " & k &
      (if down: " -= " else: " += ") & "(Py_ssize_t)" & step & ") {"
    e.ln "  " & e.hoist(e.decl(v.typ, name, n), e.castTo(v.typ, k, n))
  of "items", "mitems":
    if isPy(call[1].typ):
      e.pyLoop(call[1], @[v], n[2], n)
      return
    if isCSeq(seqArg(call[1]).typ) and constItems(seqArg(call[1])) == nil:
      e.seqLoop(call[1], nil, v, n[2], n)
      return
    if isOpenArray(oaArg(call[1]).typ) or isOaSlice(oaArg(call[1])):
      e.oaLoop(call[1], nil, v, n[2], n)
      return
    let a = call[1].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    if a.skipTypes(abstractRange).kind == tySet:
      # (Nim's set: its members in order. Nim's `items` is inlined with a
      # variable, or a field of one, in its place, so what the body does
      # to that set the loop sees; any other value is worked out once.)
      proc live(x: PNode): bool =
        case x.kind
        of nkSym: true
        of nkDotExpr, nkDerefExpr, nkHiddenDeref, nkAddr, nkHiddenAddr: live(x[0])
        else: false
      let st = a.skipTypes(abstractRange)
      let first = toInt64(firstOrd(e.conf, st.elementType))
      let count = toInt64(lengthOrd(e.conf, st.elementType))
      let big = e.bigSet(st) > 0
      let s = e.cVar(e.cType(st, n))
      let again = live(call[1])
      if not again: e.ln s & " = " & e.expr(call[1]) & ";"
      e.ln "for (" & e.forInit("Py_ssize_t", [(k, "0")]) & "; " & k & " < " & $count & "; " & k & "++) {"
      if again:
        inc e.fn.ind
        e.ln s & " = " & e.expr(call[1]) & ";"
        dec e.fn.ind
      e.ln "  if (!" & (if big: "__NTC_BSET_HAS(" & s & ".b, " & k & ")"
                        else: "((" & s & " >> " & k & ") & 1)") & ") continue;"
      e.ln "  " & e.hoist(e.decl(v.typ, name, n), e.castTo(v.typ, k & " + (" & $first & ")", n))
      e.body(n[2])
      e.ln "}"
      return
    if call[1].typ.skipTypes({tyGenericInst, tyAlias}).kind == tyTypeDesc and
        a.kind == tyEnum and not enumHasHoles(a):
      # (`for k in Kind`, over an enum's type: each of its values, from
      # its first to its last; Nim has none over one of holes)
      e.ln "for (" & e.forInit("Py_ssize_t", [(k, $firstOrd(e.conf, a))]) & "; " &
        k & " <= " & $lastOrd(e.conf, a) & "; " & k & "++) {"
      e.ln "  " & e.hoist(e.decl(v.typ, name, n), e.castTo(v.typ, k, n))
      e.body(n[2])
      e.ln "}"
      return
    if a.kind == tyObject and a.sym != nil and a.sym.name.s == "HSlice":
      # (a slice that is a value, `toSeq(1 .. 4)`'s: from its `a` to its `b`)
      let sl = e.cVar(e.cType(call[1].typ, n))
      e.ln sl & " = " & e.expr(call[1]) & ";"
      e.ln "for (" & e.forInit("Py_ssize_t", [(k, "(Py_ssize_t)" & sl & ".a")]) & "; " &
        k & " <= (Py_ssize_t)" & sl & ".b; " & k & "++) {"
      e.ln "  " & e.hoist(e.decl(v.typ, name, n), e.castTo(v.typ, k, n))
      e.body(n[2])
      e.ln "}"
      return
    let (lo, hi) = e.arrayBounds(call[1])
    if hi < lo - 1: e.fail(n, "a `for` over a `" & typeToString(a) & "` is not done yet")
    let len = hi - lo + 1
    let p = e.tmp
    let item = a.elementType
    e.ln "{"
    inc e.fn.ind
    e.ln e.hoist(e.itemPtr(item, p, n), e.arrayOf(call[1]))
    e.ln "for (" & e.forInit("Py_ssize_t", [(k, "0")]) & "; " & k & " < " & $len & "; " & k & "++) {"
    if v.typ.kind == tyVar or v.typ.kind == tyLent and not isLentSeq(v.typ):
      # (`lent T` or `var T`: the item itself, which Nim reads through `[]`;
      # a `lent` string or seq, a view of its items: see `isLentSeq`)
      e.ln "  " & e.hoist(e.itemPtr(item, name, n), "&" & p & "[" & k & "]")
      e.unpackInto(v, true, n)
    elif item.skipTypes({tyGenericInst, tyAlias}).kind == tyArray:
      e.ln "  " & e.hoist(e.decl(item, name, n), "")
      e.ln "  memcpy(" & name & ", " & p & "[" & k & "], sizeof(" & name & "));"
    else:
      e.ln "  " & e.hoist(e.decl(item, name, n), p & "[" & k & "]")
      e.unpackInto(v, false, n)
    e.body(n[2])
    e.ln "}"
    dec e.fn.ind
    e.ln "}"
    return
  of "pairs":
    if not (isCSeq(seqArg(call[1]).typ) and constItems(seqArg(call[1])) == nil) or
        v.typ.skipTypes(abstractInst + {tyAlias}).kind != tyTuple:
      e.fail(n, "a `for` of one variable over `pairs` of a `" &
        typeToString(call[1].typ) & "` is not done yet")
    e.seqLoop(call[1], nil, nil, n[2], n, pair = v)
    return
  of "range":
    if not fromPrelude(it): e.fail(n, "a `for` over `range` is not done yet")
    # Python's: up to `stop`, or down to it by a step below zero
    let (a, b) = if call.len == 2: ("0", e.expr(call[1]))
                 else: (e.expr(call[1]), e.expr(call[2]))
    let step = if call.len > 3: e.expr(call[3]) else: "1"
    let st = e.tmp
    e.ln "for (" & e.forInit("Py_ssize_t", [(k, "(Py_ssize_t)" & a),
      (stop, "(Py_ssize_t)" & b), (st, "(Py_ssize_t)" & step)]) & "; " &
      st & " > 0 ? " & k & " < " & stop & " : " & k & " > " & stop & "; " &
      k & " += " & st & ") {"
    e.ln "  " & e.hoist(e.decl(v.typ, name, n), e.castTo(v.typ, k, n))
  else: e.fail(n, "a `for` over `" & it.name.s & "` is not done yet")
  e.body(n[2])
  e.ln "}"

proc stmt0(e: var Emitter; n: PNode)

proc restore(e: var Emitter; h: Unwind) =
  ## The end of an `except` branch: the exception handled before it is
  ## again, and this one is let go.
  e.ln "PyErr_SetHandledException(" & h.old & "); Py_CLEAR(" & h.old &
    "); Py_CLEAR(" & h.exc & ");"

proc exitNone(e: var Emitter; exit: string; n: PNode) =
  ## A `with`'s end with no error: `__exit__(None, None, None)`.
  e.push
  discard e.objTmp("__ntc_exit_none(" & exit & ")", n)
  e.pop
  e.ln "Py_CLEAR(" & exit & ");"

proc leave(e: var Emitter; first: int; n: PNode) =
  ## Leaving the blocks from the `first` of `unwind` on, innermost first, as
  ## a `return`, `break` or `continue` does: an `except` branch's exception
  ## is let go, `finally` runs, and a `with` exits.
  let saved = e.fn.unwind
  let savedLabel = e.fn.errLabel
  for i in countdown(saved.high, first):
    let u = saved[i]
    e.fn.unwind = saved[0 ..< i]
    case u.kind
    of uHandler: e.restore(u)
    of uFinally:
      e.fn.errLabel = u.outer
      e.ln "{"
      e.body(u.body)
      e.ln "}"
    of uWith:
      e.fn.errLabel = u.outer
      e.exitNone(u.exit, n)
    of uCritical: e.ln "__ntc_cs_end(&" & u.exit & ");"
  e.fn.unwind = saved
  e.fn.errLabel = savedLabel

proc leaveLoop(e: var Emitter; n: PNode) =
  ## A `break` or `continue`: the statements inside its loop are left, with
  ## what they held, and the blocks.
  if e.fn.loopScopes.len > 0:
    for i in e.fn.loopScopes[^1] ..< e.fn.scopes.len:
      for t in e.fn.scopes[i]: e.ln "Py_CLEAR(" & t & ");"
  var first = e.fn.unwind.len
  while first > 0 and e.fn.unwind[first - 1].loops >= e.fn.loops: dec first
  e.leave(first, n)


proc isNimException(t: PType): bool =
  ## Whether `t` is one of Nim's exception types: an object of `Exception`.
  var t = t.skipTypes({tyGenericInst, tyAlias, tyRef, tyVar, tyLent})
  while t != nil and t.kind == tyObject:
    if t.sym != nil and t.sym.name.s == "Exception" and fromSystem(t.sym): return true
    t = t.baseClass
    if t != nil: t = t.skipTypes({tyGenericInst, tyAlias, tyRef})
  false

proc excClass(e: Emitter; t: PType; n: PNode): string =
  ## The Python class of one of Nim's exception types.
  let given = t
  var t = t.skipTypes({tyGenericInst, tyAlias, tyTypeDesc, tyRef})
  while t != nil:
    if t.sym != nil:
      let name = t.sym.name.s
      if name in pyExceptions: return "PyExc_" & name
      case name   # (Nim's defects: Python's, as the translator writes them)
      of "AssertionDefect": return "PyExc_AssertionError"
      of "IndexDefect": return "PyExc_IndexError"
      of "OverflowDefect": return "PyExc_OverflowError"
      of "DivByZeroDefect": return "PyExc_ZeroDivisionError"
      of "RangeDefect": return "PyExc_ValueError"
      of "NilAccessDefect": return "PyExc_AttributeError"
      of "ObjectConversionDefect": return "PyExc_TypeError"
      else: discard
      if name in ["CatchableError", "Defect"]: return "PyExc_Exception"
    t = t.baseClass
  e.fail(n, "no Python class for the exception `" & typeToString(given) & "`")

proc handling(e: var Emitter; exc: string; failL: string): Unwind =
  ## The start of code that handles the exception `exc` (an `except`
  ## branch, or `finally` after an error): it is the one being handled, so
  ## an error raised in it has it as its context. An error leaves for
  ## `failL`.
  result = Unwind(kind: uHandler, old: e.objVar, exc: exc, loops: e.fn.loops)
  e.ln result.old & " = PyErr_GetHandledException(); " &
    "PyErr_SetHandledException(" & exc & ");"
  e.fn.errLabel = failL
  e.fn.unwind.add result
  e.fn.touched.add @[]

proc handled(e: var Emitter; h: Unwind; failL, outer: string) =
  ## The end of `handling`'s code, which went on, and the place its errors
  ## go: what it held is let go, and the error goes on to `outer`.
  let held = e.fn.touched.pop()
  discard e.fn.unwind.pop()
  e.fn.errLabel = outer
  e.ln failL & ":;"
  for t in held.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  e.restore(h)
  e.ln e.goTo(outer)

proc stmtOf(e: var Emitter; n: PNode)

proc finallyStmt(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode) = nil) =
  ## `try`/`finally`: the `finally` code runs as the body ends, as an error
  ## leaves it (the error going on after), and as `return`, `break` or
  ## `continue` leave it (see `leave`).
  let fin = n[^1][0]
  var inner = n[0]
  if n.len > 2:
    # (`try`/`except`/`finally`: the `except` branches inside the `finally`)
    inner = copyNode(n)
    for i in 0 ..< n.len - 1: inner.add n[i]
  inc e.fn.tmps
  let k = $e.fn.tmps
  let (errL, failL, endL) = ("__ntc_Lfin" & k, "__ntc_Lfx" & k,
    "__ntc_Lfdone" & k)
  let outer = e.fn.errLabel
  e.fn.errLabel = errL
  e.fn.touched.add @[]
  e.fn.unwind.add Unwind(kind: uFinally, body: fin, outer: outer,
    loops: e.fn.loops)
  e.ln "{"
  inc e.fn.ind
  if each != nil: each(e, inner) else: e.stmtOf(inner)
  dec e.fn.ind
  e.ln "}"
  discard e.fn.unwind.pop()
  let touched = e.fn.touched.pop()
  e.fn.errLabel = outer
  e.ln "{"
  e.body(fin)
  e.ln "}"
  e.ln "goto " & endL & ";"
  e.ln errL & ":;"
  for t in touched.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  let exc = e.objVar
  e.ln exc & " = PyErr_GetRaisedException();"
  let h = e.handling(exc, failL)
  e.ln "{"
  e.body(fin)
  e.ln "}"
  e.ln "PyErr_SetHandledException(" & h.old & "); Py_CLEAR(" & h.old & ");"
  e.ln "PyErr_SetRaisedException(" & exc & "); " & exc & " = NULL; " & e.goTo(outer)
  e.handled(h, failL, outer)
  e.ln endL & ":;"

proc isCaughtAs(t: PType): bool =
  ## `PyCaughtAs[n]`: an `except` of classes of Python's (see `pyCaught`
  ## in prelude.nim), whose body starts with them.
  let s = if t == nil: nil else: t.skipTypes({tyTypeDesc, tyAlias})
  s != nil and s.kind == tyGenericInst and s.genericHead.sym != nil and
    s.genericHead.sym.name.s == "PyCaughtAs"

proc caughtClasses(body: PNode): seq[PNode] =
  ## The classes of `pyCatching`'s calls, which start an `except` body.
  case body.kind
  of nkStmtList, nkStmtListExpr:
    for x in body:
      let r = caughtClasses(x)
      if r.len == 0 and x.kind notin {nkStmtList, nkStmtListExpr, nkEmpty,
          nkCommentStmt}: break
      result.add r
  of nkCall, nkCommand:
    if preludeName(body) == "pyCatchClass": result.add body[1]
  else: discard

proc caughtClass(e: var Emitter; c: PNode): string =
  ## The class that `except` names, a type: a Python module's (`from py/m
  ## import C`), the module's own, or one of Nim's exception types.
  let t = c.typ.skipTypes({tyTypeDesc, tyAlias, tyGenericInst})
  let name = if t.sym != nil: t.sym.name.s else: ""
  if name in e.pyImports: return "__ntc_py_" & mangle(name)
  if name in e.localPyImports:
    let (module, cls) = e.localPyImports[name]
    let m = e.objTmp("__ntc_import_mod(" & e.konst('n', module) & ")", c)
    return e.objTmp("__ntc_import_from(" & m & ", " & e.konst('n', cls) & ")", c)
  let pc = e.pyClassOf(t)
  if pc != nil: return pc.tyVar
  e.excClass(c.typ, c)

proc tryStmt(e: var Emitter; n: PNode; each: proc (e: var Emitter; b: PNode) = nil) =
  ## `try`/`except`, as Python's: an error in the body goes to the branches,
  ## which match the exception's class; one that none takes goes on.
  if n[^1].kind == nkFinally:
    e.finallyStmt(n)
    return
  inc e.fn.tmps
  let k = $e.fn.tmps
  let (excL, endL) = ("__ntc_Lexc" & k, "__ntc_Ldone" & k)
  let exc = e.objVar
  let outer = e.fn.errLabel
  e.fn.errLabel = excL
  e.fn.touched.add @[]
  e.ln "{"
  if each != nil: each(e, n[0]) else: e.body(n[0])
  e.ln "}"
  let touched = e.fn.touched.pop()
  e.fn.errLabel = outer
  e.ln "goto " & endL & ";"
  e.ln excL & ":;"
  # (what the body held when it failed)
  for t in touched.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  e.ln exc & " = PyErr_GetRaisedException();"
  # (each branch's test, first: a class of Python's, as `pyCatching` gives
  # it, may take statements to read)
  var tests: seq[seq[string]]
  for i in 1 ..< n.len:
    let b = n[i]
    if b.kind != nkExceptBranch: e.fail(b, "no C yet for " & $b.kind)
    var conds: seq[string]
    for j in 0 ..< b.len - 1:
      var t = b[j]
      if t.kind == nkInfix: t = t[1]   # `except E as name`
      if isCaughtAs(t.typ):
        for c in caughtClasses(b[^1]):
          conds.add "PyErr_GivenExceptionMatches(" & exc & ", " &
            (if c.kind == nkType or c.typ != nil and c.typ.kind == tyTypeDesc:
               e.caughtClass(c) else: e.obj(c)) & ")"
      else:
        conds.add "PyErr_GivenExceptionMatches(" & exc & ", " &
          e.excClass(t.typ, t) & ")"
    tests.add conds
  for i in 1 ..< n.len:
    let b = n[i]
    let conds = tests[i - 1]
    var asVar: PSym = nil
    for j in 0 ..< b.len - 1:
      if b[j].kind == nkInfix: asVar = b[j][2].sym
    e.ln (if i == 1: "if (" else: "else if (") &
      (if conds.len == 0: "1" else: conds.join(" || ")) & ") {"
    inc e.fn.ind
    let failL = "__ntc_Lhx" & k & "_" & $i
    let h = e.handling(exc, failL)
    if asVar != nil:
      let name = e.localName(asVar)
      if name notin e.fn.objVars:
        e.fn.decls.add "PyObject *" & name & " = NULL;"
        e.fn.objVars.add name
      e.setObj(name, exc)
    if each != nil: each(e, b[^1]) else: e.stmt(b[^1])
    e.restore(h)
    e.ln "goto " & endL & ";"
    e.handled(h, failL, outer)
    dec e.fn.ind
    e.ln "}"
  e.ln "PyErr_SetRaisedException(" & exc & "); " & exc & " = NULL; " & e.goTo(outer)
  e.ln endL & ":;"

proc raiseStmt(e: var Emitter; n: PNode) =
  ## `raise`: of a class called (`ValueError("...")`), of an exception or a
  ## class, `from` a cause; bare, the exception being handled again.
  if n[0].kind == nkEmpty:
    e.ln "__ntc_reraise(); " & e.failGoto(n)
    return
  var x = unwrapArg(n[0])
  var cause = "NULL"
  if preludeName(x) == "pyFrom":
    cause = e.obj(x[2])
    x = unwrapArg(x[1])
  if x.kind in nkCallKinds and x[0].kind == nkSym and isNewOSError(x[0].sym) and x.len == 3:
    # (`raise newOSError(code, info)`, Nim's: Python's `OSError` of the
    # code and Nim's message for it, `osErrorMsg`'s and `info`)
    let code = e.cVar("int")
    e.ln code & " = (int)(" & e.expr(x[1]) & ");"
    let msg = e.expr(newTreeIT(nkCall, x.info, osErrorMsgOf(x[0].sym).typ.returnType,
      newSymNode(osErrorMsgOf(x[0].sym), x.info), x[1]))
    e.ln "__ntc_raise_oserror(" & code & ", " & msg & ", " & e.expr(x[2]) & "); " &
      e.failGoto(n)
    return
  proc raiseNew(e: var Emitter; cls: string; vals: seq[string]) =
    # (`raise cls(vals)`: one call that makes the instance and raises it)
    if vals.len == 0:
      e.ln "__ntc_raise_new(" & cls & ", NULL, 0, " & cause & "); " & e.failGoto(n)
    else:
      inc e.fn.tmps
      let v = "__ntc_va" & $e.fn.tmps
      e.ln "{ PyObject *" & v & "[] = {" & vals.join(", ") & "};"
      e.ln "  __ntc_raise_new(" & cls & ", " & v & ", " & $vals.len & ", " & cause & "); }"
      e.ln e.failGoto(n)
  case preludeName(x)
  of "pyNew":
    let cls = e.excClass(x[1].typ, x[1])
    var vals: seq[string]
    for a in bracketItems(x[2]): vals.add e.pyValue(a)
    e.raiseNew(cls, vals)
    return
  of "pyThrown": discard
  else:
    var c = x
    while c.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv} and c.len == 2 or
        c.kind == nkStmtListExpr and c.len == 2 and c[0].kind == nkEmpty:
      c = c[^1]
    if c.kind == nkObjConstr and e.classOfType(c.typ) == nil and
        e.pyClassOf(c.typ) == nil:
      # (`newException(ValueError, msg)`, Nim's: Python's `ValueError(msg)`)
      let cls = e.excClass(c.typ, c)
      var vals: seq[string]
      for i in 1 ..< c.len:
        if c[i].kind == nkExprColonExpr and c[i][0].kind == nkSym and
            c[i][0].sym.name.s == "msg":
          vals.add e.obj(c[i][1])
      e.raiseNew(cls, vals)
      return
  let inst = if preludeName(x) == "pyThrown": e.obj(x[1]) else: e.obj(x)
  e.ln "__ntc_raise(" & inst & ", " & cause & "); " & e.failGoto(n)

proc withStmt(e: var Emitter; mgr: PNode; name: PSym; body: seq[PNode];
              n: PNode) =
  ## `with mgr as name:`, as Python's: its `__exit__`, taken first, is
  ## called as the body ends, with the error that left it (which it may
  ## swallow), and as `return`, `break` or `continue` leave it.
  inc e.fn.tmps
  let k = $e.fn.tmps
  let (errL, endL) = ("__ntc_Lw" & k, "__ntc_Lwdone" & k)
  let exit = e.objVar
  e.push
  let m = e.obj(mgr)
  e.ln "__NTC_SET(" & exit & ", PyObject_GetAttr(" & m & ", " &
    e.konst('n', "__exit__") & "));"
  e.chk("!" & exit, n)
  inc e.fn.tmps
  let v = "__ntc_va" & $e.fn.tmps
  e.ln "{ PyObject *" & v & "[] = {" & m & "};"
  inc e.fn.ind
  let entered = e.objTmp("PyObject_VectorcallMethod(" &
    e.konst('n', "__enter__") & ", " & v & ", 1, NULL)", n)
  dec e.fn.ind
  e.ln "}"
  if name != nil:
    let local = e.localName(name)
    if local notin e.fn.objVars:
      e.fn.decls.add "PyObject *" & local & " = NULL;"
      e.fn.objVars.add local
    e.setObj(local, entered)
  e.pop
  let outer = e.fn.errLabel
  e.fn.errLabel = errL
  e.fn.touched.add @[]
  e.fn.unwind.add Unwind(kind: uWith, exit: exit, outer: outer,
    loops: e.fn.loops)
  e.ln "{"
  inc e.fn.ind
  for b in body: e.stmt(b)
  dec e.fn.ind
  e.ln "}"
  discard e.fn.unwind.pop()
  let touched = e.fn.touched.pop()
  e.fn.errLabel = outer
  e.exitNone(exit, n)
  e.ln "goto " & endL & ";"
  e.ln errL & ":;"
  for t in touched.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  let exc = e.objVar
  let old = e.objVar
  e.ln exc & " = PyErr_GetRaisedException();"
  e.ln old & " = PyErr_GetHandledException(); PyErr_SetHandledException(" &
    exc & ");"
  # (whether `__exit__` swallowed it: a local of one line, which goes with
  # the rest when nothing in the body can fail and `pruneDead` drops it)
  e.ln "{ PyObject *__r = __ntc_exit_exc(" & exit & ", " & exc &
    "); int __s = __r ? PyObject_IsTrue(__r) : -1; Py_XDECREF(__r); " &
    "PyErr_SetHandledException(" & old & "); Py_CLEAR(" & old &
    "); Py_CLEAR(" & exit & "); " &
    "if (__s < 0) { Py_CLEAR(" & exc & "); " & e.goTo(outer) & " } " &
    "if (__s) { Py_CLEAR(" & exc & "); goto " & endL & "; } }"
  e.ln "PyErr_SetRaisedException(" & exc & "); " & exc & " = NULL; " & e.goTo(outer)
  e.ln endL & ":;"

proc criticalSection(e: var Emitter; held: PNode; body: seq[PNode]; n: PNode) =
  ## `with cython.critical_section(x):` the body, with `x`'s lock held
  ## (released as it ends, or as an error or `return` leaves it).
  inc e.fn.tmps
  let k = $e.fn.tmps
  let (errL, endL) = ("__ntc_Lcs" & k, "__ntc_Lcsdone" & k)
  let cs = "__ntc_cs" & k
  e.fn.decls.add "__ntc_cs " & cs & ";"
  let o = e.objVar
  e.push
  e.setObj(o, e.obj(held))
  e.pop
  e.ln "__ntc_cs_begin(&" & cs & ", " & o & ");"
  let outer = e.fn.errLabel
  e.fn.errLabel = errL
  e.fn.touched.add @[]
  e.fn.unwind.add Unwind(kind: uCritical, exit: cs, outer: outer, loops: e.fn.loops)
  e.ln "{"
  inc e.fn.ind
  for b in body: e.stmt(b)
  dec e.fn.ind
  e.ln "}"
  discard e.fn.unwind.pop()
  let touched = e.fn.touched.pop()
  e.fn.errLabel = outer
  e.ln "__ntc_cs_end(&" & cs & "); Py_CLEAR(" & o & ");"
  e.ln "goto " & endL & ";"
  e.ln errL & ":;"
  for t in touched.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  e.ln "__ntc_cs_end(&" & cs & "); Py_CLEAR(" & o & "); " & e.goTo(outer)
  e.ln endL & ":;"

proc entered(n: PNode): (PNode, PSym) =
  ## `pyEnter(mgr)`, or `var name = pyEnter(mgr)`: the start of a `with`
  ## (see `with` in prelude.nim), its manager and name.
  if preludeName(n) == "pyEnter": return (n[1], nil)
  if n.kind in {nkVarSection, nkLetSection} and n.len == 1 and
      n[0].kind == nkIdentDefs and n[0].len == 3 and n[0][0].kind == nkSym and
      preludeName(n[0][2]) == "pyEnter":
    return (n[0][2][1], n[0][0].sym)
  (nil, nil)

proc gilSaved(n: PNode): PSym =
  ## `let state = pySaveThread()` or `pyGilEnsure()`, as `releaseGil` and
  ## `acquireGil` start (see prelude.nim): the state, or nil.
  if n.kind == nkLetSection and n.len == 1 and n[0].kind == nkIdentDefs and
      n[0][0].kind == nkSym and preludeName(n[0][2]) in ["pySaveThread", "pyGilEnsure"]:
    return n[0][0].sym
  nil

proc unboxedReturn(n: PNode): PNode =
  ## Of `return x` in a function of an object, `x` a C value that becomes
  ## one: `x` (or nil). Without the GIL it is boxed after the GIL's taken.
  if n.kind != nkReturnStmt or n[0].kind notin {nkAsgn, nkFastAsgn}: return nil
  let v = n[0][1]
  if v.typ == nil or not isPy(v.typ): return nil
  var x = v
  if x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and x.len == 2: x = x[1]
  elif x.kind in nkCallKinds and x.len == 2 and x[0].kind == nkSym and
      x[0].sym.kind == skConverter: x = x[1]
  if x == v or x.typ == nil or isPy(x.typ): return nil
  x

proc isLiteral(n: PNode): bool =
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and n.len == 2: n = n[1]
  n.kind in nkLiterals

proc withPython(n: PNode; released = false): PNode =
  ## Code of `n` that works with Python outside an `acquireGil:` of it, as
  ## code without the GIL may not (as Cython says of it): the first, or nil.
  ## `released`, of `releaseGil:`'s body: there a `raise`, and a `return`
  ## of a C value as an object, take the GIL first (see `gilRaise`).
  if n == nil: return nil
  if released:
    if n.kind == nkRaiseStmt: return nil
    let x = unboxedReturn(n)
    if x != nil: return withPython(x, released)
  if isLiteral(n) or preludeName(n) == "pyCast": return nil   # (C's, or no reference)
  case n.kind
  of nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkTemplateDef,
     nkMacroDef, nkConverterDef, nkType, nkTypeSection, nkPragma: return nil
  of nkStmtList, nkStmtListExpr:
    var i = 0
    while i < n.len:
      let state = gilSaved(n[i])
      if state != nil and preludeName(n[i][0][2]) == "pyGilEnsure":
        # (the GIL taken: what is up to its release, Python's)
        inc i
        while i < n.len and not (preludeName(n[i]) == "pyGilRelease" and
            n[i][1].kind == nkSym and n[i][1].sym.id == state.id):
          inc i
        inc i
        continue
      let r = withPython(n[i], released)
      if r != nil: return r
      inc i
    return nil
  else: discard
  # (an object made, or converted to, or one stored; not a name, or the
  # object of a C field read, `self.raw`, as Cython allows)
  if n.kind in nkCallKinds + {nkHiddenStdConv, nkHiddenSubConv, nkConv,
      nkObjConstr, nkBracket, nkCurly, nkTupleConstr, nkStrLit .. nkTripleStrLit} and
      n.typ != nil and isPy(n.typ):
    return n
  if n.kind in {nkAsgn, nkFastAsgn, nkSinkAsgn} and n[0].typ != nil and isPy(n[0].typ):
    return n
  if n.kind in {nkIdentDefs, nkVarTuple} and n.len >= 3 and n[^1].kind != nkEmpty and
      n[0].kind == nkSym and isPy(n[0].sym.typ):
    return n
  if n.kind in {nkRaiseStmt, nkTryStmt}: return n
  for i in 0 ..< n.safeLen:
    let r = withPython(n[i], released)
    if r != nil: return r

proc gilRegion(e: var Emitter; save: PNode; body: seq[PNode]; restore: PNode) =
  ## The body of `releaseGil:` or `acquireGil:`, between its `save` and
  ## `restore`: the GIL given back, or taken again, as it ends, as an error
  ## leaves it (the error, the thread's own, goes on), and as `return`,
  ## `break` or `continue` do (see `leave`). Its statements are the
  ## enclosing block's, as Cython's `with nogil:` makes none of its own.
  let released = preludeName(restore) == "pyRestoreThread"
  if released:
    for b in body:
      let p = withPython(b, released = true)
      if p != nil: e.fail(p, "Python's object, or error, without the GIL (in " &
        "`releaseGil:`, and not in `acquireGil:`)")
  e.stmt(save)
  inc e.fn.tmps
  let k = $e.fn.tmps
  let (errL, endL, heldL) = ("__ntc_Lgil" & k, "__ntc_Lgildone" & k,
    "__ntc_Lgilheld" & k)
  let outer = e.fn.errLabel
  e.fn.errLabel = errL
  e.fn.touched.add @[]
  e.fn.unwind.add Unwind(kind: uFinally, body: restore, outer: outer,
    loops: e.fn.loops, exit: if released: heldL else: "")
  for b in body: e.stmt(b)
  discard e.fn.unwind.pop()
  let touched = e.fn.touched.pop()
  e.fn.errLabel = outer
  e.stmt(restore)
  if not e.fn.full: return   # (nothing in it can fail)
  e.ln "goto " & endL & ";"
  e.ln errL & ":;"
  # (what was held let go with the GIL held: after it is taken again, or
  # before it is given back)
  if released:
    e.stmt(restore)
    e.ln heldL & ":;"   # (a `raise`'s, the GIL taken before it)
  for t in touched.deduplicate: e.ln "Py_CLEAR(" & t & ");"
  if not released: e.stmt(restore)
  e.ln e.goTo(outer)
  e.ln endL & ":;"

proc releasedGil(e: Emitter): int =
  ## The innermost of `unwind`, if it is `releaseGil:`'s (the GIL given
  ## back, and not taken again inside), or -1.
  if e.fn.unwind.len > 0 and e.fn.unwind[^1].kind == uFinally and
      preludeName(e.fn.unwind[^1].body) == "pyRestoreThread":
    return e.fn.unwind.high
  -1

proc stmtList(e: var Emitter; n: PNode) =
  ## Statements in turn; those between a `with`'s `pyEnter` and its
  ## `pyWithEnd` (or the end) are its body, and those between the GIL's
  ## state saved and restored are `releaseGil`'s or `acquireGil`'s.
  var i = 0
  while i < n.len:
    let state = gilSaved(n[i])
    if state != nil:
      var j = i + 1
      while j < n.len and not (preludeName(n[j]) in ["pyRestoreThread", "pyGilRelease"] and
          n[j][1].kind == nkSym and n[j][1].sym.id == state.id):
        inc j
      if j == n.len: e.fail(n[i], "the GIL's state saved, and not restored")
      e.gilRegion(n[i], n.sons[i + 1 ..< j], n[j])
      i = j + 1
      continue
    let (mgr, name) = entered(n[i])
    if n[i].kind == nkLetSection and n[i].len == 1 and n[i][0].kind == nkIdentDefs and
        n[i][0][0].kind == nkSym and preludeName(n[i][0][2]) == "pyCriticalSection":
      # (`with cython.critical_section(x)`'s manager: the lock, which the
      # `with` takes; see `criticalSection`)
      e.critical[n[i][0][0].sym.id] = n[i][0][2][1]
      inc i
      continue
    if n[i].kind == nkDefer:
      # (`defer: x`: the rest, and `x` as it ends, however: Nim's
      # `try: rest finally: x`)
      let rest = newNodeI(nkStmtList, n[i].info)
      for j in i + 1 ..< n.len: rest.add n[j]
      e.stmt(newTree(nkTryStmt, rest, newTree(nkFinally, n[i][0])))
      return
    if mgr == nil:
      e.stmt(n[i])
      inc i
      continue
    var j = i + 1
    while j < n.len and not (preludeName(n[j]) == "pyWithEnd" and
        n[j][1].kind == nkSym and mgr.kind == nkSym and
        n[j][1].sym.id == mgr.sym.id):
      inc j
    # (none: the body leaves, and goes on to the end, unreachable after it)
    if mgr.kind == nkSym and mgr.sym.id in e.critical:
      e.criticalSection(e.critical[mgr.sym.id], n.sons[i + 1 ..< j], n[i])
    else: e.withStmt(mgr, name, n.sons[i + 1 ..< j], n[i])
    i = j + 1

proc stmtOf(e: var Emitter; n: PNode) = e.stmt(n)

proc yieldFrom(e: var Emitter; n: PNode) =
  ## `yield from source`, in a generator: each item of the source given in
  ## turn. (An exception thrown in, or `close`, is the generator's own: the
  ## source is let go with its frame.)
  if not e.fn.gen: e.fail(n, "a `yieldFrom` outside a generator")
  let iter = e.objVar
  e.push
  e.ln "__NTC_SET(" & iter & ", PyObject_GetIter(" & e.obj(n[1]) & "));"
  e.pop
  e.chk("!" & iter, n)
  e.ln "for (;;) {"
  inc e.fn.ind
  e.ln "__ntc_y = PyIter_Next(" & iter & ");"
  e.ln "if (!__ntc_y) {"
  e.chk("PyErr_Occurred()", n)
  e.ln "  break;"
  e.ln "}"
  inc e.fn.resumes
  let k = e.fn.resumes
  e.ln "__ntc_F->__ntc_state = " & $k & "; return __ntc_y;"
  e.ln "__ntc_R" & $k & ":;"
  e.chk("!__ntc_sent", n)
  dec e.fn.ind
  e.ln "}"
  e.ln "Py_CLEAR(" & iter & ");"

proc stmt(e: var Emitter; n: PNode) =
  ## A statement, whose temporaries are given back as it ends.
  if n.kind in {nkStmtList, nkStmtListExpr}:
    e.stmtList(n)
    return
  if preludeName(n) == "pyCatchClass": return   # (read by `tryStmt`)
  let outer = e.fn.stmtLine
  if toFullPath(e.conf, n.info.fileIndex) in e.lines: e.fn.stmtLine = e.srcLine(n.info)
  e.push
  e.stmt0(n)
  e.pop
  e.fn.stmtLine = outer

proc stmt0(e: var Emitter; n: PNode) =
  case n.kind
  of nkStmtList, nkStmtListExpr: e.stmtList(n)
  of nkEmpty, nkCommentStmt, nkPragma, nkTypeSection, nkProcDef, nkFuncDef,
     nkTemplateDef, nkMacroDef, nkIteratorDef, nkConverterDef, nkConstSection,
     nkBindStmt, nkMixinStmt: discard
  of nkNilLit, nkCharLit .. nkFloat64Lit, nkStrLit .. nkTripleStrLit:
    # (a method's body that is its value: `method m(self: C): pointer = nil`)
    if e.fn.resultSym != nil and not e.fn.ret.isVoid:
      let r = e.localName(e.fn.resultSym)
      if isPy(e.fn.ret):
        e.setObj(r, if n.kind == nkNilLit: "Py_NewRef(__ntc_none)" else: e.obj(n))
      else: e.ln r & " = " & (if n.kind == nkNilLit: "NULL" else: e.expr(n)) & ";"
  of nkLetSection, nkVarSection:
    for d in n:
      if d.kind == nkCommentStmt: continue
      if d.kind == nkVarTuple and preludeName(d[^1]) == "pyUnpack":
        # `let (a, b) = obj`: Python's unpacking, of exactly as many items
        let k = d.len - 2
        inc e.fn.tmps
        let u = "__ntc_u" & $e.fn.tmps
        e.ln "{ PyObject *" & u & "[" & $k & "];"
        inc e.fn.ind
        e.push
        e.chk("__ntc_unpack(" & e.obj(d[^1][1]) & ", " & $k & ", " & u & ") < 0", d)
        e.pop
        for i in 0 ..< k:
          if d[i].kind != nkSym: e.fail(d, "a tuple's item into no symbol")
          let v = d[i].sym
          if v.name.s == "_" or v.name.s.startsWith("_ "):
            e.ln "Py_DECREF(" & u & "[" & $i & "]);"
          elif isPy(v.typ):
            e.ln "__NTC_SET(" & e.ownedLocal(v) & ", " & u & "[" & $i & "]);"
          elif e.ownsItems(v.typ):
            e.tupleLocal(e.localName(v), v.typ, d)
            e.ln "{ int __r = 0; " & e.unboxTuple(v.typ, u & "[" & $i & "]", e.localName(v),
              "__r = -1", d) & " Py_DECREF(" & u & "[" & $i & "]); if (__r < 0) " &
              e.failGoto(d) & " }"
          else:
            e.ln e.hoist(e.decl(v.typ, e.localName(v), d), "")
            e.ln "{ int __r = 0; " & e.unbox(v.typ, u & "[" & $i & "]", e.localName(v),
              "__r = -1", d) & " Py_DECREF(" & u & "[" & $i & "]); if (__r < 0) " &
              e.failGoto(d) & " }"
        for i in 0 ..< k:
          let v = d[i].sym
          if isPy(v.typ) and not (v.name.s == "_" or v.name.s.startsWith("_ ")):
            e.checked(e.localName(v), v.typ, d)
        dec e.fn.ind
        e.ln "}"
        continue
      if d.kind == nkVarTuple:
        # `let (a, b) = value`: each from its item of the value
        let t = e.tmp
        e.ln e.hoist(e.decl(d[^1].typ, t, d), e.expr(d[^1]))
        for i in 0 ..< d.len - 2:
          if d[i].kind != nkSym: e.fail(d, "a tuple's item into no symbol")
          let v = d[i].sym
          if v.name.s == "_": continue
          if isPy(v.typ):
            # (the value's item, lent: the variable's own reference)
            e.ln "__NTC_SET(" & e.ownedLocal(v) & ", Py_XNewRef(" & t & ".f" & $i & "));"
          elif e.ownsItems(v.typ):
            e.tupleLocal(e.localName(v), v.typ, d)
            e.copyTuple(e.localName(v), t & ".f" & $i, v.typ, d)
          else: e.ln e.hoist(e.decl(v.typ, e.localName(v), d), t & ".f" & $i)
        continue
      if d.kind != nkIdentDefs or d.len != 3:
        e.fail(d, "unpacking in a declaration is not done yet")
      var target = d[0]
      if target.kind == nkPragmaExpr: target = target[0]
      if target.kind != nkSym: e.fail(d, "a declaration of no symbol")
      e.declareLocal(target.sym, d[2], d)
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    if e.fn.sym != nil and e.fn.sym.id in unlented and n[0].kind == nkSym and
        n[0].sym.kind == skResult and n[1].kind in {nkHiddenAddr, nkAddr} and n[1].len == 1:
      n[1] = n[1][0]   # (its `lent T` is given as a `T`: see `unlent`)
      if n[0].typ != nil and n[0].typ.kind == tyLent:
        # (and a `T` of its own: a copy of the strings an object holds)
        n[0] = copyNode(n[0])
        n[0].typ = n[0].typ.elementType
    # (`a[f()] = g()`: the index first, as Nim's order is; C's is the
    # compiler's)
    var chain: seq[PNode]
    var x = n[0]
    while x.kind in {nkBracketExpr, nkHiddenDeref, nkCheckedFieldExpr, nkDotExpr} and x.len > 0:
      if x.kind == nkBracketExpr: chain.add x
      x = x[0]
    var keys: seq[pointer]
    if hasCall(n[1]):
      for i in countdown(chain.high, 0):
        for k in 1 ..< chain[i].len:
          let ix = chain[i][k]
          let t = if ix.typ != nil: ix.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}) else: nil
          if hasCall(ix) and t != nil and t.kind in {tyBool, tyChar, tyEnum, tyInt .. tyUInt64}:
            let v = e.cVar(e.cType(ix.typ, ix))
            e.ln v & " = " & e.expr(ix) & ";"
            e.fn.held[cast[pointer](ix)] = v
            keys.add cast[pointer](ix)
    e.assign(n[0], n[1])
    for k in keys: e.fn.held.del k
  of nkYieldStmt:
    if e.fn.inl.len > 0:
      e.inlineYield(n)
      return
    # (a generator's: its value given, and its body left, to go on here)
    if not e.fn.gen: e.fail(n, "a `yield` outside a class's `items`")
    inc e.fn.resumes
    let k = e.fn.resumes
    e.push
    e.ln "__ntc_y = Py_NewRef(" & e.obj(n[0]) & ");"
    e.pop
    e.ln "__ntc_F->__ntc_state = " & $k & "; return __ntc_y;"
    e.ln "__ntc_R" & $k & ":;"
    e.chk("!__ntc_sent", n)   # (an exception thrown in)
  of nkReturnStmt:
    if e.fn.inl.len > 0:
      # (an inlined iterator's: its loop's end)
      let b = e.fn.blocks[e.fn.inl[^1].blockAt]
      for i in b.scopes ..< e.fn.scopes.len:
        for t in e.fn.scopes[i]: e.ln "Py_CLEAR(" & t & ");"
      e.leave(b.unwind, n)
      e.fn.blocks[e.fn.inl[^1].blockAt].used = true
      e.ln "goto " & b.label & ";"
      return
    let x = unboxedReturn(n)
    if x != nil and e.releasedGil >= 0:
      # (in `releaseGil:`, the value made an object after the GIL's taken)
      let t = e.cVar(e.cType(x.typ, x))
      e.ln t & " = " & e.expr(x) & ";"
      e.leave(0, n)
      let r = e.localName(e.fn.resultSym)
      let o = e.objVar
      e.ln o & " = " & e.box(x.typ, t, x) & ";"
      e.ln "if (__ntc_unlikely(!" & o & ")) { __ntc_ln = " & $e.srcLine(n.info) &
        "; " & e.goTo("__ntc_Lerr") & " }"
      e.ln "__NTC_SET(" & r & ", " & o & "); " & o & " = NULL;"
      e.ln e.goTo("__ntc_Lend")
      return
    if n[0].kind != nkEmpty:
      if n[0].kind in {nkAsgn, nkFastAsgn, nkSinkAsgn}: e.stmt(n[0])
      else: e.assignInto(e.localName(e.fn.resultSym), e.fn.ret, n[0])
    e.leave(0, n)   # (in a function that cannot fail, only the GIL's)
    if e.fn.full:
      e.ln e.goTo("__ntc_Lend")
    else:
      e.ln(if e.fn.ret.isVoid: "return;"
           else: "return " & e.retExpr(e.fn.ret, e.localName(e.fn.resultSym), n) & ";")
  of nkIfStmt, nkCaseStmt, nkIfExpr:
    e.branches(n, proc (e: var Emitter; b: PNode) = e.stmt(b))
  of nkPragmaBlock: e.stmt(n[1])   # (`{.cast(raises: []).}:`: its body)
  of nkWhenStmt:
    # (`when nimvm:`, which Nim leaves to the code it makes: run, not at
    # compile time, its `else`)
    let b = nimvmElse(n)
    if b != nil: e.stmt(b)
    else: e.fail(n, "a `when` that Nim left is not done yet")
  of nkForStmt:
    inc e.fn.loops
    e.fn.loopScopes.add e.fn.scopes.len
    e.forStmt(n)
    dec e.fn.loops
    discard e.fn.loopScopes.pop()
  of nkWhileStmt:
    let (lines, c) = e.capture(proc (e: var Emitter): string = e.condValue(n[0]))
    inc e.fn.loops
    e.fn.loopScopes.add e.fn.scopes.len
    if lines.len == 0:
      e.ln "while (" & c & ") {"
    else:
      # (a condition that takes statements: worked out each time round)
      e.ln "for (;;) {"
      for l in lines: e.fn.lines.add "  " & l
      e.ln "  if (!(" & c & ")) break;"
    e.body(n[1])
    e.ln "}"
    dec e.fn.loops
    discard e.fn.loopScopes.pop()
  of nkBlockStmt:
    e.fn.blocks.add BlockAt(id: (if n[0].kind == nkSym: n[0].sym.id else: 0),
      label: "__ntc_Lb" & e.tmp[6 .. ^1], scopes: e.fn.scopes.len,
      unwind: e.fn.unwind.len, loops: e.fn.loops)
    e.ln "{"
    e.body(n[1])
    e.ln "}"
    let b = e.fn.blocks.pop()
    if b.used: e.ln b.label & ":;"
  of nkBreakStmt:
    # (a `break` leaves the innermost loop or block, or the block it names)
    var at = -1
    for i in countdown(e.fn.blocks.high, 0):
      if n[0].kind == nkSym and e.fn.blocks[i].id == n[0].sym.id or
          n[0].kind == nkEmpty and e.fn.blocks[i].loops == e.fn.loops:
        at = i
        break
      if n[0].kind == nkEmpty: break
    if at >= 0:
      let b = e.fn.blocks[at]
      for i in b.scopes ..< e.fn.scopes.len:
        for t in e.fn.scopes[i]: e.ln "Py_CLEAR(" & t & ");"
      e.leave(b.unwind, n)
      e.fn.blocks[at].used = true
      e.ln "goto " & b.label & ";"
    else:
      if n[0].kind != nkEmpty: e.fail(n, "a `break` out of a block nimext did not see")
      e.leaveLoop(n)
      e.ln "break;"
  of nkContinueStmt:
    # (of an inlined iterator's `for`: to its body's end)
    for i in countdown(e.fn.blocks.high, 0):
      let b = e.fn.blocks[i]
      if b.loops < e.fn.loops: break
      if b.loops == e.fn.loops and b.cont.len > 0:
        for j in b.contScopes ..< e.fn.scopes.len:
          for t in e.fn.scopes[j]: e.ln "Py_CLEAR(" & t & ");"
        e.leave(b.contUnwind, n)
        e.fn.blocks[i].contUsed = true
        e.ln "goto " & b.cont & ";"
        return
    e.leaveLoop(n)
    e.ln "continue;"
  of nkTryStmt: e.tryStmt(n)
  of nkRaiseStmt:
    var x = n[0]
    while x.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv}: x = x[1]
    if e.fn.gen and x.kind == nkObjConstr and x.typ != nil and
        typeToString(x.typ.skipTypes(abstractInst)).contains("StopIteration"):
      # (a generator's bare `return`, as the checker writes it: its end)
      e.leave(0, n)
      e.ln e.goTo("__ntc_Lend")
    else:
      let g = e.releasedGil
      if g < 0: e.raiseStmt(n)
      else:
        # (in `releaseGil:`, as Cython's `raise` in `with nogil:`: the GIL
        # taken, and the error goes on past the block's own giving back)
        let u = e.fn.unwind[g]
        let saved = e.fn.errLabel
        e.fn.errLabel = u.exit
        e.stmt(u.body)
        e.raiseStmt(n)
        e.fn.errLabel = saved
  of nkDiscardStmt:
    var x = n[0]
    while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and x.len == 2: x = x[1]
    # (a constant does nothing: the checker's `discard nimextSole`, before
    # a body of one expression, and a string that stands for a comment)
    if x.kind in {nkCharLit .. nkNilLit} or x.kind == nkSym and x.sym.kind == skConst:
      discard
    elif n[0].kind != nkEmpty:
      let c = e.expr(n[0])
      if not isPy(n[0].typ) and not c.startsWith("__ntc_c"): e.ln "(void)" & c & ";"
  of nkCallKinds:
    if n[0].kind == nkSym and (n[0].sym.magic in {mInc, mDec} or
        n[0].sym.name.s in ["+=", "-=", "*=", "/="] and fromSystem(n[0].sym)) and
        e.pyField(n[1])[1] != nil:
      # (an attribute's: read, worked out, and set)
      let (o, f) = e.pyField(n[1])
      let op = case n[0].sym.magic
               of mInc: "+"
               of mDec: "-"
               else: n[0].sym.name.s[0 .. 0]
      let v = "(" & e.expr(if n[1].kind == nkHiddenAddr: n[1][0] else: n[1]) &
        " " & op & " " &
        (if n.len > 2: e.expr(n[2]) else: "1") & ")"
      e.setAttr(o, f, e.objTmp(e.box(f.typ, v, n), n), n)
    elif n[0].kind == nkSym and n[0].sym.magic in {mInc, mDec}:
      let op = if n[0].sym.magic == mInc: " += " else: " -= "
      e.ln e.expr(n[1]) & op & (if n.len > 2: e.expr(n[2]) else: "1") & ";"
    elif n[0].kind == nkSym and n[0].sym.name.s in ["+=", "-=", "*=", "/="] and
        n.len == 3 and fromSystem(n[0].sym) and
        (kindOf(n[1].typ.skipTypes({tyVar})) == kFloat or
         kindOf(n[1].typ.skipTypes({tyVar})) == kInt and n[0].sym.name.s == "*="):
      # (system's of floats, and an integer's `*=`, which are no magic)
      var dst = n[1]
      if dst.kind == nkHiddenAddr: dst = dst[0]
      elif dst.typ != nil and dst.typ.kind == tyVar:
        # (a `var` variable itself, `mitems`' `x`: what it points at)
        dst = newTreeIT(nkHiddenDeref, dst.info, dst.typ.elementType, dst)
      if n[2].kind == nkHiddenCallConv and n[2].len == 2 and isPy(n[2][1].typ):
        # (of an object Nim converts: Python's, as the translator's)
        let f = case n[0].sym.name.s
                of "+=": "PyNumber_Add"
                of "-=": "PyNumber_Subtract"
                of "*=": "PyNumber_Multiply"
                else: "PyNumber_TrueDivide"
        let d = e.expr(dst)
        let r = e.objTmp(f & "(" & e.objTmp(e.box(dst.typ, d, n), n) & ", " &
          e.obj(n[2][1]) & ")", n)
        e.ln e.unbox(dst.typ, r, d, e.failGoto(n), n)
      else:
        e.ln e.expr(dst) & " " & n[0].sym.name.s & " " & e.expr(n[2]) & ";"
    else:
      let c = e.expr(n)
      # (a value of no use: an object's is the statement's temporary's)
      if c.len > 0 and not c.startsWith("__ntc_o") and c != "Py_None" and
          not c.startsWith("__ntc_c"):
        e.ln c & ";"
    # (a Python global the call changed, `inc g` or `g += 1`: the module's
    # attribute too, as an assignment gives it)
    for i in 1 ..< n.len:
      let a = varArg(n, i)
      if a != nil and a.sym.id in e.pyGlobals: e.mirrorGlobal(a.sym, a)
  else: e.fail(n, "no C yet for the statement " & $n.kind)

# ---------------------------------------------------------------------------
# procs and the module

proc signature(e: var Emitter; s: PSym; name: string; names = true): string =
  ## `name`'s C declaration; without `names`, as another module checks it
  ## (`int (char *, int)`).
  var params: seq[string]
  let t = s.typ
  e.noOpenArrays(s)
  if isArrayResult(t.returnType) and e.ownsItems(t.returnType):
    e.fail(s.ast, "a proc's `array` result of Python objects or seqs is not done yet")
  for i in 1 ..< t.n.len:
    let p = t.n[i].sym
    if isMarker(p.typ): continue
    let pn = if not names: ""
             elif p.id in e.envField: "__ntc_p_" & e.envField[p.id]   # (its env has it)
             else: e.localName(p)
    if isOutVar(p.typ):
      # (`var` of a Python type: the caller's variable, which it changes)
      params.add "PyObject **" & pn
      continue
    params.add noAlias(p, e.decl(p.typ, pn, t.n[i]).strip, pn)
  if s.id in e.nestedOf:
    params.add(if names: "PyObject *__ntc_up" else: "PyObject *")   # (closures.nim)
  if e.run.isCpdef(s):
    # (1 where it is called as Python's: no subclass's is looked for)
    params.add(if names: "int __ntc_skip" else: "int")
  let ret = t.returnType
  if ret.isVoid and s.id in e.fallible:
    # (a proc of no result that may raise: 0, or -1 when it did)
    return "int " & name & "(" &
      (if params.len == 0: "void" else: params.join(", ")) & ")"
  let rt = if ret.isVoid: "void" elif isArrayResult(ret): e.arrayRet(ret, s.ast)
           else: e.cType(ret, s.ast)
  rt & (if rt.endsWith("*"): "" else: " ") & name & "(" &
    (if params.len == 0: "void" else: params.join(", ")) & ")"

proc procHeader(e: var Emitter; s: PSym; sig, name: string; shared = false): string =
  ## A proc's C header, `sig` its declaration: static, as every function
  ## of a module is, unless the proc has a `{.codegenDecl.}`, whose
  ## pattern is the whole header as Nim's is (its linkage too): `$1` the
  ## result's type, `$2` the name, `$3` the parameters, in parentheses (or
  ## `$#` each in turn).
  if sfCodegenDecl notin s.flags or s.constraint == nil or
      s.constraint.kind notin {nkStrLit .. nkTripleStrLit}:
    return (if shared: "__NTC_XSTATIC " else: "static ") & sig   # (see `bundleSym`)
  let at = sig.find(name & "(")
  let ret = sig[0 ..< at].strip
  let params = sig[at + name.len .. ^1]
  try: s.constraint.strVal % [ret, name, params]
  except ValueError:
    e.fail(s.ast, "this `codegenDecl` pattern is not one Nim reads: " & s.constraint.strVal)

proc touchesPython(n: PNode): bool =
  ## Whether code works with Python: an object, a `raise`, a `try`.
  if n == nil: return false
  case n.kind
  of nkRaiseStmt, nkTryStmt: return true
  of nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkTemplateDef,
     nkMacroDef, nkConverterDef, nkType, nkTypeSection: return false
  else: discard
  if n.typ != nil and isPy(n.typ) and n.kind != nkSym or
      n.kind == nkSym and n.sym.kind in {skParam, skVar, skLet, skResult,
        skForVar, skTemp, skConst} and isPy(n.sym.typ):
    return true
  proc tupleOfPy(t: PType): bool =
    let t = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if t.kind != tyTuple or isPy(t): return false
    for i in 0 ..< t.kidsLen:
      if isPyItem(t[i]) or isCSeq(t[i]) or tupleOfPy(t[i]): return true
  if n.typ != nil and n.kind != nkType and tupleOfPy(n.typ):
    return true   # (a tuple of objects)
  if rangeChecked(n): return true   # (a value out of a range)
  if n.typ != nil and isCSeq(n.typ) and n.kind != nkType or
      n.kind == nkSym and n.sym.kind in {skParam, skVar, skLet, skResult,
        skForVar, skTemp} and isCSeq(n.sym.typ):
    return true   # (a seq of C values: its memory, its index, may fail)
  if n.kind == nkBracketExpr and n.len == 2 and isOpenArray(oaArg(n[0]).typ) or
      isOaSlice(n) or n.kind in nkCallKinds and n.len > 1 and n[0].kind == nkSym and
        (n[0].sym.magic == mOpenArrayToSeq or n[0].sym.name.s in ["[]", "[]="] and
         isOpenArray(oaArg(n[1]).typ)):
    return true   # (an openArray's index, a slice's bounds, a copy's memory)
  if n.kind in nkCallKinds and n.len > 1 and n[0].kind == nkSym and
      moduleOf(n[0].sym) != nil and moduleOf(n[0].sym).name.s == "algorithm":
    return true   # (std/algorithm's: a sort's memory, `reverse`'s bounds)
  for i in 0 ..< n.safeLen:
    if touchesPython(n[i]): return true

proc callees(n: PNode; acc: var seq[PSym]) =
  if n == nil: return
  if n.kind in {nkProcDef, nkFuncDef, nkLambda, nkIteratorDef}: return
  if n.kind in nkCallKinds and n.len > 0 and n[0].kind == nkSym:
    acc.add n[0].sym
  for i in 0 ..< n.safeLen: callees(n[i], acc)

proc loopsGenerator(e: Emitter; n: PNode): bool =
  ## Whether `n` has a `for` over one of the module's own iterators, which
  ## `forStmt` runs as its generator: a Python object, which may raise.
  if n == nil or n.kind in {nkProcDef, nkFuncDef, nkLambda, nkIteratorDef}: return false
  if n.kind == nkForStmt:
    let call = n[^2]
    if call.kind in nkCallKinds and call[0].kind == nkSym and
        call[0].sym.kind == skIterator and not fromPrelude(call[0].sym) and
        not fromSystem(call[0].sym) and call[0].sym.ast != nil and
        e.homeFile(call[0].sym) == e.ownFile:
      return true
  for i in 0 ..< n.safeLen:
    if e.loopsGenerator(n[i]): return true

proc varArg(n: PNode; i: int): PNode =
  ## The variable that argument `i` of the call `n` passes to a `var`
  ## parameter (`inc g`, `g += 1`), or nil.
  var a = n[i]
  let byAddr = a.kind in {nkHiddenAddr, nkAddr}
  if byAddr: a = a[0]
  if a.kind != nkSym: return nil
  if byAddr: return a
  if n[0].kind == nkSym and n[0].sym.typ != nil and n[0].sym.typ.n != nil and
      i < n[0].sym.typ.n.len and n[0].sym.typ.n[i].typ != nil and
      n[0].sym.typ.n[i].typ.kind == tyVar:
    return a

proc writesPyGlobal(n: PNode): bool =
  ## Whether code gives a new value to a module's variable declared without
  ## a type: Python's global to the translator, which nimext stores in the
  ## module's dict too, and that may fail (see `mirrorGlobal`).
  if n == nil: return false
  case n.kind
  of nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkTemplateDef,
     nkMacroDef, nkConverterDef, nkType, nkTypeSection: return false
  else: discard
  proc pyGlobal(x: PNode): bool =
    x.kind == nkSym and x.sym.kind == skVar and x.sym.owner != nil and
      x.sym.owner.kind == skModule and x.sym.ast != nil and
      x.sym.ast.kind == nkIdentDefs and x.sym.ast[^2].kind == nkEmpty
  if n.kind in {nkAsgn, nkFastAsgn} and pyGlobal(n[0]) or
      n.kind in {nkHiddenAddr, nkAddr} and pyGlobal(n[0]):
    return true
  if n.kind in nkCallKinds:
    for i in 1 ..< n.len:
      let a = varArg(n, i)
      if a != nil and pyGlobal(a): return true
  for i in 0 ..< n.safeLen:
    if writesPyGlobal(n[i]): return true

proc cantRaise(e: var Emitter; body: PNode): bool =
  ## Whether a body that works with Python's objects is known to raise
  ## nothing of its own: one that only reads and writes its variables and
  ## the fields of its classes' objects, C values and references, compares
  ## and counts in C, and calls procs (which may raise or not: see
  ## `settle`). A getter, a setter, a test of a flag. What is not known to
  ## be so is taken to raise, as `touchesPython` has it; and `emitProc`
  ## holds what is said here to the C it writes.
  const quietMagics = {mNot, mAnd, mOr, mEqI, mLeI, mLtI, mEqB, mLeB, mLtB, mEqCh, mLeCh,
    mLtCh, mEqEnum, mLeEnum, mLtEnum, mEqF64, mLeF64, mLtF64, mAddI, mSubI, mMulI,
    mAddF64, mSubF64, mMulF64, mUnaryMinusI, mUnaryMinusF64, mBitandI, mBitorI,
    mBitxorI, mBitnotI, mShlI, mShrI, mAshrI, mAddU, mSubU, mMulU, mIsNil, mOrd,
    mLePtr, mLtPtr, mLeU, mLtU}
  proc cValue(t: PType): bool =
    t != nil and t.skipTypes(abstractRange + {tyGenericInst, tyAlias, tyDistinct}).kind in
      {tyBool, tyChar, tyInt .. tyInt64, tyUInt .. tyUInt64, tyFloat .. tyFloat64, tyEnum,
       tyPtr, tyPointer}
  proc held(t: PType): bool = cValue(t) or isPy(t) and not isCSeq(t)
  proc pure(e: var Emitter; n: PNode): bool
  proc all(e: var Emitter; n: PNode; first = 0): bool =
    for i in first ..< n.safeLen:
      if not e.pure(n[i]): return false
    true
  proc place(e: var Emitter; n: PNode): bool =
    # (a variable of the proc's, or a field of an object of a class)
    case n.kind
    of nkSym:
      n.sym.kind in {skParam, skVar, skLet, skResult, skForVar, skTemp} and
        sfGlobal notin n.sym.flags and held(n.sym.typ)
    of nkDotExpr:
      var o = n[0]
      while o.kind in {nkHiddenDeref, nkDerefExpr, nkObjUpConv} and o.len > 0: o = o[^1]
      o.kind == nkSym and isPy(o.sym.typ) and e.place(o) and n[1].kind == nkSym and
        n[1].sym.kind == skField and held(n[1].sym.typ) and
        e.pyClassOf(o.sym.typ) == nil and e.fieldClass(o.sym.typ, n[1].sym) != nil
    else: false
  proc pure(e: var Emitter; n: PNode): bool =
    if n == nil: return true
    if rangeChecked(n): return false
    if n.typ != nil and n.kind notin {nkType, nkEmpty} and (isCSeq(n.typ) or
        not held(n.typ) and not n.typ.isVoid and n.typ.kind notin {tyTyped, tyNone} and
        not (n.kind in {nkSym, nkDotExpr, nkHiddenDeref, nkDerefExpr} and not isPy(n.typ) and
             n.typ.skipTypes(abstractInst + {tyAlias, tyVar}).kind == tyObject)):
      return false   # (a string, a seq, a tuple: memory of its own)
    case n.kind
    of nkEmpty, nkCommentStmt, nkCharLit .. nkUInt64Lit, nkFloatLit .. nkFloat64Lit, nkNilLit,
       nkType: true
    of nkSym:
      n.sym.kind in {skConst, skEnumField} and cValue(n.sym.typ) or e.place(n)
    of nkHiddenDeref, nkDerefExpr: n.len == 1 and not isPy(n.typ) and e.pure(n[0])
    of nkDotExpr:
      if e.place(n): return true
      # (a field of C's struct, through a pointer a field holds or not:
      # `self.raw.height`)
      var o = n[0]
      while o.kind in {nkHiddenDeref, nkDerefExpr} and o.len > 0: o = o[0]
      n[1].kind == nkSym and n[1].sym.kind == skField and cValue(n.typ) and
        o.typ != nil and not isPy(o.typ) and not isCSeq(o.typ) and
        o.typ.skipTypes(abstractInst + {tyAlias, tyVar}).kind in {tyPtr, tyObject} and
        o.kind in {nkSym, nkDotExpr} and e.pure(o)
    of nkObjUpConv: n.len == 1 and e.pure(n[0])
    of nkHiddenStdConv, nkHiddenSubConv, nkConv:
      n.len == 2 and cValue(n.typ) and cValue(n[1].typ) and e.pure(n[1])
    of nkPar, nkStmtList, nkStmtListExpr, nkIfStmt, nkIfExpr, nkElifBranch, nkElifExpr, nkElse,
       nkElseExpr, nkDiscardStmt, nkReturnStmt, nkWhileStmt: e.all(n)
    of nkAsgn, nkFastAsgn: e.place(n[0]) and e.pure(n[1])
    of nkLetSection, nkVarSection:
      for d in n:
        if d.kind != nkIdentDefs or d.len != 3 or d[0].kind != nkSym or
            not e.place(d[0]) or not e.pure(d[2]): return false
      true
    of nkCallKinds:
      if n[0].kind != nkSym: return false
      let s = n[0].sym
      if s.magic in quietMagics: return cValue(n.typ) and e.all(n, 1)
      if s.magic != mNone or s.kind notin {skProc, skFunc} or fromPrelude(s) or
          fromSystem(s) or not (n.typ.isVoid or cValue(n.typ)):
        return false
      # (a C function, or a proc of the run's: what it raises is its own)
      for i in 1 ..< n.len:
        if i < s.typ.n.len and s.typ.n[i].typ != nil and
            s.typ.n[i].typ.kind in {tyVar, tyOpenArray, tyVarargs}: return false
      if sfImportc in s.flags:
        # (C's own, which knows nothing of Python: one that takes an object
        # may be Python's, and raise)
        if s.name.s.startsWith("Py") or s.name.s.startsWith("_Py"): return false
        for i in 1 ..< n.len:
          if n[i].typ != nil and isPy(n[i].typ): return false
        return e.all(n, 1)
      (s.ast != nil and s.ast.len > bodyPos and
        s.ast[bodyPos].kind != nkEmpty and not s.isGenericRoutine) and e.all(n, 1)
    else: false
  e.pure(body)

proc findFallible(e: var Emitter; procs: seq[PSym]; groups: seq[seq[PSym]]) =
  ## The procs that may raise: those that work with Python, or call one
  ## that may, unless they say `{.raises: [].}`. The methods of a `group`,
  ## one vtable slot's, may all raise if one may (a cpdef one may: a
  ## subclass of Python's may have its own).
  var calls: Table[int, seq[PSym]]
  for g in groups:
    for s in g:
      calls.mgetOrPut(s.id, @[]).add g
  for s in procs:
    # (Nim's `raises: []` counts no Defect, an `assert`'s, which is an
    # exception of Python's here: the library's may raise one)
    if s.id in e.libUse: e.run.libProcs.incl s.id
    elif noRaise(s): continue
    if e.run.isCpdef(s) or e.loopsGenerator(s.ast[bodyPos]) or
        writesPyGlobal(s.ast[bodyPos]):
      e.fallible.incl s.id
    elif touchesPython(s.ast[bodyPos]):
      # (unless it is seen to raise nothing of its own: see `cantRaise`)
      # (a class's `=cinit`, `=init`: its slot's, which reads their result)
      if s.kind in {skProc, skFunc} and not s.hasPragma(["py", "cpdef"]) and
          (not s.name.s.startsWith("=") or s.name.s == "=destroy") and
          s.id notin e.libUse and e.cantRaise(s.ast[bodyPos]):
        e.run.proven.incl s.id
      else: e.fallible.incl s.id
    var acc: seq[PSym]
    callees(s.ast[bodyPos], acc)
    calls.mgetOrPut(s.id, @[]).add acc
    # (a proc that gives nothing, given as a value to a C function pointer
    # of Nim's convention that may raise: it says whether it raised as that
    # type's do, see `fnRaises`; and a call through one may raise. `want`:
    # the type the value is given to, where the tree says it)
    proc values(e: var Emitter; n: PNode; owner: PSym; want: PType = nil) =
      if n == nil: return
      case n.kind
      of nkSym:
        let v = n.sym
        if v.kind in {skProc, skFunc} and v.typ != nil and
            v.typ.callConv == ccNimCall and sfImportc notin v.flags and
            v.magic == mNone and (v.typ.returnType == nil or
            v.typ.returnType.kind == tyVoid) and (want == nil or fnRaises(want)):
          e.fallible.incl v.id
      of nkLambda: e.values(n[namePos], owner, want)
      of nkProcDef, nkFuncDef:
        # (a proc of its own: what it gives away, and calls, is counted here)
        if n[namePos].kind == nkSym and n[namePos].sym.ast != nil:
          e.values(n[namePos].sym.ast[bodyPos], owner)
      of nkIteratorDef, nkTemplateDef, nkMacroDef, nkTypeSection: discard
      of nkAsgn, nkFastAsgn, nkSinkAsgn:
        e.values(n[0], owner)
        e.values(n[1], owner, n[0].typ)
      of nkExprColonExpr: e.values(n[1], owner, n[0].typ)
      of nkConv, nkHiddenStdConv, nkHiddenSubConv:
        e.values(n[^1], owner, n.typ)
      of nkIdentDefs, nkConstDef:
        e.values(n[^1], owner, (if n[0].kind == nkSym: n[0].typ else: nil))
      of nkCallKinds:
        let ft = if n[0].typ != nil: n[0].typ.skipTypes(abstractInst + {tyAlias}) else: nil
        if n[0].kind != nkSym or n[0].sym.kind notin {skProc, skFunc, skMethod, skConverter,
            skIterator, skMacro, skTemplate}:
          if fnRaises(n[0].typ): e.fallible.incl owner.id
          e.values(n[0], owner)
        for i in 1 ..< n.len:
          e.values(n[i], owner,
            (if ft != nil and ft.kind == tyProc and i < ft.len: ft[i] else: nil))
      else:
        for i in 0 ..< n.safeLen: e.values(n[i], owner)
    e.values(s.ast[bodyPos], s)
  # (what follows from the calls is the run's: see `settle`)
  e.run.procs.add procs
  for id, cs in calls: e.run.calls.mgetOrPut(id, @[]).add cs
  for id in e.fallible: e.run.fallible.incl id

proc settle*(run: Run) =
  ## The procs of the run that may raise: those that call one that may.
  for id in run.quiet: run.fallible.excl id
  var changed = true
  while changed:
    changed = false
    for s in run.procs:
      let id = s.id
      if id in run.fallible or id notin run.calls or
          noRaise(s) and id notin run.libProcs or id in run.quiet: continue
      for c in run.calls[id]:
        if c.id in run.fallible:
          run.fallible.incl id
          changed = true
          break

proc defaultObj(e: var Emitter; t: PType; n: PNode): string =
  ## What a `result` of objects starts as, as the translator has it (see
  ## `defaultValue`): Nim's containers and strings start empty.
  if t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tySequence:
    return e.objTmp("PyList_New(0)", n)   # (a `seq` of objects: a list)
  case builtinOf(t)
  of "str": e.konst('s', "")
  of "bytes": e.konst('b', "")
  of "tuple": "__ntc_empty_tuple"   # (the runtime's one, which can't fail)
  of "list", "dict", "set": e.made(n, t)
  else: "Py_None"

proc localDefault(e: var Emitter; t: PType; n: PNode): string =
  ## What a variable of objects declared with no value starts as: Nim's
  ## string and containers empty, as `defaultObj`'s (but `OrNone[T]`'s nil).
  if typeToString(t).startsWith("OrNone"): "Py_None" else: e.defaultObj(t, n)

proc itemDefault(e: var Emitter; t: PType; n: PNode): string =
  ## What an object of a tuple, an object or an array starts as: a
  ## variable's (a Nim string's, Python's str of it, empty).
  if isNStr(t): e.konst('s', "") else: e.localDefault(t, n)

proc assignsFirst(body: PNode; sym: PSym; isResult = false): bool =
  ## Whether a body gives `sym` its value on each path before anything
  ## reads it or returns: of an `if` or `case` with an `else`, each branch
  ## (a raise leaves to where errors are handled, which needs none).
  proc isSet(n: PNode): bool =
    n.kind in {nkAsgn, nkFastAsgn, nkSinkAsgn} and n[0].kind == nkSym and n[0].sym.id == sym.id
  var loops = 0            # the loops that what is read is inside of
  var inner: seq[int]      # and the blocks, by their labels
  proc touches(n: PNode): bool =
    # (reads `sym`, or returns without giving it a value, or leaves a
    # block; giving it one is no read, as Nim's `return nil` does)
    if n == nil: return false
    if n.kind == nkReturnStmt: return n.len == 0 or not isSet(n[0]) or touches(n[0][1])
    if n.kind == nkBreakStmt:
      # (out of a loop or a block of the statement's own: it goes on after)
      if n[0].kind == nkEmpty: return loops == 0
      return n[0].kind != nkSym or n[0].sym.id notin inner
    if isSet(n): return touches(n[1])
    if n.kind == nkSym and n.sym.id == sym.id: return true
    if n.kind in {nkProcDef, nkFuncDef, nkLambda, nkIteratorDef}: return false
    if n.kind in {nkWhileStmt, nkForStmt}:
      inc loops
      for i in 0 ..< n.safeLen:
        if touches(n[i]):
          dec loops
          return true
      dec loops
      return false
    if n.kind in {nkBlockStmt, nkBlockExpr} and n[0].kind == nkSym:
      inner.add n[0].sym.id
      let r = touches(n[1])
      discard inner.pop
      return r
    for i in 0 ..< n.safeLen:
      if touches(n[i]): return true
  proc assigns(n: PNode; tail = false): bool =
    # (`tail`: where `n` is what the body ends with, its value the result's)
    case n.kind
    of nkStmtList, nkStmtListExpr:
      for i, c in n:
        if assigns(c, tail and i == n.len - 1): return true
        if touches(c): return false
      false
    of nkAsgn, nkFastAsgn, nkSinkAsgn:
      # (not of a value that may return first, as `result = (...; return; x)`)
      isSet(n) and not touches(n[1])
    of nkReturnStmt: n.len > 0 and not touches(n)
    of nkIfStmt, nkIfExpr:
      if n.len == 0 or n[^1].kind notin {nkElse, nkElseExpr}: return false
      for b in n:
        if b.kind in {nkElifBranch, nkElifExpr} and touches(b[0]): return false
        if not assigns(b[^1], tail): return false
      true
    of nkCaseStmt:
      if touches(n[0]) or n[^1].kind notin {nkElse, nkElseExpr}: return false
      for i in 1 ..< n.len:
        if not assigns(n[i][^1], tail): return false
      true
    of nkBlockStmt, nkBlockExpr:
      proc breaks(n: PNode): bool =
        if n == nil: return false
        if n.kind == nkBreakStmt: return true
        for i in 0 ..< n.safeLen:
          if breaks(n[i]): return true
      not breaks(n[1]) and assigns(n[1], tail)
    of nkPragmaBlock: assigns(n[1], tail)
    else:
      # (the value the body ends with: the result, which nothing read)
      tail and n.kind notin {nkRaiseStmt, nkDiscardStmt, nkWhileStmt, nkForStmt, nkTryStmt,
        nkVarSection, nkLetSection, nkConstSection} and n.typ != nil and
        not n.typ.isVoid and not touches(n)
  assigns(body, isResult)


proc setFirsts(body: PNode; into: var HashSet[int]) =
  ## The variables of objects declared with no value that the statements
  ## after their declaration give a value on each path before anything
  ## reads them (`assignsFirst`'s): their default, never read, is left out.
  if body == nil: return
  if body.kind in {nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkDo}: return
  if body.kind in {nkStmtList, nkStmtListExpr}:
    for i in 0 ..< body.len:
      let d = body[i]
      if d.kind notin {nkVarSection, nkLetSection}: continue
      for def in d:
        if def.kind != nkIdentDefs or def[^1].kind != nkEmpty: continue
        for k in 0 ..< def.len - 2:
          if def[k].kind != nkSym or not isPy(def[k].sym.typ): continue
          var rest = newNodeI(nkStmtList, body.info)
          for j in i + 1 ..< body.len: rest.add body[j]
          if assignsFirst(rest, def[k].sym): into.incl def[k].sym.id
  for i in 0 ..< body.safeLen: setFirsts(body[i], into)

proc pruneOnce(lines: seq[string]): seq[string] =
  ## `pruneDead`'s one pass.
  var named: HashSet[string]
  for l in lines:
    var k = l.find("goto ")
    while k >= 0:
      let e = l.find(';', k)
      if e > k: named.incl l[k + 5 ..< e].strip
      k = l.find("goto ", k + 5)
  proc labelOf(t: string): string =
    if t.endsWith(":;") and t.len > 2 and t[0 ..< ^2].allIt(it.isAlphaNumeric or it == '_'):
      t[0 ..< ^2]
    else: ""
  proc control(t: string): bool =
    for w in ["if ", "if(", "else", "for ", "for(", "while ", "while(", "switch",
              "case ", "default:", "do ", "} else"]:
      if t.startsWith(w): return true
    false
  proc leaves(t, before: string): bool =
    ## The line, one statement or a run of them, always leaves.
    if before.len > 0 and control(before) and not before.endsWith("{") and
        not before.endsWith(";") and not before.endsWith("}"):
      return false   # (an `if`'s body on its own line)
    if t.len == 0 or control(t) or "if (" in t or " ? " in t or "else" in t: return false
    if t.count('{') != t.count('}'): return false
    let u = (if t.endsWith("}"): t[0 ..< ^1].strip else: t)
    var last = u
    let k = u.rfind(';', last = u.len - 2)
    if k >= 0: last = u[k + 1 .. ^1].strip
    if last.startsWith("{"): last = last[1 .. ^1].strip
    (last.startsWith("goto ") and last.endsWith(";")) or
      last.startsWith("return ") or last in ["return;", "break;", "continue;"] or
      last.startsWith("Py_Exit(")   # (`quit`, which does not return)
  proc declares(t: string): bool =
    ## A declaration, which later code may use.
    if not t.endsWith(";") or t.startsWith("return") or t.startsWith("goto"): return false
    let lhs = t.split('=')[0]
    "(" notin lhs and lhs.strip.split({' ', '*'}).filterIt(it.len > 0).len >= 2
  proc bare(t: string): string =
    ## A declaration's line without its value (which nothing runs), or ""
    ## for one that is not plainly one declaration.
    if t.count(';') != 1 or t.startsWith("static "): return ""
    let k = t.find('=')
    if k < 0: return t
    let lhs = t[0 ..< k].strip
    if ',' in lhs or '[' in lhs: "" else: lhs & ";"
  type Opened = object
    kind: char        # 'p': a plain block, 'f': `for (;;)`, 'l': another
                      # loop, 'i': an `if`'s (or `else if`'s), 'e': an
                      # `else`'s, 'o': other
    breaks: bool      # a `break` of it
    chainLeft: bool   # 'i', 'e': the branches before it all leave
  var blocks: seq[Opened]
  var lastChain = false   # (the `if` chain closed last: all its branches leave)
  var dead = false
  var before = ""
  var i = -1
  while i < lines.high:
    inc i
    let l = lines[i]
    let t = l.strip
    let wasDead = dead
    if dead:
      let lab = labelOf(t)
      if lab.len > 0:
        if lab in named: dead = false
        else: continue   # (a label of no `goto`)
      elif t.count('{') > t.count('}') and not t.startsWith("}") or t == "{":
        # (a block, all of it, if no `goto` goes into it)
        var depth = 0
        var j = i
        var into = false
        while j <= lines.high:
          let u = lines[j].strip
          if labelOf(u) in named or ":;" in u and labelOf(u).len == 0: into = true
          depth += u.count('{') - u.count('}')
          if depth <= 0: break
          inc j
        if not into and depth <= 0 and j <= lines.high:
          i = j
          continue
        dead = false
      elif declares(t) and bare(t).len > 0:
        # (gone, or kept without its value for what a label further on
        # reaches that names it)
        let name = bare(t)[0 ..< ^1].split({' ', '*'})[^1]
        var used = false
        for j in i + 1 .. lines.high:
          if lines[j].find(name) >= 0 and
              lines[j].split({' ', '*', '(', ')', ',', ';', '&', '[', ']', '.', '-', '>'}).anyIt(it == name):
            used = true
            break
        if used: result.add l[0 ..< l.len - l.strip(trailing = false).len] & bare(t)
        continue
      elif declares(t) or t.count('{') != t.count('}') or ":;" in t:
        dead = false
      else: continue
    result.add l
    # (the blocks: one that always leaves, or a loop of no `break`, has
    # nothing after it that its end reaches)
    let opens = t.count('{') - t.count('}')
    if t == "}":
      if blocks.len > 0:
        let b = blocks.pop()
        let left = wasDead or leaves(before, "")
        lastChain = b.kind in {'i', 'e'} and b.chainLeft and left
        if b.kind == 'p' and left or b.kind == 'f' and not b.breaks or
            b.kind == 'e' and b.chainLeft and left:
          dead = true
          before = t
          continue
        before = t
        continue
    elif opens > 0:
      for k in 1 .. opens:
        var o = Opened(kind:
          if k < opens or not t.endsWith("{"): 'o'
          elif t == "{": 'p'
          elif t.startsWith("for (;;)") or t.startsWith("while (1)"): 'f'
          elif t.startsWith("for ") or t.startsWith("while ") or t.startsWith("do "): 'l'
          elif t.startsWith("if ") or t.startsWith("if("): 'i'
          elif t.startsWith("else if"): 'i'
          elif t == "else {": 'e'
          else: 'o')
        o.chainLeft =
          if o.kind == 'i' and t.startsWith("if"): true
          elif o.kind in {'i', 'e'}: before == "}" and lastChain
          else: false
        blocks.add o
    elif opens < 0:
      for k in 1 .. -opens:
        if blocks.len > 0: blocks.setLen blocks.len - 1
    if "break;" in t:
      # (of the innermost loop, which `switch` is not here)
      for i in countdown(blocks.high, 0):
        if blocks[i].kind in {'f', 'l'}:
          blocks[i].breaks = true
          break
    if leaves(t, before): dead = true
    before = t

proc pruneDead(lines: seq[string]): seq[string] =
  ## A function's lines without the code that nothing reaches: after a
  ## statement that leaves (a `return`, a `goto`, a raise), or a block
  ## that does, up to a label that a `goto` names, a brace of a block or a
  ## declaration, as clang's -Wunreachable-code finds it. Again, until no
  ## more goes: a label that only what went names is not reached either.
  result = lines
  while true:
    let r = pruneOnce(result)
    if r.len == result.len: return
    result = r

proc epilogue(e: var Emitter; fallible: bool; what: string; errValue, ret: string) =
  ## The end of a function that holds objects or may raise: where an error
  ## leaves to, and what every way out releases.
  e.ln "goto __ntc_Lend;"
  e.ln "__ntc_Lerr:;"
  if fallible:
    e.ln "__ntc_traceback(" & cstr(what) & ", __ntc_ln);"
    if errValue.len > 0: e.ln errValue
  else:
    e.ln "__ntc_unraisable(" & cstr(what) & ");"   # (`raises: []`, as Cython's `noexcept`)
  if e.fn.lean:
    # (the statements' temporaries that the error left held: see `goTo`)
    for v in e.fn.objVars:
      if v in e.fn.stmtTemps: e.ln "Py_XDECREF(" & v & ");"
  e.ln "__ntc_Lend:;"
  for v in e.fn.objVars:
    if not e.fn.lean or v notin e.fn.stmtTemps: e.ln "Py_XDECREF(" & v & ");"
  for v in e.fn.seqVars: e.ln "__ntc_seq_free(&" & v & ");"
  for _, b in e.fn.viewBufs: e.ln "if (" & b & ".obj) PyBuffer_Release(&" & b & ");"
  if ret.len > 0: e.ln "return " & ret & ";"

proc overrideCheck(e: var Emitter; s: PSym) =
  ## A cpdef method's start: of an object of a subclass, the method of its
  ## name that Python finds is called, unless it is this one (as Cython's).
  let c = e.methodClass(s)
  let t = s.typ
  let self = e.localName(t.n[1].sym)
  let w = e.procName(s).replace("__ntc_f_", "__ntc_w_")
  let ov = e.objVar
  e.ln "if (!__ntc_skip && __ntc_unlikely(Py_TYPE(" & self &
    ") != (PyTypeObject *)" & c.tyVar & ")) {"
  inc e.fn.ind
  e.ln ov & " = __ntc_override(" & self & ", " & c.tyVar & ", " &
    e.konst('n', s.name.s) & ", (PyCFunction)(void (*)(void))" & w & ");"
  e.ln "if (" & ov & ") {"
  inc e.fn.ind
  var vals: seq[string]
  for i in 2 ..< t.n.len:
    let p = t.n[i].sym
    if isMarker(p.typ): continue
    if isPy(p.typ): vals.add e.localName(p)
    else:
      let b = e.objVar
      e.ln b & " = " & e.box(p.typ, e.localName(p), s.ast) & ";"
      e.chk("!" & b, s.ast)
      vals.add b
  let r = e.objVar
  e.ln "{ PyObject *__ntc_oa[" & $max(vals.len, 1) & "] = {" &
    (if vals.len > 0: vals.join(", ") else: "NULL") & "};"
  e.ln "  " & r & " = PyObject_Vectorcall(" & ov & ", __ntc_oa, " & $vals.len &
    ", NULL); }"
  e.chk("!" & r, s.ast)
  let ret = t.returnType
  if not ret.isVoid:
    let res = e.localName(e.fn.resultSym)
    if isPy(ret):
      e.checked(r, ret, s.ast)
      e.ln "__NTC_SET(" & res & ", Py_NewRef(" & r & "));"
    else: e.ln e.unboxTuple(ret, r, res, e.failGoto(s.ast), s.ast)
  e.ln e.goTo("__ntc_Lend")
  dec e.fn.ind
  e.ln "}"
  e.chk("PyErr_Occurred()", s.ast)
  dec e.fn.ind
  e.ln "}"

proc emitProc(e: var Emitter; s: PSym) =
  e.fn = Fn(scopes: @[@[]], errLabel: "__ntc_Lerr", sym: s, lean: true)
  if s.ast != nil and s.ast.len > bodyPos:
    dropFieldChecks(s.ast[bodyPos])
    deletedLocals(s.ast[bodyPos], e.fn.deleted)
  e.libRoot = e.libUse.getOrDefault(s.id)   # (see `fail`)
  let name = e.procName(s)
  e.envNames(s)   # (before the signature, which names a shared parameter)
  let sig = e.signature(s, name)
  # (one that other modules call: in a bundle, a function of its own name)
  let shared = (sfExported in s.flags or s.kind == skMethod or s.id in e.run.shared) and
    s.id notin e.instanceIds and sfCodegenDecl notin s.flags
  if shared:
    e.bundleNames.add "#define " & name & " " &
      bundleSym(e.run.modules.getOrDefault(e.ownFile, e.modName), s)
  let header = e.procHeader(s, sig, name, shared)
  e.protos.add header & ";"
  let fallible = s.id in e.fallible
  # (a result that starts as a new list, dict or set, which may fail)
  let rt = s.typ.returnType
  let madeResult = rt != nil and not rt.isVoid and
    (builtinOf(rt) in ["list", "dict", "set"] or
     rt.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tySequence and isPy(rt))
  e.fn.full = fallible or touchesPython(s.ast[bodyPos]) or s.id in e.envVars or
    writesPyGlobal(s.ast[bodyPos]) or madeResult
  if s.hasPragma(["nogil"]):
    let p = withPython(s.ast[bodyPos])
    if p != nil: e.fail(p, "Python's object, or error, without the GIL (in " &
      "a `nogil` proc, and not in `acquireGil:`)")
  e.fn.ret = s.typ.returnType
  if not e.fn.ret.isVoid:
    if s.ast.len > resultPos and s.ast[resultPos].kind == nkSym:
      e.fn.resultSym = s.ast[resultPos].sym
    else:
      # (an instance Nim gives no `result` slot, one of a `static`
      # parameter: the `result` its body names)
      proc find(n: PNode): PSym =
        if n.kind == nkSym:
          return (if n.sym.kind == skResult: n.sym else: nil)
        for c in n:
          let r = find(c)
          if r != nil: return r
      e.fn.resultSym = find(s.ast[bodyPos])
      if e.fn.resultSym == nil: e.fail(s.ast, "a proc of a result that Nim gives no name")
  setFirsts(s.ast[bodyPos], e.fn.setFirst)
  e.fn.ind = 1
  if e.fn.full: e.fn.decls.add "int __ntc_ln = 0;"
  let objResult = not e.fn.ret.isVoid and isPy(e.fn.ret)
  if objResult:
    let r = e.localName(e.fn.resultSym)
    e.fn.decls.add "PyObject *" & r & " = NULL;"
    if not assignsFirst(s.ast[bodyPos], e.fn.resultSym, isResult = true):
      e.push
      # (an `OrNone[T]` result starts as None)
      e.setObj(r, if e.orNoneParam(s, "result"): "Py_None" else: e.defaultObj(e.fn.ret, s.ast))
      e.pop
  elif not e.fn.ret.isVoid:
    e.declareLocal(e.fn.resultSym, nil, s.ast)
  if e.run.isCpdef(s):
    e.protos.add "static PyObject *" & name.replace("__ntc_f_", "__ntc_w_") &
      "(PyObject *, PyObject *const *, Py_ssize_t, PyObject *);"
    e.overrideCheck(s)
  e.envStart(s)
  for i in 1 ..< s.typ.n.len:
    let p = s.typ.n[i].sym
    if p.typ.kind == tySink and isCSeq(p.typ):
      # (a `sink` seq is the proc's own: a copy of the caller's, which it
      # frees)
      let v = e.localName(p)
      e.ln "{ __ntc_seq __c = {0};"
      e.chk("  __ntc_seq_assign(&__c, " & v & ", " & e.itemSize(p.typ, s.ast) & ") < 0", s.ast)
      e.ln "  " & v & " = __c; }"
      e.fn.seqVars.add v
  e.stmt(s.ast[bodyPos])
  if e.fn.full:
    let r = if e.fn.ret.isVoid: "" else: e.localName(e.fn.resultSym)
    var errValue = ""
    if objResult: errValue = "Py_CLEAR(" & r & ");"
    elif e.fn.ret.isVoid:
      if fallible:
        e.fn.decls.add "int __ntc_st = 0;"
        errValue = "__ntc_st = -1;"
    else:
      case e.fn.ret.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
      of tyInt .. tyUInt64, tyChar, tyEnum:
        errValue = r & " = " & e.castTo(e.fn.ret, "-1", s.ast) & ";"
      of tySequence, tyString:
        if isCSeq(e.fn.ret): errValue = "__ntc_seq_free(&" & r & ");"
      else: discard   # (the caller asks Python whether it raised)
    e.epilogue(fallible, e.shownName(s), errValue,
      if e.fn.ret.isVoid: (if fallible: "__ntc_st" else: "") else: e.retExpr(e.fn.ret, r, s.ast))
  elif not e.fn.ret.isVoid and (e.fn.lines.len == 0 or
      not e.fn.lines[^1].strip.startsWith("return ")):
    e.ln "return " & e.retExpr(e.fn.ret, e.localName(e.fn.resultSym), s.ast) & ";"
  if s.id in e.run.proven and not fallible:
    # (what `cantRaise` said of it, held to the C: no way out by an error)
    for l in e.fn.lines:
      if "goto __ntc_Lerr;" in l:
        e.fail(s.ast, "a proc taken to raise nothing has an error's way out (nimext's " &
          "own mistake, in `cantRaise`): " & l.strip)
  var head: seq[string]
  for d in e.fn.decls: head.add "  " & d
  e.bodies.add e.envDefines(s, false) & header & " {\n" &
    (head & pruneDead(e.fn.lines)).join("\n") & "\n}" & (let u = e.envDefines(s, true);
      if u.len > 0: "\n" & u.strip else: "")
  if (sfExported in s.flags or s.kind == skMethod or s.id in e.run.shared) and
      s.id notin e.instanceIds:   # (a method: for `C.m(self)`)
    e.exports.add (exportKey(s), "  {" & cstr(exportKey(s)) & ", (void *)" & name & ", " &
      cstr(e.signature(s, "", names = false)) & "},")

proc emitGenerator(e: var Emitter; s: PSym; qual: string; pyclass = false;
                   genName = "__iter__") =
  ## A generator: a `def` iterator, or a class's `items` (Python's
  ## `__iter__`). A function makes it (the runtime's), whose frame has the
  ## iterator's parameters and variables, and another runs its body from
  ## one `yield` to the next. (Each variable's name is its frame's in that
  ## function.)
  e.fn = Fn(scopes: @[@[]], errLabel: "__ntc_Lerr", sym: s, gen: true, full: true)
  if s.ast != nil and s.ast.len > bodyPos: deletedLocals(s.ast[bodyPos], e.fn.deleted)
  let name = e.procName(s)
  let stem = name[8 .. ^1]
  let t = s.typ
  e.noOpenArrays(s)
  var params, takes: seq[string]
  for i in 1 ..< t.n.len:
    let p = t.n[i].sym
    if isMarker(p.typ): continue
    let v = e.localName(p)
    let a = "__ntc_a" & $i
    params.add e.decl(p.typ, a, t.n[i]).strip
    if isPy(p.typ):
      e.fn.decls.add "PyObject *" & v & ";"
      e.fn.objVars.add v
      takes.add "  __ntc_F->" & v & " = Py_XNewRef(" & a & ");"
    elif isCSeq(p.typ) and p.typ.kind != tyVar:
      # (a seq's, a string's: a copy of the caller's, the frame's own)
      e.fn.decls.add "__ntc_seq " & v & ";"
      e.fn.seqVars.add v
      takes.add "  if (__ntc_seq_assign(&__ntc_F->" & v & ", " & a & ", " &
        e.itemSize(p.typ, t.n[i]) & ") < 0) { PyMem_Free(__ntc_F); return NULL; }"
    else:
      e.fn.decls.add e.decl(p.typ, v, t.n[i]).strip & ";"
      takes.add(if p.typ.skipTypes(abstractInst).kind == tyArray:
                  "  memcpy(__ntc_F->" & v & ", " & a & ", sizeof(__ntc_F->" & v & "));"
                else: "  __ntc_F->" & v & " = " & a & ";")
  let sig = "PyObject *" & name & "(" & (if params.len == 0: "void" else: params.join(", ")) & ")"
  e.protos.add "static " & sig & ";"
  e.fn.ind = 1
  e.stmt(s.ast[bodyPos])
  let fr = "struct __ntc_fr_" & stem
  var names: seq[string]
  var L = @[fr & " {", "  int __ntc_state;"]
  for d in e.fn.decls:
    let eq = d.find(" = ")
    L.add "  " & (if eq >= 0: d[0 ..< eq] & ";" else: d)
    names.add declName(d)
  L.add "};"
  L.add "static int __ntc_tr_" & stem & "(void *__ntc_f, visitproc visit, void *arg) {"
  L.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  for o in e.fn.objVars: L.add "  Py_VISIT(__ntc_F->" & o & ");"
  L.add "  return 0;"
  L.add "}"
  L.add "static void __ntc_cl_" & stem & "(void *__ntc_f) {"
  L.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  for o in e.fn.objVars: L.add "  Py_CLEAR(__ntc_F->" & o & ");"
  for v in e.fn.seqVars: L.add "  __ntc_seq_free(&__ntc_F->" & v & ");"
  L.add "}"
  for v in names: L.add "#define " & v & " (__ntc_F->" & v & ")"
  let rsAt = L.len
  L.add "static PyObject *__ntc_rs_" & stem & "(void *__ntc_f, PyObject *__ntc_sent) {"
  L.add "  " & fr & " *__ntc_F = (" & fr & " *)__ntc_f;"
  L.add "  int __ntc_ln = " & $e.srcLine(s.info) & ";"
  if e.fn.resumes > 0: L.add "  PyObject *__ntc_y;"
  L.add "  switch (__ntc_F->__ntc_state) {"
  L.add "    case 0: break;"
  for i in 1 .. e.fn.resumes: L.add "    case " & $i & ": goto __ntc_R" & $i & ";"
  L.add "    default: return NULL;"
  L.add "  }"
  L.add "  if (!__ntc_sent) goto __ntc_Lerr;"
  L.add e.fn.lines
  L.add "  goto __ntc_Lend;"
  L.add "  __ntc_Lend:;"
  L.add "  __ntc_F->__ntc_state = -1;"
  L.add "  return NULL;"
  L.add "  __ntc_Lerr:;"
  L.add "  __ntc_F->__ntc_state = -1;"
  L.add "  __ntc_gen_error();"
  L.add "  __ntc_traceback(" & cstr(qual) & ", __ntc_ln);"
  L.add "  return NULL;"
  L = L[0 .. rsAt] & pruneDead(L[rsAt + 1 .. ^1])
  L.add "}"
  for v in names: L.add "#undef " & v
  L.add "static " & sig & " {"
  L.add "  " & fr & " *__ntc_F = (" & fr & " *)PyMem_Calloc(1, sizeof(" & fr & "));"
  L.add "  if (!__ntc_F) return PyErr_NoMemory();"
  L.add takes
  L.add "  return __ntc_gen_new(__ntc_rs_" & stem & ", __ntc_F, __ntc_tr_" & stem &
    ", __ntc_cl_" & stem & ", " & e.konst('n', genName) & ", " &
    e.konst('s', qual) & ");"
  L.add "}"
  if pyclass:
    # (a Python class's is a function: `self`, its one argument)
    L.add "static PyObject *" & name.replace("__ntc_f_", "__ntc_w_") &
      "(PyObject *__ntc_self, PyObject *const *__ntc_args, Py_ssize_t __ntc_nargs, PyObject *__ntc_kwnames) {"
    L.add "  if (__ntc_kwnames || __ntc_nargs != 1) {"
    L.add "    PyErr_SetString(PyExc_TypeError, \"__iter__() takes exactly one argument\");"
    L.add "    return NULL;\n  }"
    L.add "  return " & name & "(__ntc_args[0]);\n}"
  e.bodies.add L.join("\n")

proc hasPragma(s: PSym; names: openArray[string]): bool =
  if s.ast == nil or s.ast.len <= pragmasPos: return false
  for p in s.ast[pragmasPos]:
    let head = if p.kind == nkExprColonExpr: p[0] else: p
    if head.kind in {nkSym, nkIdent} and
        (if head.kind == nkSym: head.sym.name.s else: head.ident.s) in names:
      return true

proc tupleHelpers(e: var Emitter; t: PType; n: PNode): string =
  ## The tuple's struct, and the C functions that make a Python tuple of
  ## one and convert one back, as Cython does a ctuple.
  let tt = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  result = e.cType(tt, n)
  if result in e.helpers: return
  e.helpers.incl result
  let k = tt.kidsLen
  var b = @["static PyObject *__ntc_box_" & result & "(" & result & " v) {",
    "  PyObject *it[" & $max(k, 1) & "] = {0}, *r = NULL;"]
  if k == 0: b.add "  (void)v; (void)it;"
  for i in 0 ..< k:
    # (an object item: the tuple's own reference, None if unset)
    let item = if isPy(tt[i]): "Py_NewRef(v.f" & $i & " ? v.f" & $i & " : __ntc_none)"
               else: e.box(tt[i], "v.f" & $i, n)
    b.add "  if (!(it[" & $i & "] = " & item & ")) goto done;"
  b.add "  r = PyTuple_Pack(" & $k & (if k > 0: ", " else: "") &
    (block: (var xs: seq[string]; (for i in 0 ..< k: xs.add "it[" & $i & "]"); xs.join(", "))) & ");"
  b.add "  done:"
  for i in 0 ..< k: b.add "  Py_XDECREF(it[" & $i & "]);"
  b.add "  return r;\n}"
  var u = @["static int __ntc_unbox_" & result & "(PyObject *o, " & result & " *out) {",
    "  if (__ntc_ctuple_check(o, " & $k & ") < 0) return -1;"]
  for i in 0 ..< k:
    if isPy(tt[i]):
      u.add "  out->f" & $i & " = PyTuple_GetItem(o, " & $i & ");   /* (lent by o) */"
    else:
      u.add "  " & e.unbox(tt[i], "PyTuple_GetItem(o, " & $i & ")", "out->f" & $i,
        "return -1", n)
  u.add "  return 0;\n}"
  e.protos.add "static PyObject *__ntc_box_" & result & "(" & result & " v);"
  e.protos.add "static int __ntc_unbox_" & result & "(PyObject *o, " & result & " *out);"
  e.bodies.add b.join("\n")
  e.bodies.add u.join("\n")

proc setText(e: var Emitter; n: PNode): string =
  ## `$s` of a set of an enum, as Nim writes it: its members' names, `{A, C}`
  ## (as the translator's); else "".
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv} and n.len == 2 and
      n[1].typ != nil and n[1].typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias}).kind == tySet:
    n = n[1]   # (boxed for `echo`)
  if n.typ == nil: return ""
  let st = n.typ.skipTypes(abstractVarRange + {tyGenericInst, tyAlias})
  if st.kind != tySet: return ""
  let et = st.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  if et.kind != tyEnum or et.n == nil: return ""
  let first = firstOrd(e.conf, et)
  let nbits = toInt64(lastOrd(e.conf, et) - first) + 1
  var names = newSeq[string](nbits)
  for f in et.n:
    if f.kind == nkSym: names[toInt64(f.sym.position - first)] = f.sym.name.s
  var lits: seq[string]
  for it in names: lits.add(if it.len == 0: "NULL" else: cstr(it))
  e.objTmp("__ntc_set_str((unsigned long long)(" & e.expr(n) & "), (const char *const[]){" &
    lits.join(", ") & "}, " & $nbits & ")", n)

proc box(e: var Emitter; t: PType; c: string; n: PNode): string =
  ## A new Python object of the C value `c` (NULL, with an exception set,
  ## when Python has no memory for it).
  case kindOf(t)
  of kInt:
    let ct = e.cType(t, n)
    if ct.startsWith("enum "):
      # (C's enum, which its header may not finish, its values macros: as
      # an integer)
      return "__NTC_FROM_LL((long long)(" & c & "))"
    if t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar:
      return "__NTC_FROM_INT(unsigned char, " & c & ")"   # (0 .. 255, as Nim's)
    "__NTC_FROM_INT(" & ct & ", " & c & ")"
  of kFloat: "PyFloat_FromDouble((double)" & c & ")"
  of kBool: "PyBool_FromLong(" & c & ")"
  of kTuple: "__ntc_box_" & e.tupleHelpers(t, n) & "(" & c & ")"
  of kOther:
    if t.skipTypes({tyGenericInst, tyAlias}).kind == tyTypeDesc:
      return "Py_NewRef(" & e.classObj(t, n) & ")"   # (a class, as a value)
    if isNStr(t):
      return "__ntc_nstr_box(" & c & ")"   # (Python's str of its UTF-8)
    if isCSeq(t):
      # (a seq of C values: a list of its items, as the translator's)
      return "__ntc_seqbox_" & e.seqHelpers(t, n) & "(" & c & ")"
    let tt = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if tt.kind == tyObject and tt.sym != nil and tt.sym.name.s == "HSlice" and
        fromSystem(tt.sym):
      # (system's `a .. b`: Nim's text of it, as its `$` writes it)
      let v = e.cVar(e.cType(t, n))
      e.ln v & " = " & c & ";"
      var names: array[2, string]
      for f in tt.n:
        if f.kind == nkSym and f.sym.name.s in ["a", "b"]:
          names[ord(f.sym.name.s == "b")] = memberName(t, f.sym)
      return "PyUnicode_FromFormat(\"%lld .. %lld\", (long long)" & v & "." & names[0] &
        ", (long long)" & v & "." & names[1] & ")"
    if tt.kind == tySet and e.bigSet(tt) > 0:
      e.fail(n, "a set of " & $e.bigSet(tt) & " bytes as Python's value is not done yet")
    if tt.kind == tySet:
      # (a bit set: its bits, as the translator's unsigned integer)
      return "PyLong_FromUnsignedLongLong((unsigned long long)(" & c & "))"
    if tt.kind == tyArray:
      let item = tt.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias})
      if item.kind == tyEmpty:
        # (`[]`, of nothing, where a Python value is expected: an empty list)
        return "PyList_New(0)"
      if item.kind == tyChar:
        # (a C string in an array: Python's str of it, to its NUL)
        return "PyUnicode_FromString((const char *)" & c & ")"
      if kindOf(item) in {kInt, kFloat, kBool}:
        # (Cython's: a list of the items)
        let len = e.arrayLen(tt, n)
        let r = e.cVar("PyObject *")
        let i = e.cVar("Py_ssize_t")
        let a = e.cVar(e.cType(item, n) & " *")
        e.ln a & " = " & c & ";"
        e.ln r & " = PyList_New(" & $len & ");"
        e.ln "for (" & i & " = 0; " & r & " && " & i & " < " & $len & "; " & i & "++) {"
        e.ln "  PyObject *__it = " & e.box(item, a & "[" & i & "]", n) & ";"
        e.ln "  if (!__it || PyList_SetItem(" & r & ", " & i & ", __it) < 0) Py_CLEAR(" & r & ");"
        e.ln "}"
        return r
      if isPy(item):
        # (`var x: PyList = [y]`: a list of the array's objects, None for
        # one not set)
        let len = e.arrayLen(tt, n)
        let a = e.cVar("PyObject **")
        e.ln a & " = " & c & ";"
        let r = e.cVar("PyObject *")
        e.ln r & " = PyList_New(" & $len & ");"
        e.ln "for (Py_ssize_t __i = 0; " & r & " && __i < " & $len & "; __i++)"
        e.ln "  if (PyList_SetItem(" & r & ", __i, Py_NewRef(" & a & "[__i] ? " & a &
          "[__i] : __ntc_none)) < 0) Py_CLEAR(" & r & ");"
        return r
    if tt.kind == tyCstring or tt.kind == tyPtr and
        tt.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
          {tyChar, tyInt8, tyUInt8}:
      # (a C string: the str of its bytes, which are UTF-8)
      return "PyUnicode_FromString((const char *)" & c & ")"
    e.fail(n, "a `" & typeToString(t) & "` for Python is not done yet")

proc unboxTuple(e: var Emitter; t: PType; o, dst, fail: string; n: PNode): string =
  ## `o` converted into `dst`, a variable that owns a tuple's objects (see
  ## `tupleLocal`): references of its own, its old ones given back.
  if e.seqItems(t).len > 0:
    e.fail(n, "a `" & typeToString(t) & "` that holds a seq, from Python, is not done yet")
  if e.pyItems(t).len == 0: return e.unbox(t, o, dst, fail, n)
  let ct = e.cType(t, n)
  var s = "{ " & ct & " __ntc_tn, __ntc_to = " & dst & "; " &
    e.unbox(t, o, "__ntc_tn", fail, n)
  for p in e.pyItems(t): s.add " Py_XINCREF(__ntc_tn" & p & ");"
  s.add " " & dst & " = __ntc_tn;"
  for p in e.pyItems(t): s.add " Py_XDECREF(__ntc_to" & p & ");"
  s & " }"

proc unbox(e: var Emitter; t: PType; o, dst, fail: string; n: PNode): string =
  ## The statement that converts the object `o` to `dst`, as Cython does,
  ## or does `fail`.
  let ct = e.cType(t, n)
  case kindOf(t)
  of kInt:
    let it = if ct.startsWith("enum "): "long long"
             elif t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind == tyChar:
               "unsigned char"   # (0 .. 255, as Nim's, and as `box` makes it)
             else: ct
    "__NTC_AS_INT(" & it & ", " & o & ", " & dst & ", " & fail & ");"
  of kFloat:
    "{ double __ntc_d = PyFloat_AsDouble(" & o & "); if (__ntc_d == -1 && " &
      "PyErr_Occurred()) " & fail & "; " & dst & " = (" & ct & ")__ntc_d; }"
  of kBool:
    if o.startsWith("(") and o.endsWith(boolObjEnd) and o.count('?') == 1:
      # (one of `boolObj`'s: its C value)
      return dst & " = " & o[1 ..< o.len - boolObjEnd.len] & ";"
    "{ int __ntc_b = PyObject_IsTrue(" & o & "); if (__ntc_b < 0) " & fail &
      "; " & dst & " = __ntc_b; }"
  of kTuple:
    "if (__ntc_unbox_" & e.tupleHelpers(t, n) & "(" & o & ", &" & dst &
      ") < 0) " & fail & ";"
  of kOther:
    if isNStr(t):
      # (of a str only: its UTF-8, a TypeError of another object)
      return "if (__ntc_nstr_unbox(" & o & ", &" & dst & ") < 0) " & fail & ";"
    if isCSeq(t):
      # (of any iterable: a seq of its items, each converted)
      return "if (__ntc_sequnbox_" & e.seqHelpers(t, n) & "(" & o & ", &" & dst &
        ") < 0) " & fail & ";"
    let tt = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    if tt.kind == tyCstring or tt.kind == tyPtr and
        tt.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
          {tyChar, tyInt8, tyUInt8}:
      # (a C string: the object's own bytes, a str's being its UTF-8)
      return "if (!(" & dst & " = (" & ct & ")__ntc_as_cstring(" & o & "))) " & fail & ";"
    if tt.kind == tySet and e.bigSet(tt) == 0:
      # (a bit set: of an integer that has its bits, as `box` makes it)
      return "__NTC_AS_INT(" & ct & ", " & o & ", " & dst & ", " & fail & ");"
    e.fail(n, "a `" & typeToString(t) & "` from Python is not done yet")

proc emitWrapper(e: var Emitter; s: PSym; register = true) =
  ## A def proc's Python function: its arguments parsed and converted as
  ## Cython's are, the C function called, its result boxed. A
  ## `varargs[PyObject]` is `*args` (what follows it is by keyword only, as
  ## after `_: KwOnly`), and a `PyKwargs` is `**kwargs`.
  let name = e.procName(s)
  let w = name.replace("__ntc_f_", "__ntc_w_")
  let t = s.typ
  let line = $e.srcLine(s.info)
  var L: seq[string]
  var names, required, conv, args, seqFrees: seq[string]
  var nposonly, npos, nkwonly = 0
  var kwOnly = false
  var star, starKw = false
  let cls = e.methodClass(s)   # (a method's `self` is the one it is called on)
  let (stat, classMethod) = e.staticOf(s)
  let (pyStat, pyClassMethod) = e.pyStaticOf(s)
  if e.refBoxed(t.returnType):
    e.fail(s.ast, "a `" & typeToString(t.returnType) & "` for Python is not done yet")
  for i in 1 ..< t.n.len:
    let p = t.n[i].sym
    let v = "__ntc_v" & $i
    if i == 1 and pyStat != nil and not pyClassMethod:
      # (a Python class's static method: its class, which Python gives a
      # class method as its first argument)
      L.add "  PyObject *" & v & " = " & pyStat.tyVar & ";"
      args.add v
      continue
    if i == 1 and cls != nil:
      L.add "  PyObject *" & v & " = __ntc_self;"
      args.add v
      continue
    if i == 1 and stat != nil:
      # (a class method's class is the one it is called on; a static
      # method's is its own)
      L.add "  PyObject *" & v & " = " & (if classMethod: "__ntc_self" else: stat.tyVar) & ";"
      args.add v
      continue
    if isMarker(p.typ):
      if typeToString(p.typ) == "KwOnly": kwOnly = true
      else: nposonly = npos
      continue
    if isCSeq(p.typ):
      # (made of the argument, freed as the call ends)
      L.add "  __ntc_seq " & v & " = {0};"
      seqFrees.add "  __ntc_seq_free(&" & v & ");"
    elif (let ss = e.seqItems(p.typ); ss.len > 0):
      # (a tuple's or an object's seqs and strings: made of the argument,
      # freed as the call ends; its objects are the argument's)
      L.add "  " & e.decl(p.typ, v, t.n[i]) & " = {0};"
      for (q, _) in ss: seqFrees.add "  __ntc_seq_free(&" & v & q & ");"
    else: L.add "  " & e.decl(p.typ, v, t.n[i]) & ";"
    args.add v
    let pt = p.typ.skipTypes({tyGenericInst, tyAlias})
    if pt.kind == tyVarargs:
      if not isPy(pt): e.fail(t.n[i], "a `def` proc's `varargs` of C values")
      star = true
      kwOnly = true
      conv.add "  " & v & " = __ntc_va;"
      continue
    if typeToString(p.typ) == "PyKwargs":
      starKw = true
      conv.add "  " & v & " = __ntc_kw;"
      continue
    let o = "__ntc_a[" & $names.len & "]"
    names.add "&" & e.konst('n', p.name.s)
    if kwOnly: inc nkwonly else: inc npos
    let hasDefault = p.ast != nil and p.ast.kind != nkEmpty
    required.add(if hasDefault: "0" else: "1")
    var c: string
    if e.refBoxed(p.typ):
      # (Nim's `ref`, a box of the runtime's: no object Python can make)
      e.fail(t.n[i], "a `" & typeToString(p.typ) & "` from Python is not done yet")
    if isPy(p.typ):
      # (the caller's reference, checked as Cython checks it)
      let (tp, exact) = e.typeTest(p.typ)
      # (None, where the source says `OrNone[T]` or gives None, Python's
      # `T | None`)
      let noneOk = e.orNoneParam(s, p.name.s) or
        hasDefault and p.ast.kind == nkNilLit
      c = (if tp.len > 0: "if (__ntc_argtest(" & o & ", " & tp & ", " & $ord(exact) &
        ", " & (if noneOk: "1" else: "0") & ", " & cstr(p.name.s) & ") < 0) { goto __ntc_Lerr; } " else: "") &
        v & " = " & o & ";"
    else:
      c = e.unbox(p.typ, o, v, "{ goto __ntc_Lerr; }", t.n[i])
    if hasDefault:
      var d = ""
      if isPy(p.typ):
        # (of a literal: a constant, which the module holds)
        var lit = p.ast
        while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
            lit.len == 2: lit = lit[1]
        if lit.kind in nkCallKinds and lit.len == 2 and lit[0].kind == nkSym and
            lit[0].sym.kind == skConverter: lit = lit[1]
        d =
          case lit.kind
          of nkIntLit .. nkInt64Lit:
            if lit.typ != nil and lit.typ.skipTypes(abstractRange).kind == tyBool:
              (if lit.intVal != 0: "Py_True" else: "Py_False")
            else: e.konst('i', $lit.intVal)
          of nkStrLit .. nkTripleStrLit: e.konst('s', lit.strVal)
          of nkNilLit: "Py_None"
          of nkTupleConstr, nkPar:
            if lit.len == 0: e.konst('t', "") else: ""
          of nkSym:
            if lit.sym.kind == skEnumField and lit.typ.skipTypes(abstractRange).kind == tyBool:
              (if lit.sym.position != 0: "Py_True" else: "Py_False")
            else: ""
          else: ""
      if d.len == 0 and isCSeq(p.typ):
        # (`@[]`, `@[1, 2]`: a constant tuple, unboxed as an argument is)
        var lit = p.ast
        while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2:
          lit = lit[1]
        if lit.kind in nkCallKinds and lit.len == 2 and lit[0].kind == nkSym and
            lit[0].sym.name.s == "@":
          lit = lit[1]
        while lit.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and lit.len == 2:
          lit = lit[1]
        if lit.kind == nkBracket:
          var tup = ""
          if lit.len == 0: tup = e.konst('t', "")
          else:
            let items = newNodeI(nkTupleConstr, lit.info)
            for it in lit: items.add it
            tup = e.constTuple(items)
          if tup.len > 0:
            c = "if (" & o & ") { " & c & " } else { " &
              e.unbox(p.typ, tup, v, "{ goto __ntc_Lerr; }", t.n[i]) & " }"
            conv.add "  " & c
            continue
      var str = p.ast   # (a Nim string, given as a str: Python's str of it)
      while str.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv, nkHiddenCallConv} and
          str.len == 2: str = str[1]
      if d.len == 0 and isPy(p.typ) and isNStr(str.typ):
        let saved = e.fn
        let before = e.fn.decls.len
        let sv = e.expr(str)
        if e.fn.decls.len != before:
          e.fail(p.ast, "a default value of a `def` proc's that needs a temporary is not done yet")
        e.fn = saved
        let dv = "__ntc_d" & $i
        L.add "  PyObject *" & dv & " = NULL;"
        seqFrees.add "  Py_XDECREF(" & dv & ");"
        conv.add "  if (" & o & ") { " & c & " } else { " & dv & " = __ntc_nstr_box(" & sv &
          "); if (!" & dv & ") goto __ntc_Lerr; " & v & " = " & dv & "; }"
        continue
      if d.len == 0:
        let saved = e.fn
        let before = e.fn.decls.len
        d = e.expr(p.ast)
        if e.fn.decls.len != before:
          e.fail(p.ast, "a default value of a `def` proc's that needs a temporary is not done yet")
        e.fn = saved
      if isCSeq(p.typ):
        # (a copy of it, which the call owns)
        c = "if (" & o & ") { " & c & " } else if (__ntc_seq_assign(&" & v & ", " & d & ", " &
          e.itemSize(p.typ, t.n[i]) & ") < 0) goto __ntc_Lerr;"
      else: c = "if (" & o & ") { " & c & " } else " & v & " = " & d & ";"
    conv.add "  " & c
  let n = names.len
  let ret = t.returnType
  var head: seq[string]
  head.add "static PyObject **const __ntc_an_" & w[8 .. ^1] & "[] = {" &
    (if n == 0: "NULL" else: names.join(", ")) & "};"
  # (a method of no argument, which Python calls with none, `METH_NOARGS`:
  # nothing to parse, and its own error of an argument given)
  let noArgs = register and cls != nil and stat == nil and n == 0 and not e.run.isCpdef(s) and
    not s.name.s.startsWith("=") and specialName(s).len == 0 and   # (a slot calls those)
    not star and not starKw
  if noArgs:
    head.setLen 0
    head.add "static PyObject *" & w & "(PyObject *__ntc_self, PyObject *__ntc_noarg) {"
  else:
    head.add "static PyObject *" & w & "(PyObject *__ntc_self, PyObject *const *__ntc_args, Py_ssize_t __ntc_nargs, PyObject *__ntc_kwnames) {"
  head.add "  PyObject *__ntc_a[" & $max(n, 1) & "];"
  head.add "  PyObject *__ntc_va = NULL, *__ntc_kw = NULL, *__ntc_res = NULL;"
  let parse = "__ntc_parse(" & cstr(e.shownName(s)) & ", __ntc_args, __ntc_nargs, __ntc_kwnames, __ntc_an_" &
    w[8 .. ^1] & ", " & $nposonly & ", " & $npos & ", " & $nkwonly & ", " &
    cstr(required.join) & ", __ntc_a, " & (if star: "&__ntc_va" else: "NULL") &
    ", " & (if starKw: "&__ntc_kw" else: "NULL") & ") < 0"
  var body = head & L
  if star and not starKw and nkwonly == 0 and '0' notin required.join:
    # (`*args`, of positional arguments only: at once, its tuple of the rest)
    body.add "  if (__ntc_likely(!__ntc_kwnames && __ntc_nargs >= " & $n & ")) {"
    for i in 0 ..< n: body.add "    __ntc_a[" & $i & "] = __ntc_args[" & $i & "];"
    body.add "    __ntc_va = __ntc_nargs > " & $n & " ? __ntc_tuple(__ntc_args + " & $n &
      ", __ntc_nargs - " & $n & ") : Py_NewRef(__ntc_empty_tuple);"
    body.add "    if (__ntc_unlikely(!__ntc_va)) goto __ntc_Lerr;"
    body.add "  } else if (__ntc_unlikely(" & parse & ")) goto __ntc_Lerr;"
  elif star or starKw or nkwonly > 0:
    body.add "  if (" & parse & ") goto __ntc_Lerr;"
  elif noArgs: body.add "  (void)__ntc_noarg; (void)__ntc_a;"
  elif n == 0:
    body.add "  if (__ntc_unlikely((__ntc_kwnames || __ntc_nargs != 0) && " & parse & ")) goto __ntc_Lerr;"
  else:
    # (positional arguments only, a default's missing: at once, as Cython
    # takes them)
    let req = required.join
    var nreq = req.find('0')
    if nreq < 0 or '1' in req[nreq .. ^1]: nreq = n   # (a default before none)
    body.add "  if (__ntc_likely(!__ntc_kwnames && " &
      (if nreq == n: "__ntc_nargs == " & $n
       else: "__ntc_nargs >= " & $nreq & " && __ntc_nargs <= " & $n) & ")) {"
    for i in 0 ..< nreq: body.add "    __ntc_a[" & $i & "] = __ntc_args[" & $i & "];"
    for i in nreq ..< n:
      body.add "    __ntc_a[" & $i & "] = __ntc_nargs > " & $i & " ? __ntc_args[" & $i & "] : NULL;"
    body.add "  } else if (__ntc_unlikely(" & parse & ")) goto __ntc_Lerr;"
  body.add conv
  if e.run.isCpdef(s): args.add "1"
  let call = name & "(" & args.join(", ") & ")"
  let fallible = s.id in e.fallible
  # (an error of the body has its traceback already)
  if ret.isVoid:
    body.add(if fallible: "  if (" & call & " < 0) goto __ntc_Ldone;" else: "  " & call & ";")
    body.add "  __ntc_res = Py_NewRef(Py_None);"
  elif isPy(ret) or s.kind == skIterator:
    body.add "  __ntc_res = " & call & ";"   # (a generator's maker: its object)
  elif isArrayResult(ret):
    # (the struct C returns it in: of numbers, a list of them, as Cython's;
    # of chars, the str of its C string)
    let tt = ret.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    let item = tt.elementType.skipTypes(abstractRange + {tyGenericInst, tyAlias})
    body.add "  { " & e.arrayRet(ret, s.ast) & " __ntc_rs = " & call & ";"
    if fallible: body.add "    if (PyErr_Occurred()) goto __ntc_Ldone;"
    if item.kind == tyChar:
      body.add "    __ntc_res = PyUnicode_FromString((const char *)__ntc_rs.a); }"
    elif kindOf(item) in {kInt, kFloat, kBool}:
      let len = e.arrayLen(tt, s.ast)
      body.add "    Py_ssize_t __i;"
      body.add "    __ntc_res = PyList_New(" & $len & ");"
      body.add "    for (__i = 0; __ntc_res && __i < " & $len & "; __i++) {"
      body.add "      PyObject *__it = " & e.box(item, "__ntc_rs.a[__i]", s.ast) & ";"
      body.add "      if (!__it || PyList_SetItem(__ntc_res, __i, __it) < 0) Py_CLEAR(__ntc_res);"
      body.add "    } }"
    else: e.fail(s.ast, "a `def` proc's `array` result of `" & typeToString(item) &
      "` is not done yet")
  else:
    body.add "  { " & e.decl(ret, "__ntc_r", s.ast) & " = " & call & ";"
    # (a tuple of objects: its references, the proc's result's, given back)
    var drop = ""
    for p in e.pyItems(ret): drop.add " Py_XDECREF(__ntc_r" & p & ");"
    for (p, _) in e.seqItems(ret): drop.add " __ntc_seq_free(&__ntc_r" & p & ");"
    if fallible:
      body.add "    if (" & (case kindOf(ret)
        of kInt, kFloat: "__ntc_r == " & e.castTo(ret, "-1", s.ast) & " && PyErr_Occurred()"
        else: "PyErr_Occurred()") & ") {" & drop & " goto __ntc_Ldone; }"
    body.add "    __ntc_res = " & e.box(ret, "__ntc_r", s.ast) & ";" &
      (if isCSeq(ret): " __ntc_seq_free(&__ntc_r);" else: "") & drop & " }"
  body.add "  goto __ntc_Ldone;"
  if not noArgs or "goto __ntc_Lerr" in body.join("\n"):
    body.add "  __ntc_Lerr:;"
    body.add "  __ntc_traceback(" & cstr(e.shownName(s)) & ", " & line & ");"
  body.add "  __ntc_Ldone:;"
  body.add seqFrees
  body.add "  Py_XDECREF(__ntc_va); Py_XDECREF(__ntc_kw);"
  body.add "  return __ntc_res;"
  body.add "}"
  e.bodies.add body.join("\n")
  if not register: return
  if stat != nil:
    if not classMethod: stat.statics.add pyMethodName(s)
    stat.mdefs.add "  {" & cstr(pyMethodName(s)) & ", (PyCFunction)(void (*)(void))" & w &
      ", METH_FASTCALL | METH_KEYWORDS | " &
      (if classMethod: "METH_CLASS" else: "METH_STATIC") & ", " & docC(e.docOf(s)) & "},"
    return
  if cls != nil:
    cls.mdefs.add "  {" & cstr(s.name.s) & ", (PyCFunction)(void (*)(void))" & w &
      (if noArgs: ", METH_NOARGS, " else: ", METH_FASTCALL | METH_KEYWORDS, ") &
      docC(e.docOf(s)) & "},"
    return
  let doc = e.docK(e.docOf(s))
  # (its name in the module: `=getattr`, `__getattr__` (PEP 562); and in
  # an import cycle, the source's, not the checker's `fIn3`)
  let pyName = e.shownName(s)
  e.defs.add "  {" & w & ", &" & e.konst('n', pyName) & ", &" & e.konst('s', pyName) &
    ", " & (if doc == "NULL": doc else: "&" & doc) & "},"

proc emitGlobal(e: var Emitter; s: PSym) =
  ## A module's variable: zeroed C storage, given its value when the module
  ## starts, in the order the module declares them.
  if sfImportc in s.flags or e.pushedHeader(s).len > 0:
    e.addHeader(s)   # (C's: its header declares it)
    return
  let name = e.globalName(s)
  # (a seq or a string, its items the module's as long as it is loaded)
  e.globals.add "static " & e.decl(s.typ, name, s.ast) & ";"
  if sfExported in s.flags or s.id in e.run.shared:
    # (its address, for the run's other modules)
    e.exports.add ("var " & s.name.s, "  {" & cstr("var " & s.name.s) & ", (void *)&" &
      name & ", " & cstr(e.cType(s.typ, s.ast)) & "},")
  e.push
  if isPyModule(s):
    e.pyModuleVars[name] = s.ast[^1][1].strVal   # (`import py/m`'s module)
  if s.ast != nil and s.ast.kind == nkIdentDefs and s.ast[^1].kind != nkEmpty:
    e.assignInto(name, s.typ, s.ast[^1])
  elif isPy(s.typ): e.setObj(name, e.localDefault(s.typ, s.ast))
    # (Nim's default, as a local's: a `seq[string]`'s, a list, empty)
  e.pop
  if s.ast != nil and s.ast.kind == nkIdentDefs and
      (s.ast[^2].kind == nkEmpty or s.name.s in ["PyDunderAll", "=all"]):
    # (one of no type the translator writes as Python's global, the
    # module's attribute: its C storage too, each value given to both;
    # and `__all__`, of any type)
    e.pyGlobals.incl s.id
    e.mirrorGlobal(s, s.ast)

proc mirrorGlobal(e: var Emitter; s: PSym; n: PNode) =
  ## A Python global's new value, the module's attribute as well.
  let name = e.globalName(s)
  e.push
  let v = if isPy(s.typ): name else: e.objTmp(e.box(s.typ, name, n), n)
  let py = if s.name.s in ["PyDunderAll", "=all"]: "__all__" else: e.sourceName(s.name.s)
  e.chk("PyDict_SetItem(__ntc_d, " & e.konst('n', py) & ", " & v & ") < 0", n)
  e.pop

proc topLevel*(conf: ConfigRef; n: PNode; inWhen = false): PNode =
  ## The first of a module's statements that nimext cannot run yet, or nil:
  ## one in a top-level `when` (where the checker leaves it as it is; one
  ## that is not is in a proc of its own: see `checkFiles`).
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for c in n:
      let r = topLevel(conf, c, inWhen)
      if r != nil: return r
  of nkWhenStmt:
    if not statementsOnly(n):   # (one of statements is a proc's)
      for b in n:
        let r = topLevel(conf, b[^1], true)
        if r != nil: return r
  elif inWhen and n.kind notin topLevelDeclarations: return n

proc genericOf(s: PSym): PSym =
  ## The generic proc that `s` is an instance of, or nil.
  if s.kind in {skProc, skFunc} and sfFromGeneric in s.flags:
    result = s.instantiatedFrom

proc cValueArg(t: PType): bool =
  ## Whether a type argument is C's value: a number, a bool, a character,
  ## an enum, a pointer, or an array, tuple or object of those.
  if t == nil or isPy(t): return false
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias, tyStatic})
  case s.kind
  of tyBool, tyChar, tyInt .. tyUInt64, tyEnum,
     tyPointer, tyCstring, tyPtr, tyUncheckedArray:
    true
  of tyArray: cValueArg(s.elementType)
  of tyTuple:
    for i in 0 ..< s.kidsLen:
      if not cValueArg(s[i]): return false
    true
  of tyObject:
    proc fields(n: PNode): bool =
      if n == nil: return true
      if n.kind == nkSym: return cValueArg(n.sym.typ)
      for i in 0 ..< n.safeLen:
        if n.kind == nkRecCase and i == 0:
          if not fields(n[0]): return false
        elif n[i].kind in {nkOfBranch, nkElse}:
          if not fields(n[i][^1]): return false
        elif not fields(n[i]): return false
      true
    (s.baseClass == nil or cValueArg(s.baseClass)) and fields(s.n)
  else: false

proc holdsPy(t: PType): bool =
  ## Whether a type is, or holds, Python's object (or Nim's string in a
  ## tuple, an object or an array, Python's str there: one alone, or in a
  ## seq, is Nim's).
  if t == nil: return false
  if isPy(t): return true
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias, tyStatic})
  case s.kind
  of tySequence, tyPtr, tyUncheckedArray, tyOpenArray, tyVar:
    holdsPy(s.elementType)
  of tyArray: isPyItem(s.elementType) or holdsPy(s.elementType)
  of tyTuple:
    for i in 0 ..< s.kidsLen:
      if isPyItem(s[i]) or holdsPy(s[i]): return true
    false
  of tyObject:
    proc fields(n: PNode): bool =
      if n == nil: return false
      if n.kind == nkSym: return isPyItem(n.sym.typ) or holdsPy(n.sym.typ)
      for i in 0 ..< n.safeLen:
        if fields(n[i]): return true
      false
    fields(s.n)
  else: false

const libGenerics = ["sum", "prod", "cumsummed", "max", "min", "find",
                     "count", "deduplicate", "floorDiv", "floorMod", "fill", "fillImpl",
                     "zip", "unzip", "addQuoted", "==", "$", "collectionToString", "<", "<=", "clamp", "contains", "^", "cmp", "len"]
  ## Generic procs of Nim's library that nimext compiles from their own Nim,
  ## as instances of the module's: `sum(s)` of a seq of C values. (Others
  ## of the library are Python's, or C that nimext writes itself.)

proc libGeneric(e: Emitter; g: PSym): bool =
  ## Whether `g` is one of `libGenerics`, as Nim's library has it: of a
  ## body, and no magic.
  var m = g.owner
  while m != nil and m.kind != skModule: m = m.owner
  g.magic == mNone and m != nil and
    (g.name.s in libGenerics and m.name.s in ["system", "math", "sequtils", "algorithm", "objectdollar", "dollars"] or
     e.nimSourced(m)) and
    e.homeFile(g) notin e.run.modules and
    g.ast != nil and g.ast.len > bodyPos and g.ast[bodyPos].kind != nkEmpty

proc libProc(e: Emitter; s: PSym): bool =
  ## Whether `s` is a proc of `libModules`, of a body, not generic.
  let m = moduleOf(s)
  s.kind in {skProc, skFunc, skConverter} and not isNewOSError(s) and m != nil and
    (e.nimSourced(m) or
     m.name.s == "math" and s.name.s in ["nextPowerOfTwo", "isPowerOfTwo"] or
     m.name.s == "system" and s.name.s in ["addEscapedChar", "toFloat", "toBiggestFloat", "toInt",
       "toBiggestInt"] or
     m.name.s == "algorithm" and s.name.s == "*") and
    not isAsciiCase(s) and   # (C's own, of a str too: see `callProc`)
    s.magic == mNone and sfImportc notin s.flags and
    e.homeFile(s) notin e.run.modules and not s.isGenericRoutine and
    s.ast != nil and s.ast.len > bodyPos and s.ast[bodyPos].kind != nkEmpty

proc findInstances(e: var Emitter; roots: seq[PNode]) =
  ## The instances of the run's generic procs that the module uses, in
  ## code of its own and in those instances, each a static function of its
  ## own here (as Nim makes them for each module): `instances`. What one of
  ## another module's uses there that the module does not export, it
  ## exports for it (see `shared`).
  var work: seq[(PNode, bool, int)]
    # (and whether it is an instance's, and of which proc of Nim's library)
  for n in roots: work.add (n, false, 0)
  var seen: HashSet[int]
  var at = 0   # (in the order they are found)
  proc walk(e: var Emitter; n: PNode; inst: bool; work: var seq[(PNode, bool, int)];
            seen: var HashSet[int]; lib: int) =
    if n == nil: return
    case n.kind
    of nkSym:
      let s = n.sym
      if s.kind in {skProc, skFunc} and sfBorrow in s.flags and s.ast != nil and
          s.ast.len > bodyPos and s.ast[bodyPos].kind == nkSym:
        # (a `{.borrow.}` proc is the proc it borrows: see the call's)
        e.walk(s.ast[bodyPos], inst, work, seen, lib)
        return
      let g = genericOf(s)
      if g != nil and s.id notin seen and not fromPrelude(g) and
          (e.homeFile(g) in e.run.modules or e.libGeneric(g)) and
          stubOf(e.homeFile(g)).len == 0 and
          not (g.name.s == "contains" and g.typ.n.len == 3 and
               g.typ.n[1].sym.name.s == "a" and g.typ.n[2].sym.name.s == "b" and
               isPy(g.typ.n[1].typ)):
        # (not the checker's `contains` of a class, which Python's `in`
        # asks, of no body: see `callProc`)
        seen.incl s.id
        # (not of a `def` or `cpdef` one, an error of its module's: see
        # `checkGenerics`; nor of Python's objects, an error of this one's)
        if g.hasPragma(["def", "py", "cpdef"]): return
        if g.name.s in ["==", "$", "<", "<=", "contains", "len"] and (fromSystem(g) or moduleOf(g) != nil and
            moduleOf(g).name.s == "dollars") and (s.typ.n.len < 2 or
            s.typ.n[1].typ.skipTypes(abstractInst + {tyAlias}).kind notin {tyTuple, tyObject}) and
            not (g.name.s == "$" and s.typ.n.len == 2 and
                 s.typ.n[1].typ.skipTypes(abstractInst + {tyAlias}).kind != tySet) and
            not (g.name.s == "contains" and s.typ.n.len == 3 and
                 s.typ.n[1].typ.skipTypes(abstractInst + {tyAlias}).kind == tyOpenArray and
                 not holdsPy(s.typ.n[1].typ)):
          # (system's `==` of tuples and objects only: a seq's is C's here;
          # and its `$` of all but a set, whose text is runtime.h's; but
          # its `contains` of an array's or a seq's C values, `x in xs`)
          return
        var bad = ""
        var py = holdsPy(s.typ.returnType)
        for i in 1 ..< s.typ.n.len: py = py or holdsPy(s.typ.n[i].typ)
        for t in e.run.instArgs.getOrDefault(s.id):
          py = py or holdsPy(t)
          if bad.len == 0 and not cValueArg(t) and
              not (e.libGeneric(g) and isCSeq(t) and not isNStr(t)):
            # (a seq of C values passes to one of Nim's library, `find`'s
            # `a`, as to any of the module's procs)
            bad = "a generic proc of `" & typeToString(t) &
              "`, not a C value, is not done yet"
        # (the run's own, of any types: an instance is a proc like another,
        # of Python objects, strings and seqs too)
        if not e.libGeneric(g): bad = ""
        elif g.name.s in ["addQuoted", "==", "$", "collectionToString", "<", "<=", "contains", "find", "cmp", "len"] or
            g.name.s in ["min", "max"] and s.typ.n.len == 2 or   # (of an `openArray`)
            moduleOf(g) != nil and e.nimSourced(moduleOf(g)):
          # (a module's that nimext compiles whole, `std/tables`: of strings
          # and seqs too, as the run's own)
          bad = ""
        elif py: bad = "a generic proc of Python objects is not done yet"
        if bad.len > 0:
          # (one of Nim's library: what nimext writes for it otherwise, as
          # Python's `max(a, b)` of objects)
          if not e.libGeneric(g): e.instanceErrors.add (n, bad)
          return
        e.instances.add s
        unlent(s)
        e.instanceIds.incl s.id
        var src = lib
        if e.libGeneric(g):
          e.libUse[s.id] = if lib == 0: (n, g) else: e.libUse[lib]
          src = s.id
        if s.ast != nil and s.ast.len > bodyPos: work.add (s.ast[bodyPos], true, src)
      elif s.id notin seen and e.libIterator(s):
        # (one of Nim's library's iterators, inlined: what its body uses)
        seen.incl s.id
        e.inlineIters.add s
        if lib != 0: e.libUse[s.id] = e.libUse[lib]
        else: e.libUse[s.id] = (n, s)
        work.add (s.ast[bodyPos], true, s.id)
      elif g == nil and s.id notin seen and isNewOSError(s):
        # (what `raise` makes of it uses `osErrorMsg`: see `raiseStmt`)
        seen.incl s.id
        e.walk(newSymNode(osErrorMsgOf(s), n.info), inst, work, seen, lib)
      elif g == nil and s.id notin seen and e.libProc(s):
        # (one of `libModules`': the module's own, as an instance is)
        seen.incl s.id
        e.instances.add s
        unlent(s)
        e.instanceIds.incl s.id
        e.libUse[s.id] = if lib == 0: (n, s) else: e.libUse[lib]
        work.add (s.ast[bodyPos], true, s.id)
      elif inst and s.kind in {skProc, skFunc, skVar, skLet} and g == nil and
          sfExported notin s.flags and sfImportc notin s.flags and
          (s.kind in {skProc, skFunc} or sfGlobal in s.flags) and
          not fromPrelude(s) and e.homeFile(s) != e.ownFile and
          e.homeFile(s) in e.run.modules:
        e.run.shared.incl s.id   # (another module's, which an instance uses)
    of nkTemplateDef, nkMacroDef: discard
    of nkProcDef, nkFuncDef, nkIteratorDef, nkMethodDef, nkConverterDef:
      if n[genericParamsPos].kind == nkEmpty: e.walk(n[bodyPos], inst, work, seen, lib)
    of nkWhenStmt:
      let b = nimvmElse(n)   # (not what runs when compiling)
      if b != nil: e.walk(b, inst, work, seen, lib)
      else:
        for i in 0 ..< n.safeLen: e.walk(n[i], inst, work, seen, lib)
    else:
      for i in 0 ..< n.safeLen: e.walk(n[i], inst, work, seen, lib)
  while at < work.len:
    inc at
    e.walk(work[at - 1][0], work[at - 1][1], work, seen, work[at - 1][2])

proc prepare*(run: Run; conf: ConfigRef; module: PSym; symbols: seq[PSym];
              modName, ownFile: string;
              lines: Table[string, seq[(string, int)]];
              source: PNode;
              sources: Table[string, seq[string]];
              texts: Table[string, string]): Emitter =
  ## What nimext learns of a module (of the source file `ownFile`, whose
  ## top-level symbols are `symbols`) before any of the run's is written:
  ## its classes, and its procs' calls, of which `settle` then finds those
  ## that may raise. `lines` maps the lines of the checker's copies to the
  ## source's; `texts` are the source files, as the check read them.
  result = Emitter(run: run, conf: conf, module: module, modName: modName,
    ownFile: absPath(ownFile), file: ownFile.extractFilename,
    lines: lines, sources: sources, symbols: symbols,
    foreign: newTable[int, ClassInfo]())
  template e: untyped = result
  for path, text in texts: e.sourceLines[path] = text.splitLines
  let stray = topLevel(conf, source)
  if stray != nil:
    e.fail(stray, "a statement in a top-level `when` is not done yet")
  e.procNameSet.incl "__ntc_f_" & mangle(modName) & "___init"
  # What runs when the module starts, in the order the module has it: its
  # variables' values, and its top-level statements (each in a proc).
  var starts: seq[PSym]
  for s in symbols:
    if s.kind in {skVar, skLet} and sfGlobal in s.flags and
        not isPyClassOf(s.typ) or
        s.kind == skProc and s.name.s.startsWith(topLevelProc):
      starts.add s
  starts.sort(proc (a, b: PSym): int = cmp(a.info.line, b.info.line))
  var procs: seq[PSym]
  for s in symbols:
    if s.kind in {skProc, skFunc, skMethod} and sfImportc notin s.flags and
        sfDispatcher notin s.flags and sfBorrow notin s.flags and   # (see `call`)
        s.magic == mNone and s.ast != nil and s.ast.len > bodyPos and
        not s.isGenericRoutine and s.ast[genericParamsPos].kind == nkEmpty:
      procs.add s
  e.findDeclared(source)
  e.findOrNone(source)
  e.findPyImports(source)
  e.findLiterals(source)
  e.findDocs(source)
  e.findClasses(symbols, source)
  for s in procs:
    let c = e.methodClass(s)
    if c == nil: continue
    case s.name.s
    of "=cinit": c.cinit = s
    of "=init": c.init = s
    of "xdestroy", "=destroy": c.destroy = s
    else: discard
  for s in symbols:
    if s.kind == skIterator and s.hasPragma(["def"]):
      for t in symbols:
        if t.kind == skProc and t.name.s == s.name.s and e.srcLine(t.info) == e.srcLine(s.info):
          e.twinOf[t.id] = s
  var roots: seq[PNode]
  for s in procs & starts:
    if s.kind in {skVar, skLet}: roots.add s.ast
    elif s.ast != nil and s.ast.len > bodyPos: roots.add s.ast[bodyPos]
  for s in symbols:
    if s.kind == skIterator and s.ast != nil and s.ast.len > bodyPos and
        s.ast[genericParamsPos].kind == nkEmpty:
      roots.add s.ast[bodyPos]
  for r in roots: dropFieldChecks(r)
  e.findInstances(roots)
  e.procs = procs
  e.starts = starts
  run.methodProcs.add procs
  e.procs.add e.instances   # (after: no instance is a method)

proc analyze*(e: var Emitter) =
  ## What follows from the run's classes, once `linkClasses` has linked
  ## them: the module's closures, and what its procs call.
  e.classes.sort(proc (a, b: ClassInfo): int = cmp(depth(a), depth(b)))
  e.findClosures(e.procs)
  e.findFallible(e.procs & e.plainNested & e.inlineIters, @[])

proc finish*(e: var Emitter): string =
  ## The C of a module that `prepare` read, once the run is `settle`d.
  let testName = e.konst('n', "__test__")   # (made before the consts are)
  e.fallible = e.run.fallible
  let (symbols, procs, starts) = (e.symbols, e.procs, e.starts)
  let (modName, file) = (e.modName, e.file)
  # (the module's start: an error leaves it, with -1)
  e.fn = Fn(ind: 1, scopes: @[@[]], errLabel: "__ntc_Lerr", full: true)
  e.fn.decls.add "int __ntc_ln = 0;"
  # (a class whose base is another module's is made once that module is
  # imported, after the others: a module of an import cycle finds them)
  var early, late: seq[string]
  for c in e.classes:
    e.classStruct(c)
    var b = c.base
    while b != nil and b.home == e.modName: b = b.base
    if b == nil: early.add e.classInit(c)
    else: late.add e.classInit(c)
  if e.moduleDoc.len > 0:
    e.fn.lines.add "  if (PyDict_SetItem(__ntc_d, " & e.konst('n', "__doc__") & ", " &
      e.konst('s', e.moduleDoc) & ") < 0) return -1;"
  for local, (module, name) in e.pyImports:
    let g = "__ntc_py_" & mangle(local)
    e.globals.add "static PyObject *" & g & ";"
    e.fn.lines.add "  { PyObject *m = PyImport_Import(" & e.konst('n', module) & ");"
    e.fn.lines.add "    if (!m) return -1;"
    e.fn.lines.add "    " & g & " = __ntc_import_from(m, " & e.konst('n', name) & ");"
    e.fn.lines.add "    Py_DECREF(m);"
    e.fn.lines.add "    if (!" & g & ") return -1; }"
  for c in e.pyClasses: e.fn.lines.add e.pyClassInit(c, procs, symbols)
  for s in starts:
    if s.kind == skProc:
      if s.id in e.fallible:
        e.chk(e.procName(s) & "() < 0", s.ast)
      else: e.ln e.procName(s) & "();"
    else: e.emitGlobal(s)
  e.ln "return 0;"
  e.epilogue(true, "<module>", "", "-1")
  var init: seq[string]
  for d in e.fn.decls: init.add "  " & d
  let declared = init.len   # (the start's declarations, before the rest)
  init.add e.fn.lines
  for s in symbols:
    if s.kind == skIterator and s.name.s == "items" and e.methodClass(s) != nil:
      # (a class's: Python's `__iter__`)
      e.emitGenerator(s, e.methodClass(s).name & ".__iter__")
      e.methodClass(s).specials["__iter__"] = s
      continue
    if s.kind == skIterator and s.name.s == "items" and e.pyMethodClass(s) != nil:
      # (a Python class's: its `__iter__`, a function of `self`)
      e.emitGenerator(s, e.pyMethodClass(s).name & ".__iter__", pyclass = true)
      continue
    if s.kind == skIterator and s.hasPragma(["def"]):
      # (a generator: a function of the module's, or a class's method)
      let c = e.methodClass(s)
      e.emitGenerator(s, (if c != nil: c.name & "." else: "") & s.name.s,
        genName = s.name.s)
      e.emitWrapper(s)
      continue
    if s.kind == skIterator and not s.hasPragma(["def"]) and s.ast != nil and
        s.ast.len > bodyPos and s.ast[bodyPos].kind != nkEmpty and
        not s.isGenericRoutine and s.ast[genericParamsPos].kind == nkEmpty and
        not fromPrelude(s) and e.homeFile(s) == e.ownFile:
      # (one of Nim's own iterators: a generator, as the translator makes it,
      # of what it yields as objects)
      let c = e.methodClass(s)
      e.emitGenerator(s, (if c != nil: c.name & "." else: "") & s.name.s,
        genName = s.name.s)
      continue
    if s.id in e.twinOf: continue   # (see `twinOf`)
    if s.kind notin {skProc, skFunc, skMethod} or sfDispatcher in s.flags:
      continue
    if sfImportc in s.flags:
      e.addHeader(s)   # (a C function: its header declares it)
      continue
    if s.magic != mNone or s.ast == nil or s.ast.len <= bodyPos: continue
    if s.isGenericRoutine or s.ast[genericParamsPos].kind != nkEmpty:
      continue   # (made for each use)
    if sfBorrow in s.flags: continue   # (the proc it borrows: see `call`)
    e.emitProc(s)
    for n in e.nested.getOrDefault(s.id): e.emitProc(n)   # (its closures)
    if e.pyMethodClass(s) != nil:
      e.emitWrapper(s, register = false)   # (its class's: see `pyClassInit`)
    elif specialName(s).len > 0 and e.methodClass(s) != nil:
      e.methodClass(s).specials[specialName(s)] = s
      # (what the type's slot calls; the buffer's call the proc itself)
      if specialName(s) notin ["__getbuffer__", "__releasebuffer__"]:
        e.emitWrapper(s, register = false)
    elif e.methodClass(s) != nil and (s.hasPragma(["property"]) or
        s.hasPragma(["def"]) and s.name.s.len > 1 and s.name.s.endsWith("=") and
        s.name.s notin ["[]=", "=init", "=cinit", "=destroy"]):
      e.addProperty(e.methodClass(s), s)
    elif e.pyStaticOf(s)[0] != nil:
      e.emitWrapper(s, register = false)   # (its class's: see `pyClassInit`)
    elif e.staticOf(s)[0] != nil and (s.hasPragma(["def", "py", "cpdef"]) or
        specialName(s).len > 0):
      e.emitWrapper(s)   # (a static or class method of its class's)
    elif s.hasPragma(["def", "py", "cpdef"]) or e.run.isCpdef(s): e.emitWrapper(s)
    elif s.name.s in ["=cinit", "=init"] and e.methodClass(s) != nil:
      e.emitWrapper(s, register = false)   # (what the type's slots call)
  for s in e.instances:
    # (the instances of generic procs it uses: see `findInstances`)
    if s.id in e.innerOf: continue   # (a proc inside one: with it, below)
    e.emitProc(s)
    for n in e.nested.getOrDefault(s.id): e.emitProc(n)
  for c in e.classes: e.emitClass(c)
  # (the other modules' classes it uses, each after its base)
  # (and those that their structs use in turn)
  for c in e.classes: discard e.classOfType(c.t)
  # As Cython does: every class of every module this one imports, however
  # indirectly, is imported as it starts, what a module imports before the
  # module itself. (Modules that import each other in a ring come to rely
  # on that order.)
  var reach, seen: seq[string]
  proc walk(run: Run; m: string; reach, seen: var seq[string]; own: string) =
    if m in seen: return
    seen.add m
    for d in run.deps.getOrDefault(m): walk(run, d, reach, seen, own)
    if m != own: reach.add m
  walk(e.run, e.modName, reach, seen, e.modName)
  for m in reach:
    for c in e.run.classes:
      if c.home == m: discard e.classOfType(c.t)
  var done: HashSet[int]
  while true:
    var more = false
    for (id, c) in e.foreign.pairs.toSeq:
      if id notin done:
        done.incl id
        more = true
        for f in c.fields: discard e.classOfType(f.typ)
    if not more: break
  # (in Cython's order: the bases of its classes, each after its own; then
  # each reached module's, in the order they are reached; then the rest)
  var foreign: seq[ClassInfo]
  proc place(foreign: var seq[ClassInfo]; c: ClassInfo; known: TableRef[int, ClassInfo]) =
    if c in foreign or c.obj.id notin known: return
    if c.base != nil: place(foreign, c.base, known)
    foreign.add c
  for c in e.classes:
    var chain: seq[ClassInfo]
    var b = c.base
    while b != nil:
      if b.obj.id in e.foreign: chain.add b
      b = b.base
    for i in countdown(chain.high, 0): place(foreign, chain[i], e.foreign)
  for m in reach:
    for c in e.run.classes:
      if c.home == m: place(foreign, c, e.foreign)
  var rest = e.foreign.values.toSeq
  rest.sort(proc (a, b: ClassInfo): int = cmp(depth(a), depth(b)))
  for c in rest: place(foreign, c, e.foreign)
  # (the bases of its classes, and theirs, first: with those it makes its
  # own, before it imports any other module, which may import it back and
  # ask for them, as Cython's does)
  var baseIds: HashSet[int]
  for c in foreign:
    if e.classes.anyIt(it.base == c):
      var b = c
      while b != nil and b.obj.id in e.foreign:
        baseIds.incl b.obj.id
        b = b.base
  # (a class of a module that imports this one back, which this one does
  # not derive from, is looked up as it is first used: see `foreignClass`)
  proc reaches(run: Run; m, target: string; seen: var HashSet[string]): bool =
    if m == target: return true
    if m in seen: return false
    seen.incl m
    for d in run.deps.getOrDefault(m):
      if reaches(run, d, target, seen): return true
  var typeImports: seq[(ClassInfo, seq[string])]
  for c in foreign:
    var seen: HashSet[string]
    let lazy = c.obj.id notin baseIds and reaches(e.run, c.home, e.modName, seen)
    typeImports.add (c, e.foreignClass(c, e.classes.anyIt(it.base == c), lazy))
  var litInit: seq[string]
  for name, items in e.literals:
    # (a `Literal[...]` the source names: Python's, as the translator writes it)
    var ks: seq[string]
    for it in items: ks.add e.konst('s', it)
    let v = "__ntc_lit_" & mangle(name)
    litInit.add "  { PyObject *m = PyImport_ImportModule(\"typing\"), *l, *t;"
    litInit.add "    if (!m) return -1;"
    litInit.add "    l = PyObject_GetAttrString(m, \"Literal\"); Py_DECREF(m);"
    litInit.add "    if (!l) return -1;"
    litInit.add "    t = PyTuple_Pack(" & $ks.len & ", " & ks.join(", ") & ");"
    litInit.add "    if (!t) { Py_DECREF(l); return -1; }"
    litInit.add "    " & v & " = PyObject_GetItem(l, t); Py_DECREF(l); Py_DECREF(t);"
    litInit.add "    if (!" & v & " || PyDict_SetItem(__ntc_d, " & e.konst('n', name) & ", " & v &
      ") < 0) return -1; }"
  var o: seq[string]
  o.add "/* Generated by nimext from " & file & "; do not edit. */"
  o.add runtimeH
  for h in e.headers:
    # (a header, or the C code of a `verbatim` push: see `addHeader`)
    o.add (if h[0] == '\1': h[1 .. ^1] else: "#include " & h)
  if e.bundleNames.len > 0:
    o.add "#ifdef NIMEXT_BUNDLE"
    o.add e.bundleNames
    o.add "#endif"
  if e.consts.len > 0:
    var vars: seq[string]
    for v in e.consts.values: vars.add v
    o.add "static PyObject *" & vars.join(", *") & ";"
  o.add e.typeDefs
  o.add e.globals
  o.add e.protos
  o.add e.bodies
  for name, v in e.importedModules:
    o.add "static PyObject *" & v & ";   /* " & name & " */"
  let initAt = o.len
  o.add "static int __ntc_f_" & mangle(modName) & "___init(void) {"
  o.add init[0 ..< declared]
  o.add early
  # (the run's other modules: each as the first class it has that this one
  # uses is asked for, a base before what derives from it, as Cython's;
  # then the others, before what it calls of them)
  var imported: HashSet[string]
  let mods = e.importedModules
  proc importOf(o: var seq[string]; name: string) =
    if name in imported: return
    imported.incl name
    let v = mods[name]
    o.add "  " & v & " = PyImport_ImportModule(" & cstr(name) & ");"
    o.add "  if (!" & v & ") return -1;"
  # (each a table's rows, which import a module as its first class is
  # asked for: made at the end, once what the module uses is known)
  var tableRows: seq[seq[(ClassInfo, string)]]
  proc typeTable(o: var seq[string]; rows: seq[(ClassInfo, string)]) =
    if rows.len == 0: return
    tableRows.add rows
    o.add "\x00types" & $tableRows.len
  var rows: seq[(ClassInfo, string)]
  for (c, lines) in typeImports:
    if c.obj.id in baseIds:
      imported.incl c.home
      rows.add (c, lines.join("\n"))
  o.typeTable(rows)
  o.add late
  rows = @[]
  for (c, lines) in typeImports:
    if c.obj.id notin baseIds:
      imported.incl c.home
      rows.add (c, lines.join("\n"))
  o.typeTable(rows)
  for name in e.importedModules.keys.toSeq: o.importOf(name)
  o.add e.importInits
  o.add litInit
  o.add init[declared .. ^1]
  o = o[0 .. initAt] & pruneDead(o[initAt + 1 .. ^1])
  o.add "}"
  o.add "static __ntc_const __ntc_consts[] = {"
  for d in e.constDefs: o.add "  " & d
  o.add "  {NULL, 0, NULL, 0}\n};"
  # (sorted by name, as an importer looks a name up)
  e.exports.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))
  o.add "static const __ntc_xport __ntc_exports[] = {"
  for (_, row) in e.exports: o.add row
  o.add "  {NULL, NULL, NULL}\n};"
  if e.defs.len > 0:
    o.add "static const __ntc_fdef __ntc_fdefs[] = {"
    o.add e.defs
    o.add "  {NULL, NULL, NULL, NULL}\n};"
  o.add "static int __ntc_exec(PyObject *__ntc_module) {"
  o.add "  if (__ntc_start(__ntc_module, " & cstr(file) & ") < 0) return -1;"
  o.add "  if (__ntc_make_consts(__ntc_consts) < 0) return -1;"
  for line in e.seqInits: o.add "  " & line
  # (exports first: a module of an import cycle finds them as it starts)
  o.add "  if (__ntc_export(__ntc_exports, " & $e.exports.len & ") < 0) return -1;"
  # (its functions, before its body, which may use one, as Python's has
  # them by then)
  if e.defs.len > 0: o.add "  if (__ntc_defs(__ntc_fdefs) < 0) return -1;"
  # (Cython's `__test__`, of the docstrings with examples, by their names)
  o.add "  { PyObject *t = PyDict_New(); if (!t) return -1;"
  for l in e.autoTests: o.add "    " & l
  o.add "    if (PyDict_SetItem(__ntc_d, " & testName &
    ", t) < 0) { Py_DECREF(t); return -1; }"
  o.add "    Py_DECREF(t); }"
  o.add "  if (__ntc_f_" & mangle(modName) & "___init() < 0) return -1;"
  o.add "  return 0;\n}"
  let short = modName.split('.')[^1]
  o.add "#ifdef Py_TARGET_ABI3T"
  o.add "PyABIInfo_VAR(__ntc_abi);"
  o.add "static PySlot __ntc_module_slots[] = {"
  o.add "  PySlot_STATIC_DATA(Py_mod_name, " & cstr(modName) & "),"
  o.add "  PySlot_DATA(Py_mod_abi, &__ntc_abi),"
  o.add "  PySlot_FUNC(Py_mod_exec, __ntc_exec),"
  o.add "  PySlot_DATA(Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED),"
  o.add "  PySlot_DATA(Py_mod_gil, Py_MOD_GIL_NOT_USED),"
  o.add "  PySlot_END\n};"
  o.add "PyMODEXPORT_FUNC PyModExport_" & short & "(void) { return __ntc_module_slots; }"
  o.add "#else"
  # Below 3.15 (PySlot/PyModExport are 3.15's, PEP 793): a classic multi-
  # phase module, as Cython's own are, so a bundle that links many modules
  # into one binary finds this one by PyInit_<short>, renamed per module
  # (NIMEXT_NO_PYINIT_EXPORT keeps the rest unexported, as Cython's
  # CYTHON_NO_PYINIT_EXPORT does), the same way it finds Cython's.
  o.add "static PyModuleDef_Slot __ntc_module_slots[] = {"
  o.add "#ifdef Py_mod_multiple_interpreters"
  o.add "  {Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED},"
  o.add "#endif"
  o.add "#ifdef Py_mod_gil"
  o.add "  {Py_mod_gil, Py_MOD_GIL_NOT_USED},"
  o.add "#endif"
  o.add "  {Py_mod_exec, __ntc_exec},"
  o.add "  {0, NULL}\n};"
  o.add "static struct PyModuleDef __ntc_module_def = {"
  o.add "  PyModuleDef_HEAD_INIT, " & cstr(modName) & ", NULL, 0, NULL, __ntc_module_slots};"
  o.add "#ifdef NIMEXT_NO_PYINIT_EXPORT"
  o.add "#define __NTC_PYINIT PyObject *"
  o.add "#else"
  o.add "#define __NTC_PYINIT PyMODINIT_FUNC"
  o.add "#endif"
  o.add "__NTC_PYINIT PyInit_" & short & "(void) { return PyModuleDef_Init(&__ntc_module_def); }"
  o.add "#undef __NTC_PYINIT"
  o.add "#endif"
  # (None is immortal: a reference to it is no call; see `__NTC_SET`)
  # The tables of the other modules' classes: a class the module names
  # nowhere is not imported, only its module, which another module of an
  # import ring may rely on being imported by then (Cython imports them
  # all, but has a module cimport only what it uses).
  var used: HashSet[string]
  for line in o.join("\n").splitLines:
    if line.startsWith("static PyObject *__ntc_T_") or
        line.startsWith("static Py_ssize_t __ntc_off_") or
        line.startsWith("#define __ntc_D_") or line.startsWith("static void *__ntc_vti_") or
        line.startsWith("#define __ntc_T_") or line.startsWith("#define __ntc_off_") or
        line.startsWith("#define __ntc_LZ_"):
      continue   # (a class's own declarations)
    var at = line.find("__ntc_")
    while at >= 0:
      var b = at + 6
      while b < line.len and line[b] in {'a'..'z', 'A'..'Z', '0'..'9', '_'}: inc b
      let id = line[at ..< b]
      for pre in ["__ntc_T_", "__ntc_D_", "__ntc_vti_", "__ntc_off_"]:
        if id.startsWith(pre): used.incl id[pre.len .. ^1]
      at = line.find("__ntc_", b)
  var tables: seq[string]
  var reached: HashSet[string]
  for i, rows in tableRows:
    var kept: seq[string]
    for (c, class) in rows:
      let row = "  {&" & e.importedModules[c.home] & ", " & cstr(c.home) & ", "
      if c.mang in used:
        tables.add class
        kept.add row & "&__ntc_tc_" & c.mang & "},"
      elif c.home notin reached: kept.add row & "NULL},"
      reached.incl c.home
    let at = o.find("\x00types" & $(i + 1))
    let t = "__ntc_types" & $(i + 1)
    if kept.len == 0: o.delete(at)
    else:
      tables.add "static const __ntc_timport " & t & "[] = {\n" & kept.join("\n") & "\n};"
      o[at] = "  if (__ntc_import_types(" & t & ", " & $kept.len & ") < 0) return -1;"
  o = o[0 ..< initAt] & tables & o[initAt .. ^1]
  o.join("\n").replace("Py_NewRef(Py_None)", "Py_None") & "\n"

include rules
