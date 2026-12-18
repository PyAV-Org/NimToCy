## Nim syntax tree -> Cython pure-Python module (`.py`) + declarations (`.pxd`).
##
## The translation is syntax directed. A first pass collects every
## module-level declaration (imports, types, procs, globals) so that names can
## be resolved regardless of declaration order; a second pass emits code.
## Lightweight type tracking (declared types of locals, params, fields and
## proc results) drives the choices Nim makes with its type checker:
## `nil` vs `cython.NULL`, bitwise vs logical `and`, typed loop counters, ...

import std/[math, strutils, tables, sets, sequtils, algorithm, os, osproc, hashes,
  times]
import compiler/[ast, idents, renderer]
import ./parse, ./types

type
  TranslateError* = object of CatchableError

  SymKind = enum
    syVar, syParam, syConst, syProc, syMethod, syType, syField, syEnumField

  ProcFlavor = enum
    pfCdef = "cdef", pfCpdef = "cpdef", pfDef = "def"

  Sym = ref object
    kind: SymKind
    outName: string        ## spelling in the generated code
    typ: CyType            ## value type, or return type for procs
    params: seq[CyType]
    flavor: ProcFlavor
    exported: bool         ## fields: declared `name*`
    hidden: bool           ## a field or proc another module does not export
    discardable: bool      ## procs: `{.discardable.}`, the result may be dropped
    owner: string          ## fields: the class declaring it
    immutable: string      ## "a `let`", "a loop variable"; "" if mutable
    strChar: bool          ## a loop variable over a str: its character
    isIter: bool           ## procs: an iterator, whose `typ` is what it yields
    hasRaises: bool        ## procs: `{.raises: [...].}` given
    raises: seq[string]    ## procs: its exceptions, by Python name
    isExtern: bool         ## procs: an imported C function, which raises nothing
    sinks: seq[bool]       ## procs: which of `params` are `sink`
    sinkNames: seq[string] ## procs: the `sink` parameters' names, normalized
    lentRet: bool          ## procs: returns `lent T`, a location, not a copy
    outs: seq[int]         ## procs: which of `params` are `var` of a Python
                           ## type, whose new values the proc gives back
    sink: bool             ## parameters: `sink T`, the proc's own value
    cursor: bool           ## locals: `{.cursor.}`, which borrows its value
    info: ProcInfo         ## procs of this module: for their inferred effects

  ParamKind = enum
    pkNormal, pkVarargs, pkKwargs, pkKwOnly, pkPosOnly

  Param = object
    name: string
    typ: CyType
    default: PNode
    kind: ParamKind
    sink: bool             ## `sink T`: the proc takes the value over

  Effect = object
    ## Something in a proc's body that may raise: `names`, or whatever the
    ## proc `callee` may raise; `caught` are the exceptions handled around it
    ## (one list per enclosing `try`, "*" for a bare `except`).
    names: seq[string]
    callee: Sym
    node: PNode
    why: string
    caught: seq[seq[string]]

  GcUse = object
    ## A use, in a proc, of its parameter `param` (a Python object) that
    ## matters when the proc runs as the object is being freed (in or under
    ## `=destroy`): reading `field`, a Python object, or passing it to
    ## `callee` as argument `arg`, or to code NimToCy can't follow (`escapes`).
    param: int
    node: PNode
    field: Sym
    callee: Sym
    arg: int
    escapes: bool

  ProcInfo = ref object
    twin: string             ## a `def` proc of a class: the cdef function
                             ## Nim's calls go to (static dispatch)
    isTwin: bool             ## that cdef function itself
    hasRaises: bool          ## `{.raises: [...].}` given
    raisesFrom: string       ## the overridden method it inherits them from
    raises: seq[string]      ## its exceptions, by Python name
    effects: seq[Effect]     ## recorded while the body was translated
    analyzed: bool           ## `effects` are known
    escapes: seq[(string, int)]  ## exception -> index in `effects` of its cause
    node: PNode
    name: string           ## output name
    nimName: string        ## as declared (`=eq` reads back as `__eq__`)
    exported: bool
    isMethod: bool
    owner: string          ## class (normalized) for methods
    flavor: ProcFlavor
    inline, nogil, noexcept, withGil: bool
    borrowed: bool         ## extern: `{.borrowed.}`, its object result not
                           ## the caller's (a `PyObject *`, cast as called)
    params: seq[Param]
    ret: CyType
    sym: Sym
    extern: Extern
    varargs: bool
    isIter, isProperty, isSetter, isStatic, isClassMethod: bool
    exceptval: PNode       ## `{.exceptval: v.}` / `{.exceptvalCheck: v.}`
    exceptCheck: bool
    decorators: seq[string]  ## Python decorator lines, in order
    autoRet: bool          ## `: auto` -- no annotation
    lentRet: bool          ## `: lent T` -- returns a location, not a copy
    gcUses: seq[GcUse]     ## recorded while the body was translated
    outs: seq[int]         ## its `var` parameters of Python types (indices)

  ObjKind = enum okClass, okStruct, okEnum, okAlias

  Extern = ref object
    ## An `importc` declaration: lives in a `cdef extern from` block.
    header: string         ## "" -> `cdef extern from *`
    cname: string          ## C spelling, "" when it equals the Nim name
    keyword: string        ## types: "struct", "union", "enum" or "" (typedef)

  ExternVar = object
    name, cname: string
    typ: CyType

  ExternItemKind = enum eiType, eiProc, eiVar
  ExternItem = object
    header: string
    verbatim: string
    node: PNode            ## for source ordering
    case kind: ExternItemKind
    of eiType: ti: TypeInfo
    of eiProc: info: ProcInfo
    of eiVar: v: ExternVar

  TypeInfo = ref object
    kind: ObjKind
    name: string           ## output name
    node: PNode
    typ: CyType
    base: string           ## parent class (normalized), "" if none
    fields: OrderedTable[string, Sym]  ## normalized -> field
    fieldVis: Table[string, string]    ## normalized -> "public"/"readonly"/""
    methods: seq[ProcInfo]
    doc: string
    extern: Extern
    foreign: bool          ## declared by an imported module
    module: string         ## foreign: its module, dotted (`av.frame`)
    exported: bool         ## `Name*`: declared in the .pxd
    pyclass: bool          ## `{.pyclass.}`: a plain Python class
    final, anonymous, cpdefEnum, incomplete: bool
    storage: string        ## an enum's `{.size.}`: the C integer it is kept
                           ## in (its values a nameless `cdef enum`); ""
    noGcClear: bool        ## `@cython.no_gc_clear`: the GC leaves its fields
    pragmas: seq[PNode]    ## the type's own pragma list, in order
    fieldDocs: Table[string, string]
    union: seq[CyType]     ## `type X = A | B`: the alternatives of a type alias
    attrs: seq[PNode]      ## pyclass: nkIdentDefs of class attributes
    pyBases: seq[PNode]    ## pyclass: bases
    verbatim: string       ## extern: C code for `cdef extern from *: """..."""`

  Hoisted = object
    name: string
    typ: CyType            ## nil: untyped Python local (never emitted)
    origin: string         ## the Nim name it is of (normalized; "" for a temp)

  Target = ref object
    ## What a `break` or `continue` may leave: a loop, or a `block`.
    label: string          ## a block's, normalized; "" if none
    isBlock: bool
    looped: bool           ## a Python loop: a Nim loop, or a block written
                           ## `while True:` since a `break` leaves it
    flag: string           ## a block's: set by a `break` inside an inner loop
    skipFlag: string       ## a block's: set by a `continue` that passes it
    after: seq[string]     ## what follows it: the flags to act on

  FnState = object
    active: bool
    targets: seq[Target]   ## the loops and blocks around the statement
    decls: seq[Hoisted]
    noneInit: HashSet[string]  ## hoisted locals that start as None
    used: HashSet[string]
    globals: HashSet[string]   ## names declared `global`
    assignedGlobals: seq[string]
      ## the module's variables the proc assigns, which Python must be
      ## told are global
    assignedNonlocals: seq[string]
      ## and an enclosing proc's (a closure's): `nonlocal`
    ret: CyType
    usesResult: bool
    tmpCounter: int
    closed: HashSet[string]
      ## locals (normalized) whose block has ended: out of scope in Nim,
      ## though Python would still see them
    outs: seq[string]          ## its `var` parameters of Python types, which
                               ## each `return` gives back
    outOk: seq[PNode]          ## the values that may be such a call
    outTemps: seq[string]      ## the results of those calls, held
    stmtInd: int               ## the indent of the statement translated
    paramDepth: int            ## `scopes.len` with the parameters' scope
    effects: seq[Effect]       ## what may raise in the body
    catching: seq[seq[string]] ## exceptions caught by the enclosing `try`s
    handling: seq[seq[string]] ## exceptions of the enclosing `except` branches
    muted: int                 ## > 0: effects are vouched for
    skip: seq[PNode]           ## nodes whose own effects are not counted
    paramSyms: seq[Sym]        ## the parameters, by index
    body: PNode                ## the proc's body, for where a value is last read
    lentRet: bool              ## the proc returns `lent T`
    gcUses: seq[GcUse]
    gcOk: seq[PNode]           ## parameter uses that don't count (`p == nil`)
    gcGuards: seq[(string, int)]
      ## fields known not to be None here (`p.f`, as rendered), and the
      ## depth of the scope that knows it

  Iface = ref object
    ## What an imported module declares (for typing only).
    types: Table[string, TypeInfo]
    globals: Table[string, Sym]
    ctProcs: OrderedTable[string, PNode]
      ## `{.compileTime.}` procs and templates of static parameters, which
      ## an importer's Nim evaluates
    deps: seq[string]      ## the files of the modules it imports
    loading: bool          ## still being collected (seen so in an import cycle)
    errors: seq[string]    ## what is wrong in it (an importer fails with it)
    entryBound: bool
      ## Built from a half-collected module of an import cycle, so what it
      ## holds depends on the file the translation started from.

  BuildKind = enum bkNone, bkList, bkSet, bkDict

  Fusable = object
    ## A list (set, dict) made empty, then filled by the loop that follows:
    ## the two as one statement, a comprehension.
    name: string           ## normalized
    kind: BuildKind
    declared: bool         ## by a `var` or `let`, not an assignment
    stmt: PNode

  Translator* = object
    filename: string
    fused: HashSet[pointer]    ## the list comprehensions made of loops
    fusable: Table[pointer, Fusable]  ## by a list's first statement
    loaded: seq[string]        ## the files of the modules it imports
    sourceLines: seq[string]   ## the file's lines, read when first needed
    dir: string                        ## directory of the input file
    searchPaths: seq[string]
    modules: Table[string, Iface]      ## import alias -> interface
    foreignTypes: Table[string, TypeInfo]  ## unqualified, any imported module
    includes: seq[string]              ## `include x` -> `include "x.pxd"`
    errors: seq[(int, int, string)]   ## line, column, message
    globals: Table[string, Sym]
    types: Table[string, TypeInfo]
    typeOrder: seq[TypeInfo]
    procs: seq[ProcInfo]
    qualified: Table[string, string]   ## from-imported name -> "lib.Name"
    fnPtrTypedefs: HashSet[string]
    ctProcs: OrderedTable[string, PNode]
      ## `{.compileTime.}` procs and templates of static parameters:
      ## evaluated by Nim, never emitted
    ctCache: Table[string, string]   ## call source -> Python literal
    defines*: seq[string]   ## `-d:name[=value]`, for `when defined(name)`
    slotDocs: bool   ## a special method's docstring may be unused C
    whenDecls: seq[PNode]
      ## module-level consts and `{.compileTime.}` procs seen so far, which
      ## a `when` condition may use
    walrusSym: Sym                   ## `(var x = v; expr)`: x, until its
    walrusValue: string              ## first use in expr, which is `(x := v)`
      ## `let f_t = cython.typedef("int (*f_t)(void *)")`: function pointers
    moduleAliases: HashSet[string]
    pyValues: HashSet[string]
      ## normalized names of Python values a type may name: module-level
      ## variables (`let T = Literal[...]`) and names imported from `py/`
    literalNames: HashSet[string]    ## those of `let T = Literal[...]`
    pyImports, cimportsPy, cimportsPxd: seq[string]
    stdImports: seq[string]
      ## `import std/m` of Nim's library: the compile-time scripts have them
    stdNames: HashSet[string]
      ## normalized names of Nim's library this module imports, which the
      ## translator gives Python (`toUpperAscii` of `std/strutils`)
    helpers: OrderedTable[string, string]
      ## module-level functions the translation calls, by name
    seqItems: OrderedTable[string, CyType]
      ## Nim's `seq[T]` of a C type, by its class's name: `_ntc_Seq_long`
    importedProcs: Table[string, (string, string, string)]
      ## from-imported proc -> (its line's start in cimportsPy, name, module)
    overloads: Table[string, seq[Sym]]
      ## Nim overloads across modules: every `f` this module sees, each
      ## under its own Python name (an imported one as `module_f`)
    pxdExports: HashSet[string]        ## `export`ed cimported names
    targets: HashSet[pointer]
      ## the nodes assigned to: a property there is its setter's
    twinImports: OrderedTable[string, OrderedSet[string]]
      ## module -> the cdef functions of its classes' def procs called here
    scopes: seq[Table[string, Sym]]
    fn: FnState
    lines: seq[string]                 ## current .py output buffer
    pushed: seq[Table[string, PNode]]  ## `{.push.}` pragmas per top-level stmt
    externs: seq[ExternItem]           ## in source order
    externNodes: seq[PNode]            ## top-level var sections of externs
    pxdGlobals: seq[(string, CyType)]  ## exported typed module variables
    lastProc: ProcInfo                 ## set by collectProc
    analyzed: seq[ProcInfo]            ## procs whose effects were recorded
    cNames: Table[string, string]
    cModules: Table[string, string]
      ## alias of a cimported module without a Nim interface -> its root
    floatsUsed: HashSet[string]   ## `INFINITY`, `NAN`, as translated
    cpuEndianUsed: bool   ## `cpuEndian`: needs `PY_BIG_ENDIAN` (Python.h)
    pyPaths: Table[string, string]
      ## the names `import py/m` and `from py/m import f` give, normalized:
      ## `m` and `m.f`, which `fastCall` knows
    fnPtrChecks: seq[(PNode, Sym, seq[string])]
      ## a proc taken as a function pointer whose type lists these raises
      ## names cimported from a module without a Nim interface (`libc`,
      ## `cpython`): C functions and constants, taken not to raise

  TranslateResult* = object
    py*: string
    pxd*: string                       ## empty when nothing to declare

const
  pyKeywords = ["False", "None", "True", "and", "as", "assert", "async",
    "await", "break", "class", "continue", "def", "del", "elif", "else",
    "except", "finally", "for", "from", "global", "if", "import", "in", "is",
    "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try",
    "while", "with", "yield", "cdef", "cpdef", "cimport", "ctypedef"]

  exceptionNames = {"CatchableError": "Exception", "Defect": "Exception",
    "IndexDefect": "IndexError", "OverflowDefect": "OverflowError",
    "DivByZeroDefect": "ZeroDivisionError", "AssertionDefect": "AssertionError",
    "RangeDefect": "ValueError", "NilAccessDefect": "AttributeError",
    "ObjectConversionDefect": "TypeError", "IOError": "IOError",
    "OSError": "OSError", "ValueError": "ValueError", "KeyError": "KeyError",
    "EOFError": "EOFError", "Exception": "Exception",
    # (Nim's other defects: `Exception`, as `Defect` is, and as nimc's are)
    "FieldDefect": "Exception", "AccessViolationDefect": "Exception",
    "ReraiseDefect": "Exception", "StackOverflowDefect": "Exception",
    "OutOfMemDefect": "Exception", "DeadThreadDefect": "Exception",
    "ArithmeticDefect": "Exception", "FloatingPointDefect": "Exception",
    "FloatInvalidOpDefect": "Exception", "FloatDivByZeroDefect": "Exception",
    "FloatOverflowDefect": "Exception", "FloatUnderflowDefect": "Exception",
    "FloatInexactDefect": "Exception"}

  binOps = {"+": ("+", 9), "-": ("-", 9), "*": ("*", 10), "/": ("/", 10),
    "div": ("//", 10), "mod": ("%", 10), "&": ("+", 9), "shl": ("<<", 8),
    "shr": (">>", 8), "==": ("==", 4), "!=": ("!=", 4), "<": ("<", 4),
    "<=": ("<=", 4), ">": (">", 4), ">=": (">=", 4), "in": ("in", 4),
    "notin": ("not in", 4), "is": ("is", 4), "isnot": ("is not", 4),
    "**": ("**", 12), "|": ("|", 5)}.toTable

  augOps = {"+=": "+=", "-=": "-=", "*=": "*=", "/=": "/=", "&=": "+="}.toTable

  atomPrec = 100

  mathFuncs = {"sqrt": "sqrt", "cbrt": "cbrt", "ln": "log", "log10": "log10",
    "log2": "log2", "exp": "exp", "sin": "sin", "cos": "cos", "tan": "tan",
    "sinh": "sinh", "cosh": "cosh", "tanh": "tanh", "arcsin": "asin",
    "arccos": "acos", "arctan": "atan", "arcsinh": "asinh",
    "arccosh": "acosh", "arctanh": "atanh", "erf": "erf", "erfc": "erfc",
    "gamma": "tgamma", "lgamma": "lgamma", "floor": "floor", "ceil": "ceil",
    "trunc": "trunc", "round": "round", "arctan2": "atan2", "hypot": "hypot",
    "pow": "pow"}.toTable
    ## std/math's procs of a float that are C's (`<math.h>`, `libc.math` to
    ## Cython), by Nim's name: Nim imports each so, and its `float32`
    ## overload the `f` one (`sqrtf`)
  stdProcs = {"strutils": @["toUpperAscii", "toLowerAscii"],
    "math": toSeq(mathFuncs.keys),
    "algorithm": @["sorted", "reversed", "sort", "reverse", "isSorted",
      "lowerBound", "upperBound", "binarySearch"]}.toTable
    ## the procs of Nim's library the translator gives Python, by module:
    ## each only where its module is imported, as in Nim

# ---------------------------------------------------------------------------
# helpers

proc norm(s: string): string = nimIdentNormalize(s)

proc staticDef(info: ProcInfo; owner: TypeInfo): bool =
  ## Whether `info`, a proc of the class `owner`, is a `def` (or a
  ## property's getter or setter) that Nim's calls dispatch statically, to
  ## a cdef function of its body: not an iterator, static or class method,
  ## special method, or one
  ## that takes `*args` or keyword-only arguments, which Cython's cdef
  ## functions can't.
  owner != nil and not owner.pyclass and not owner.foreign and
    info.flavor == pfDef and info.extern == nil and
    not (info.isIter or info.isStatic or info.isClassMethod) and
    not (info.name.startsWith("__") and info.name.endsWith("__")) and
    info.decorators.allIt(it in ["@property", "@" & info.name & ".setter"]) and
    info.params.allIt(it.kind == pkNormal)

proc fail(t: var Translator; n: PNode; msg: string) =
  let (line, col) = if n != nil: (lineOf(n), colOf(n)) else: (0, 0)
  let where =
    if n != nil: t.filename & "(" & $line & ", " & $col & ")"
    else: t.filename
  t.errors.add (line, col, where & " Error: " & msg)

proc safeName(s: string): string =
  if s in pyKeywords: s & "_" else: s

const pyBinaryOps = ["add", "sub", "mul", "matmul", "truediv", "floordiv",
  "mod", "divmod", "pow", "lshift", "rshift", "and", "or", "xor"]

const pyHooks = @[
  # attributes
  "name", "qualname", "module", "doc", "dict", "class", "bases", "mro",
  "slots", "annotations", "file", "all", "version", "wrapped", "self", "func",
  "traceback", "cause", "context", "weakref",
  # making an object, and its class
  "init", "new", "init_subclass", "set_name", "class_getitem",
  "instancecheck", "subclasscheck",
  # attributes and descriptors
  "getattr", "getattribute", "setattr", "delattr", "dir", "get", "set",
  "delete",
  # calls, `with`, iteration and containers
  "call", "enter", "exit", "iter", "next", "reversed", "len", "length_hint",
  "getitem", "setitem", "delitem", "missing", "contains",
  "await", "aiter", "anext", "aenter", "aexit",
  # comparing, hashing, conversions
  "eq", "ne", "lt", "le", "gt", "ge", "hash", "bool", "repr", "str", "format",
  "bytes", "fspath", "sizeof", "index", "int", "float", "complex", "round",
  "trunc", "floor", "ceil", "neg", "pos", "abs", "invert",
  # pickling
  "reduce", "reduce_ex", "getstate", "setstate", "getnewargs",
  "getnewargs_ex",
  # buffers: Cython's protocol, Python 3.12's, and DLPack
  "getbuffer", "releasebuffer", "buffer", "release_buffer", "dlpack",
  "dlpack_device"] & @pyBinaryOps & pyBinaryOps.mapIt("r" & it) &
  pyBinaryOps.filterIt(it != "divmod").mapIt("i" & it)
  ## Python's special names: `=lt` is `__lt__`, and so on. (`=cinit`,
  ## `=destroy` and `=del` are a class's own, and are recognised where a proc
  ## is collected: `=del` is `__delitem__` with a key and `__del__`, the
  ## finalizer, without.)

const classHooks = ["cinit", "destroy", "del"]
  ## `=x` names a class's proc recognises, though they are no `__x__`

const nimHooks = ["copy", "sink", "dup", "wasmoved", "trace", "deepcopy"]
  ## Nim's own hooks (normalized), which have no runtime here

const cmpOps = ["==", "!=", "<", "<=", ">", ">=", "in", "notin", "is", "isnot",
  "of"]

proc excName(t: var Translator; n: PNode): string
proc excIsA(t: Translator; e, base: string): bool
proc pyValue(t: var Translator; n: PNode): bool
proc namesType(t: var Translator; n: PNode): bool
proc dotConversion(t: var Translator; n: PNode): CyType
proc qualifiedSym(t: Translator; name: string): Sym
proc note(t: var Translator; n: PNode; names: seq[string]; why: string;
          callee: Sym = nil)
proc noteIter(t: var Translator; iter: PNode)
proc noteSym(t: var Translator; n: PNode; s: Sym; why: string)
proc setterOf(t: var Translator; target: PNode): Sym
proc surelyPython(t: var Translator; n: PNode): bool
proc fusedWith(t: var Translator; n: seq[PNode]; i: int; generators = true): (PNode, int)
proc stmtSeq(t: var Translator; n: seq[PNode]; ind: int; tail: bool)
proc cValue(t: var Translator; n: PNode): bool
proc noteConvert(t: var Translator; n: PNode; expected: CyType)
proc strPart(t: var Translator; n: PNode): string

const floatConsts = [("Inf", "INFINITY"), ("NegInf", "(-INFINITY)"),
                     ("NaN", "NAN")]
  ## Nim's float constants, as `libc.math`'s (cimported when used)

const endianLits = [("littleEndian", "0"), ("bigEndian", "1")]
  ## `Endianness`'s members, in Nim's order: the ordinal each is given,
  ## with no explicit value.

proc raisesList(t: var Translator; lst: PNode): seq[string]

proc identText(n: PNode): string =
  case n.kind
  of nkIdent:
    # `PyDunderAll` is the module's `__all__`.
    if n.ident.s == "PyDunderAll": "__all__" else: n.ident.s
  of nkAccQuoted:
    # `=name` is Python's `__name__` (of a module, class or function), `=doc`
    # its `__doc__`, `=mro` a class's `__mro__`, `=dict` an object's
    # `__dict__`, and
    # the `pyHooks` are its special methods: `=eq` is `__eq__`.
    let joined = n.sons.mapIt(identText(it)).join("")
    if joined.len > 1 and joined[0] == '=' and joined[1..^1] in pyHooks:
      "__" & joined[1..^1] & "__"
    else: joined
  of nkSym: n.sym.name.s
  of nkPostfix: identText(n[1])
  of nkPragmaExpr: identText(n[0])
  else: ""

proc pragmaTable(n: PNode): Table[string, PNode] =
  ## Flattens `{.a, b: x.}` into normalized-name -> value (nil for flags).
  if n == nil or n.kind != nkPragma: return
  for p in n:
    case p.kind
    of nkIdent, nkAccQuoted: result[norm(identText(p))] = nil
    of nkExprColonExpr: result[norm(identText(p[0]))] = p[1]
    else: discard

type NameDef = object
  name: string
  exported: bool
  pragmas: Table[string, PNode]

proc nameDef(n: PNode): NameDef =
  ## Decodes `name`, `name*`, `name {.p.}`, `name* {.p.}` and backticks.
  var n = n
  if n.kind == nkPragmaExpr:
    result.pragmas = pragmaTable(n[1])
    n = n[0]
  if n.kind == nkPostfix:
    result.exported = true
    n = n[1]
  result.name = identText(n)
  if "exportc" in result.pragmas and result.pragmas["exportc"] != nil and
      result.pragmas["exportc"].kind in {nkStrLit..nkTripleStrLit}:
    result.name = result.pragmas["exportc"].strVal

proc strBody(s: string; quote = '"'): string =
  ## Python string literal body; non-ASCII (UTF-8) text is kept as is.
  for c in s:
    case c
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\0'..'\x08', '\x0b', '\x0c', '\x0e'..'\x1f', '\x7f':
      result.add "\\x" & toHex(ord(c), 2).toLowerAscii
    else:
      if c == quote: result.add '\\'
      result.add c

proc strLit(s: string): string =
  ## Double quotes, unless the text has `"` but no `'`.
  if '"' in s and '\'' notin s: "'" & strBody(s, '\'') & "'"
  else: "\"" & strBody(s) & "\""

proc slotDocsPragma(file: string): seq[string] =
  ## For a module with a documented `slotOnlyDocs` method: when Cython does
  ## not attach the docstrings (limited-API builds), they are unused C
  ## strings, which GCC and Clang would warn about, one by one. Verbatim C
  ## in a .pxd also lands in every module that cimports it, so the module's
  ## own include guard limits it to this one.
  var name = file.splitFile.name
  var dir = file.parentDir
  # the package, as Cython finds it: directories with an `__init__`
  while dir.len > 0 and ["py", "pxd", "pyx"].anyIt(
      fileExists(dir / ("__init__." & it))):
    name = dir.lastPathPart & "." & name
    dir = dir.parentDir
  @["cdef extern from *:",
    "    \"\"\"",
    "    #if !CYTHON_UPDATE_DESCRIPTOR_DOC && defined(__GNUC__) && \\",
    "        defined(__PYX_HAVE__" & name.replace(".", "__") & ")",
    "    #pragma GCC diagnostic ignored \"-Wunused-const-variable\"",
    "    #endif",
    "    \"\"\""]

const slotOnlyDocs = [
  ## Special methods of a cdef class that only fill a type slot: Cython
  ## attaches their docstrings to the slot's wrapper at import, which a
  ## limited-API build does not do, leaving an unused C string.
  "__abs__", "__call__", "__contains__", "__delattr__", "__delete__",
  "__delitem__", "__eq__", "__float__", "__ge__", "__get__",
  "__getattribute__", "__getitem__", "__gt__", "__hash__", "__iadd__",
  "__iand__", "__ifloordiv__", "__ilshift__", "__imatmul__", "__imod__",
  "__imul__", "__index__", "__init__", "__int__", "__invert__", "__ior__",
  "__ipow__", "__irshift__", "__isub__", "__iter__", "__itruediv__",
  "__ixor__", "__le__", "__len__", "__lt__", "__ne__", "__neg__", "__next__",
  "__pos__",
  "__pow__", "__repr__", "__set__", "__setattr__", "__setitem__", "__str__"]

proc docstring(text: string; indent: string): seq[string] =
  let body = text.strip.replace("\\", "\\\\").replace("\"\"\"", "\\\"\\\"\\\"")
  let parts = body.splitLines
  if parts.len == 1:
    return @[indent & "\"\"\"" & body & "\"\"\""]
  result.add indent & "\"\"\"" & parts[0]
  for p in parts[1..^1]:
    result.add (if p.len > 0: indent & p else: "")
  result.add indent & "\"\"\""

proc paren(code: string; prec, need: int): string =
  if prec < need: "(" & code & ")" else: code

# ---------------------------------------------------------------------------
# scopes and name resolution

proc lookup(t: Translator; name: string): Sym =
  let k = norm(name)
  for i in countdown(t.scopes.high, 0):
    if k in t.scopes[i]: return t.scopes[i][k]
  t.globals.getOrDefault(k)

proc findType(t: Translator; name: string): TypeInfo =
  t.types.getOrDefault(norm(name))

proc pushScope(t: var Translator) = t.scopes.add initTable[string, Sym]()
proc popScope(t: var Translator) =
  let scope = t.scopes.pop
  t.fn.gcGuards.keepItIf(it[1] <= t.scopes.len)
  if t.fn.active and t.scopes.len > 1:
    for k in scope.keys: t.fn.closed.incl k

proc declareModule(t: var Translator; name: string; typ: CyType): string =
  let s = Sym(kind: syVar, outName: safeName(name), typ: typ)
  t.scopes[^1][norm(name)] = s
  if t.scopes.len == 1: t.globals[norm(name)] = s
  s.outName

proc declareLocal(t: var Translator; name: string; typ: CyType;
                  kind = syVar): Sym =
  ## Declares a local. Inside a function, typed locals are hoisted to the
  ## top (Cython wants C declarations at function level); a name redeclared
  ## with a different type in another block gets a fresh suffix.
  var outName = safeName(name)
  if t.fn.active:
    # Shadowing a local or parameter still in scope (`var x = x` in a block,
    # `for x in ...`): Nim keeps the outer one, so Python needs another
    # variable. Only a parameter shadowed by the body itself is never seen
    # again.
    var shadows = false
    for i in countdown(t.scopes.high, max(t.fn.paramDepth - 1, 0)):
      let s = t.scopes[i].getOrDefault(norm(name))
      if s != nil:
        shadows = s.kind in {syVar, syParam} and s.outName == outName and
          not (s.kind == syParam and t.scopes.len == t.fn.paramDepth)
        break
    var reuse = false
    for h in t.fn.decls:
      if shadows: break
      if h.name == outName:
        # Python has one scope per function: reuse unless the C types clash,
        # or it is another name's (`x_2` of a shadowed `x`, and a `x_2`)
        if h.origin == norm(name) and (h.typ == nil or typ == nil or h.typ == typ):
          reuse = true
        break
    if not reuse and outName in t.fn.used:
      var i = 2
      while outName & "_" & $i in t.fn.used: inc i
      outName = outName & "_" & $i
    if not reuse:
      t.fn.used.incl outName
      t.fn.decls.add Hoisted(name: outName, typ: typ, origin: norm(name))
  result = Sym(kind: kind, outName: outName, typ: typ)
  t.scopes[^1][norm(name)] = result

proc memberOf(t: Translator; ti: TypeInfo; name: string): Sym =
  var ti = ti
  while ti != nil:
    let k = norm(name)
    if k in ti.fields: return ti.fields[k]
    for m in ti.methods:
      if norm(m.node[0].identText) == k or norm(m.name) == k: return m.sym
    ti =
      if ti.base.len == 0: nil
      elif ti.base in t.types: t.types[ti.base]
      else: t.foreignTypes.getOrDefault(ti.base)

proc typeInfoOf(t: Translator; typ: CyType): TypeInfo =
  var s = stripConst(typ)
  if s != nil and s.kind == tkPtr: s = stripConst(s.base)
  if s != nil and s.kind in {tkClass, tkNamed, tkPy}:
    let k = norm(s.pyName)
    if k in t.types: return t.types[k]
    return t.foreignTypes.getOrDefault(norm(dottedTail(s.pyName)))

var ifaceCache: Table[string, Iface]
  ## Every module loaded for its declarations, by file. It outlives a
  ## translation, so that the files of one run share what they import.

var loadedFiles: seq[string]

proc importedModules*(): seq[string] =
  ## The files of every module loaded so far for its declarations: what the
  ## files translated import, directly or through other modules.
  loadedFiles

var includedFiles: seq[string]

proc includedModules*(): seq[string] =
  ## The files that a module loaded so far `include`s: parts of that module,
  ## which need not stand on their own.
  includedFiles

var importSites: Table[string, seq[(int, string)]]

proc moduleImports*(): Table[string, seq[(int, string)]] =
  ## For each module seen so far, by file: the line of each of its import
  ## statements that names a `.nim` module, and that module's file.
  importSites

var entryBoundUses = 0
  ## counts the uses of an interface that is `loading` or `entryBound`

proc reachable(t: Translator): seq[(string, Iface)] =
  ## The modules this one imports, directly or through others.
  var todo = t.loaded
  var seen: HashSet[string]
  while todo.len > 0:
    let file = todo.pop
    if file in seen or file notin ifaceCache: continue
    seen.incl file
    result.add (file, ifaceCache[file])
    todo.add ifaceCache[file].deps
  result.sort(proc (a, b: (string, Iface)): int = cmp(a[0], b[0]))

proc receiveDepth(t: Translator; s: Sym; recvType: CyType): int =
  ## How far up from `recvType`'s class the class of proc `s`'s first
  ## parameter is (0: the same class), or -1 when `s` can't take it.
  result = -1
  if s.params.len == 0: return
  let want = stripConst(s.params[0])
  let have = stripConst(recvType)
  if want == nil or have == nil or want.kind != tkClass or
      have.kind != tkClass:
    return
  var ti = t.typeInfoOf(have)
  let wanted = t.typeInfoOf(want)
  if wanted == nil: return
  var depth = 0
  while ti != nil:
    if norm(ti.name) == norm(wanted.name): return depth
    inc depth
    ti =
      if ti.base.len == 0: nil
      elif ti.base in t.types: t.types[ti.base]
      else: t.foreignTypes.getOrDefault(ti.base)

proc isCChar(ty: CyType): bool =
  ## Whether `ty` is Nim's `char`, C's `char` to Cython.
  let s = stripConst(ty)
  s != nil and s.kind == tkPrim and s.cName == "char"

proc isCSeq(ty: CyType): bool =
  ## Whether `ty` is Nim's `seq[T]` of a C type: a class of its own that
  ## holds a length, a capacity and a pointer to the items, as Nim's does.
  let s = stripConst(ty)
  s != nil and s.kind == tkClass and s.valueSeq

proc seqKey(ty: CyType): string =
  ## `_long` of `_ntc_Seq_long`: what its helpers' names end with.
  stripConst(ty).cName["_ntc_Seq".len .. ^1]

proc isClass(ty: CyType): bool =
  stripConst(ty) != nil and stripConst(ty).kind == tkClass

proc takesClass(s: Sym): bool =
  s.params.len > 0 and isClass(s.params[0])

proc misfits(t: Translator; s: Sym; argType: CyType): bool =
  ## Whether proc `s` can't take `argType`, a known class, first: its first
  ## parameter is another class, or a C type. (A Python object or `auto`
  ## takes anything.)
  if s.kind != syProc or not isClass(argType) or s.params.len == 0 or
      s.params[0] == nil:
    return false
  let p = stripConst(s.params[0])
  case p.kind
  of tkClass:
    # A class this module can't see (an import cycle) may well take it.
    t.typeInfoOf(p) != nil and t.receiveDepth(s, argType) < 0
  of tkPrim, tkPtr, tkArray: true
  else: false

proc lookupProc(t: Translator; fname: string; argType: CyType): Sym =
  ## `lookup`, choosing among a name's overloads the one whose first
  ## parameter is nearest `argType`'s class.
  result = t.lookup(fname)
  let k = norm(fname)
  if result == nil or result.kind != syProc or k notin t.overloads: return
  if argType == nil: return
  var best = -1
  for o in t.overloads[k]:
    let d =
      if isClass(argType): t.receiveDepth(o, argType)
      elif o.takesClass: -1
      else: 0   # an overload for a C value or Python object
    if d >= 0 and (best < 0 or d < best):
      best = d
      result = o

proc ufcsProc(t: Translator; recvType: CyType; fname: string): (string, Sym) =
  ## The proc `x.f(y)` (or `f(x, y)`) calls when `f` is not a method of x's
  ## class: one of this module or from-imported, else (Nim's `import m`
  ## brings in every exported name) one of an imported module, spelled
  ## `m.f`. A proc whose first parameter is a class must take `x`; the one
  ## for the class nearest x's wins, as Nim's overloading picks it.
  let g = t.lookupProc(fname, recvType)
  if g != nil and g.kind == syProc and not t.misfits(g, recvType):
    return ("", g)
  var best = -1
  for alias, iface in t.modules:
    let g = iface.globals.getOrDefault(norm(fname))
    if g == nil or g.kind != syProc: continue
    let d = t.receiveDepth(g, recvType)
    if d >= 0 and (best < 0 or d < best or
        (d == best and alias < result[0][0..^2])):
      best = d
      result = (alias & ".", g)

proc anyProcNamed(t: Translator; fname: string): bool =
  ## Whether some proc of this module or an imported one is named `fname`.
  let g = t.lookup(fname)
  if g != nil and g.kind == syProc: return true
  for _, iface in t.modules:
    let g = iface.globals.getOrDefault(norm(fname))
    if g != nil and g.kind == syProc: return true

proc ufcsTarget(t: var Translator; n: PNode; recvType: CyType;
                fname: string): (string, Sym) =
  ## `ufcsProc`, failing on a proc its module does not export, and on a
  ## receiver of a class that no proc named `fname` takes.
  result = t.ufcsProc(recvType, fname)
  let g = result[1]
  if g != nil and g.hidden:
    t.fail(n, "proc " & fname & " is not exported by its module; declare " &
      "it `" & fname & "*` to use it here")
  elif g == nil and isClass(recvType):
    let ti = t.typeInfoOf(recvType)
    if ti == nil or t.memberOf(ti, fname) != nil: return
    if t.anyProcNamed(fname):
      t.fail(n, "no proc " & fname & " takes a " & pyAnn(recvType) &
        ", and its class has no member " & fname)
      return
    # `x.f()` would be a Python attribute lookup, failing at run time, when
    # the `f` meant is a proc of a module that was not imported.
    for (file, iface) in t.reachable:
      let p = iface.globals.getOrDefault(norm(fname))
      if p != nil and p.kind == syProc and t.receiveDepth(p, recvType) >= 0:
        t.fail(n, "proc " & fname & " of module " & file.splitFile.name &
          " takes a " & pyAnn(recvType) & "; import it to call it here")
        return

proc twinOf(t: var Translator; m: Sym; args: openArray[PNode]): string =
  ## The cdef function a call of the def proc `m` goes to (Nim's static
  ## dispatch), cimported from its class's module when that is another;
  ## "" when the call stays Python's: one that spreads `*args`, which a
  ## cdef function call can't.
  if m == nil or m.kind != syMethod or m.info == nil or m.info.twin.len == 0:
    return ""
  for a in args:
    if a.kind == nkPrefix and identText(a[0]) in ["*", "**"]:
      return ""
  let owner = t.types.getOrDefault(m.info.owner)
  if owner == nil or owner.foreign:
    let ti = if owner != nil: owner
             else: t.foreignTypes.getOrDefault(m.info.owner)
    if ti == nil or ti.module.len == 0 or not ti.exported: return ""
    t.twinImports.mgetOrPut(ti.module, initOrderedSet[string]()).incl m.info.twin
  m.info.twin

proc ordered(m: Sym; args: openArray[PNode]; local: bool;
             receiver = true): seq[PNode] =
  ## The arguments of a call of the def proc `m` (its receiver's not among
  ## them) in its parameters' order, as Nim evaluates them: a named one in
  ## its place, a parameter left out before the last given as its default.
  ## Empty, with `args` not, when a name is no parameter or a parameter
  ## without a default is left out (or, unless `local`, one whose default
  ## is not a literal, which may name what only its own module has).
  let params = if receiver: m.info.params[1..^1] else: m.info.params
  var slots = newSeq[PNode](params.len)
  var at = 0
  for a in args:
    if a.kind == nkExprEqExpr:
      let k = norm(identText(a[0]))
      at = -1
      for i, p in params:
        if norm(p.name) == k: at = i
      if at < 0 or slots[at] != nil: return @[]
      slots[at] = a[1]
      inc at
    else:
      if at < 0 or at >= params.len: return @[]
      slots[at] = a
      inc at
  var last = slots.high
  while last >= 0 and slots[last] == nil: dec last
  for i in 0 .. last:
    if slots[i] == nil:
      let d = params[i].default
      if d == nil or d.kind == nkEmpty: return @[]
      if not local and d.kind notin {nkCharLit..nkNilLit} and
          not (d.kind == nkIdent and norm(d.ident.s) in ["true", "false"]):
        return @[]
      slots[i] = params[i].default
    result.add slots[i]

proc anyMember(t: Translator; name: string): Sym =
  ## Member lookup when the receiver type is unknown: unique match wins.
  var found: Sym
  for ti in t.typeOrder:
    let s = t.memberOf(ti, name)
    if s != nil:
      if found != nil and found.outName != s.outName: return nil
      found = s
  found

# ---------------------------------------------------------------------------
# types

proc exprCode(t: var Translator; n: PNode): string
proc typeOfExpr(t: var Translator; n: PNode): CyType
proc emit(t: var Translator; ind: int; line: string)
proc zeroed(t: var Translator; name: string; typ: CyType): string
proc returning(t: Translator; value: string): string
proc stdProc(t: var Translator; fname: string; args: seq[PNode]): string
proc stdType(t: var Translator; k: string; args: seq[PNode]): CyType
proc stdCall(t: var Translator; k: string; args: seq[PNode]): (string, int)
proc copied(t: var Translator; value: PNode; rhs: string;
            dest: CyType = nil): string
proc seqType(t: var Translator; item: CyType): CyType
proc seqItemOk(t: Translator; item: CyType): bool
proc atSeqType(t: var Translator; n: PNode; expected: CyType): CyType
proc seqHelper(t: var Translator; ty: CyType; op: string): string
type Narrowed = seq[(string, Sym)]
proc narrow(t: var Translator; cond, body: PNode): Narrowed
proc restore(t: var Translator; held: Narrowed)

proc modified(n: PNode; word: string): PNode =
  ## `T` of `sink T` or `lent T` (`word`), else nil.
  if n.kind in {nkCommand, nkPrefix} and n.len == 2 and
      n[0].kind in {nkIdent, nkAccQuoted} and norm(identText(n[0])) == word:
    n[1]
  else: nil

proc typeHead(n: PNode): string =
  ## Normalized head of a type expression: `typedesc` for `typedesc[X]`.
  case n.kind
  of nkBracketExpr: norm(identText(n[0]))
  of nkIdent, nkAccQuoted: norm(identText(n))
  else: ""

proc qualifiedType(ti: TypeInfo; alias: string): CyType =
  ## An imported module's type, spelled `alias.Name`.
  result = CyType()
  result[] = ti.typ[]
  result.cName = alias & "." & ti.typ.cName
  result.pyName = alias & "." & ti.typ.pyName

proc pyGeneric(t: var Translator; n: PNode; c = false): string

proc exPrec(t: var Translator; n: PNode; need: int;
            expected: CyType = nil): string

proc enumSetType(t: var Translator; ti: TypeInfo; n: PNode): CyType
proc flagSetType(t: var Translator; n: PNode): CyType =
  ## `set[E]` of an enum is a bit set, as in Nim: an unsigned integer just
  ## wide enough for E's members. nil when `E` is not an enum of Nim's.
  if n.len != 2: return nil
  let elem = if n[1].kind == nkDotExpr: n[1][1] else: n[1]
  if elem.kind notin {nkIdent, nkAccQuoted, nkSym}: return nil
  let k = norm(identText(elem))
  let ti = if k in t.types: t.types[k] else: t.foreignTypes.getOrDefault(k)
  t.enumSetType(ti, n)

proc enumSetType(t: var Translator; ti: TypeInfo; n: PNode): CyType =
  ## The bit set of the enum `ti`, of Nim's (`set[E]`); else nil.
  if ti == nil or ti.kind != okEnum or ti.extern != nil: return nil
  var members, names: seq[string]
  for f in ti.node[2].sons[1..^1]:
    if f.kind == nkEnumFieldDef:
      t.fail(n, "a `set` needs an enum without explicit values: " & ti.name)
      return nil
    members.add norm(nameDef(f).name)
    names.add nameDef(f).name
  if members.len > 64:
    t.fail(n, "a `set` holds an enum of at most 64 members: " & ti.name)
    return nil
  let width = if members.len <= 8: "8" elif members.len <= 16: "16"
              elif members.len <= 32: "32" else: "64"
  result = CyType(kind: tkNamed, cName: "uint" & width & "_t",
    pyName: "uint" & width & "_t", isInt: true, flags: members, flagNames: names,
    flagEnum: ti.name)

proc curlySetType(t: var Translator; n: PNode): CyType =
  ## `{a, b}` of members of one enum of Nim's: its bit set, as Nim types
  ## it; else nil.
  if n.kind != nkCurly or n.len == 0: return nil
  var found: TypeInfo = nil
  for it in n:
    let m = if it.kind == nkDotExpr: it[1] else: it
    if m.kind notin {nkIdent, nkAccQuoted, nkSym}: return nil
    let k = norm(identText(m))
    var owner: TypeInfo = nil
    for ti in t.types.values:
      if ti.kind == okEnum and ti.extern == nil and ti.node != nil and
          ti.node[2].sons[1..^1].anyIt(it.kind != nkEnumFieldDef and
            norm(nameDef(it).name) == k):
        owner = ti
        break
    if owner == nil or found != nil and found != owner: return nil
    found = owner
  t.enumSetType(found, n)

proc isFlagSet(ty: CyType): bool = ty != nil and ty.flags.len > 0

proc enumText(t: var Translator; ty: CyType; code: string): string =
  ## `$e` of an enum of the module's, as Nim writes it: the name of its
  ## field, or the string the field is given; else "" (of an enum whose
  ## values are not literals, or C's).
  let ti = t.typeInfoOf(stripConst(ty))
  if ti == nil or ti.kind != okEnum or ti.extern != nil or ti.node == nil or
      ty.kind == tkPy:
    return ""
  var texts: seq[(BiggestInt, string)]
  var next: BiggestInt = 0
  for f in ti.node[2].sons[1..^1]:
    var text = nameDef(if f.kind == nkEnumFieldDef: f[0] else: f).name
    if f.kind == nkEnumFieldDef:
      var v = f[1]
      if v.kind in {nkPar, nkTupleConstr} and v.len == 2:
        let (a, b) = (v[0], v[1])
        if a.kind notin {nkIntLit..nkUInt64Lit} or
            b.kind notin {nkStrLit..nkTripleStrLit}:
          return ""
        next = a.intVal
        text = b.strVal
      elif v.kind in {nkIntLit..nkUInt64Lit}: next = v.intVal
      elif v.kind in {nkStrLit..nkTripleStrLit}: text = v.strVal
      else: return ""
    texts.add (next, text)
    inc next
  if texts.len == 0: return ""
  let name = "_ntc_enumstr_" & ti.name
  if name notin t.helpers:
    let first = texts[0][0]
    var dense = true
    for i, (v, _) in texts:
      if v != first + i: dense = false
    var body: string
    if dense:
      var lits: seq[string]
      for (_, x) in texts: lits.add strLit(x)
      body = "    if " & $first & " <= e < " & $(first + texts.len) & ":\n" &
        "        return (" & lits.join(", ") & (if lits.len == 1: "," else: "") &
        ")[e - " & $first & "]\n"
    else:
      for (v, x) in texts:
        body.add "    if e == " & $v & ":\n        return " & strLit(x) & "\n"
    t.helpers[name] = "@cython.cfunc\n" &
      "def " & name & "(e: cython.longlong) -> str:\n" & body &
      "    return str(e) + \" (invalid data!)\""
  name & "(" & code & ")"

proc setText(t: var Translator; ty: CyType; code: string): string =
  ## `$s` of a bit set, as Nim writes one: its members' names, `{A, C}`.
  let name = "_ntc_str_" & ty.flagEnum
  if name notin t.helpers:
    var names: seq[string]
    for it in ty.flagNames: names.add "\"" & it & "\""
    t.helpers[name] = "@cython.cfunc\n" &
      "def " & name & "(bits: cython.ulonglong) -> str:\n" &
      "    names = (" & names.join(", ") & (if names.len == 1: "," else: "") & ")\n" &
      "    return \"{\" + \", \".join([names[i] for i in range(" & $names.len &
      ") if bits >> i & 1]) + \"}\""
  name & "(" & code & ")"

proc flagMask(t: var Translator; ty: CyType; n: PNode): string =
  ## The bits of an enum member, or of a set literal of them, as a literal;
  ## "" when `n` is neither (a set-typed expression).
  var mask = 0'u64
  let items = if n.kind == nkCurly: n.sons else: @[n]
  for it in items:
    let m = if it.kind == nkDotExpr: it[1] else: it
    if m.kind notin {nkIdent, nkAccQuoted, nkSym}: return ""
    let i = ty.flags.find(norm(identText(m)))
    if i < 0:
      if n.kind == nkCurly: t.fail(it, "not a member of this set's enum: " &
        identText(m))
      return ""
    mask = mask or (1'u64 shl i)
  $mask

proc flagBits(t: var Translator; ty: CyType; n: PNode): string =
  ## The bits of a member of the set's enum (or of a set of them): a
  ## literal one's mask; a set's own bits; else `1 shl x`, Python's `1 << x`.
  let mask = t.flagMask(ty, n)
  if mask.len > 0: return mask
  if isFlagSet(t.typeOfExpr(n)): return t.exPrec(n, 11)
  "(1 << " & t.exPrec(n, 9) & ")"

proc flagOperand(t: var Translator; ty: CyType; n: PNode; need: int): string =
  let mask = t.flagMask(ty, n)
  if mask.len > 0: mask else: t.exPrec(n, need)

proc isPyKind(ty: CyType; name: string): bool =
  ## `ty` is the Python type `name`, typed (`list[T]`) or not.
  ty != nil and ty.kind == tkPy and
    (ty.pyName == name or ty.pyName.startsWith(name & "["))

proc resolveType(t: var Translator; n: PNode): CyType =
  case n.kind
  of nkEmpty: nil
  of nkIdent, nkAccQuoted, nkSym:
    let name = identText(n)
    let k = norm(name)
    if k == "void": return voidType
    if k == "auto": return nil
    if k == "pointer": return newPtr(voidType)
    if k == "cstring": return newPtr(charType)
    if k in t.types:
      let ti = t.types[k]
      if ti.typ == nil: return newNamed(name)
      return ti.typ
    if k in t.qualified: return newNamed(t.qualified[k])
    if k in t.pyValues:
      return newPy(name)   # any object to Cython, as an annotation says
    if k in t.fnPtrTypedefs: return newAlias(name, newPtr(voidType))
    let p = primitive(k)
    if p != nil: return p
    let py = pythonType(k)
    if py != nil: return py
    let lc = libcType(name)
    if lc != nil: return lc
    if k == "Nonetype": return newPy("None")
    newNamed(name)
  of nkDotExpr:
    let alias = identText(n[0])
    let name = identText(n[1])
    if alias in t.modules:
      let iface = t.modules[alias]
      let k = norm(name)
      if k in iface.types and iface.types[k].typ != nil:
        return qualifiedType(iface.types[k], alias)
    newNamed(alias & "." & name)
  of nkPtrTy:
    if n.len == 0:
      t.fail(n, "bare `ptr` is not a type")
      return newPtr(voidType)
    newPtr(t.resolveType(n[0]))
  of nkProcTy:
    block closure:
      # (no calling convention: Nim's closure, which Python calls as any
      # callable; a C function pointer says `{.cdecl.}`)
      for p in n[1]:
        let k = if p.kind in {nkExprColonExpr, nkCall}: p[0] else: p
        if k.kind == nkIdent and norm(k.ident.s) in ["cdecl", "noconv", "nimcall",
            "stdcall", "fastcall", "syscall", "inline", "safecall", "thiscall"]:
          break closure
      return newPy("object")
    let fp = n[0]
    var params: seq[CyType]
    var names: seq[string]
    var varargs = false
    for defs in fp.sons[1..^1]:
      let sunk = modified(defs[^2], "sink")
      let pt = t.resolveType(if sunk != nil: sunk else: defs[^2])
      for nameNode in defs.sons[0..^3]:
        let pname = identText(nameNode)
        if typeHead(defs[^2]) == "varargs":
          varargs = true
          continue
        params.add pt
        names.add(if pname.startsWith("arg") and pname[3..^1].allCharsInSet(Digits): ""
                  else: pname)
    let ret = if fp[0].kind == nkEmpty: voidType else: t.resolveType(fp[0])
    let fn = newFunc(ret, params, names, varargs)
    let pr = pragmaTable(n[1])
    if "noexcept" in pr:
      t.fail(n, "{.noexcept.} is spelled {.raises: [].}")
    if "raises" in pr and pr["raises"] != nil and pr["raises"].kind == nkBracket:
      fn.hasRaises = true
      fn.raises = t.raisesList(pr["raises"])
      if fn.raises.len == 0: fn.size.add " noexcept"
    if "nogil" in pr: fn.size.add " nogil"
    fn
  of nkBracketExpr:
    let head = norm(identText(n[0]))
    case head
    of "Const", "Cconst": newConst(t.resolveType(n[1]))
    of "Uncheckedarray": t.resolveType(n[1])
    of "array":
      if n.len != 3:
        t.fail(n, "array needs a length and an element type")
        return nil
      newArray(t.resolveType(n[2]), t.exprCode(n[1]))
    of "Memoryview": newMemView(t.resolveType(n[1]))
    of "Memoryviewc": newMemView(t.resolveType(n[1]), contiguous = true)
    of "Ornone":
      if n[1].kind == nkIdent and n[1].ident.s == "PyObject":
        t.fail(n, "`OrNone[PyObject]` is `PyObject`, which may be none " &
          "already")
      let inner = t.resolveType(n[1])
      if inner == nil: newPy("object | None") else: orNoneOf(inner)
    of "seq":
      let item = if n.len == 2: t.resolveType(n[1]) else: nil
      if item != nil and t.seqItemOk(item): return t.seqType(item)
      let ty = newPy("list")
      ty.valueSeq = true
      if item != nil and (isPyKind(stripConst(item), "list") or
          stripConst(item).pyName == "bytearray"):
        ty.elem = item   # (`seq[seq[T]]`: its items are values too)
      ty
    of "set", "Hashset":
      let bits = t.flagSetType(n)
      if bits != nil: bits else: setType
    of "Table", "Orderedtable": dictType
    else:
      let ty = newPy(t.pyGeneric(n))
      ty.cName = t.pyGeneric(n, c = true)
      if norm(identText(n[0])) in ["Pylistof", "Pysetof", "Pytupleof"] and
          n.len == 2:
        ty.elem = t.resolveType(n[1])
      ty
  of nkTupleConstr, nkPar, nkTupleTy:
    let ty = newPy(t.pyGeneric(n))
    ty.cName = t.pyGeneric(n, c = true)
    for it in n:
      if it.kind == nkIdentDefs:   # a named field, `tuple[a, b: T]`
        for _ in 0 ..< it.len - 2: ty.elems.add t.resolveType(it[^2])
      else:
        ty.elems.add t.resolveType(it)
    ty
  of nkVarTy:
    t.fail(n, "`var T` has no Cython equivalent; use `ptr T` instead")
    nil
  of nkRefTy:
    t.fail(n, "`ref T` outside an object definition is unsupported; " &
      "use the class name")
    nil
  else:
    if modified(n, "sink") != nil:
      t.fail(n, "`sink T` is a parameter's type: the proc takes the value " &
        "over")
    elif modified(n, "lent") != nil:
      t.fail(n, "`lent T` is a return type: the proc returns a location " &
        "its first parameter holds")
    else:
      t.fail(n, "unsupported type expression: " & $n.kind)
    nil

proc pyGeneric(t: var Translator; n: PNode; c = false): string =
  ## Python generic annotations: `PyListOf[T]` -> `list[T]`,
  ## `PyTupleOf[T]` -> `tuple[T, ...]`, `(A, B)` -> `tuple[A, B]`,
  ## `PyUnion[A, NoneType]` -> `A | None`, `Iterator[T]` -> `Iterator[T]`.
  proc arg(t: var Translator; x: PNode; c: bool): string =
    let ty = t.resolveType(x)
    if ty == nil: "object"
    elif ty.kind == tkVoid: "None"
    elif ty.kind in {tkPtr, tkConst, tkArray, tkMemView, tkFunc} or c and
        ty.kind == tkPrim: cDecl(ty)
    else: (if c: ty.cName else: ty.pyName) & (if ty.orNone: " | None" else: "")
  case n.kind
  of nkTupleConstr, nkPar, nkTupleTy:
    "tuple[" & n.sons.mapIt(t.arg(it, c)).join(", ") & "]"
  of nkBracketExpr:
    let args = n.sons[1..^1].mapIt(t.arg(it, c))
    case norm(identText(n[0]))
    of "Pylistof": "list[" & args.join(", ") & "]"
    of "Pysetof": "set[" & args.join(", ") & "]"
    of "Pydictof": "dict[" & args.join(", ") & "]"
    of "Pytupleof": "tuple[" & args.join(", ") & ", ...]"
    of "Pyunion": args.join(" | ")
    else:
      let head = t.resolveType(n[0])
      (if head != nil: head.pyName else: identText(n[0])) & "[" &
        args.join(", ") & "]"
  else: ""

proc looksLikeType(t: Translator; n: PNode): bool =
  case n.kind
  of nkPtrTy, nkBracketExpr, nkVarTy: true
  of nkIdent, nkAccQuoted:
    let k = norm(identText(n))
    k in t.types or primitive(k) != nil or pythonType(k) != nil or
      libcType(identText(n)) != nil or k in ["void", "pointer", "cstring"]
  else: false

# ---------------------------------------------------------------------------
# collection pass

proc computePushed(t: var Translator; module: PNode) =
  ## Records the pragmas `{.push.}`ed at every top-level statement.
  var stack: seq[Table[string, PNode]]
  for n in module:
    if n.kind == nkPragma and n.len > 0:
      let head = norm(identText(if n[0].kind == nkExprColonExpr: n[0][0]
                                else: n[0]))
      if head == "push":
        var tab = if stack.len > 0: stack[^1] else: initTable[string, PNode]()
        for k, v in pragmaTable(n): tab[k] = v
        tab.del "push"
        stack.add tab
      elif head == "pop" and stack.len > 0:
        discard stack.pop
    t.pushed.add(if stack.len > 0: stack[^1] else: initTable[string, PNode]())

proc merged(base, own: Table[string, PNode]): Table[string, PNode] =
  result = base
  for k, v in own: result[k] = v

proc strPragma(pr: Table[string, PNode]; key: string): string =
  let v = pr.getOrDefault(key)
  if v != nil and v.kind in {nkStrLit..nkTripleStrLit}: v.strVal else: ""

proc externOf(pr: Table[string, PNode]; nimName: string; isType = false): Extern =
  ## nil unless the pragmas make this an imported C declaration.
  if "importc" notin pr: return nil
  result = Extern(header: strPragma(pr, "header"))
  var cname = strPragma(pr, "importc")
  if isType:
    for kw in ["struct", "union", "enum"]:
      if cname.startsWith(kw & " "):
        result.keyword = kw
        cname = cname[kw.len + 1 .. ^1].strip
    if result.keyword.len == 0 and "union" in pr: result.keyword = "ctypedef union"
  if cname != nimName: result.cname = cname

proc collectImport(t: var Translator; n: PNode)

proc modulePath(t: var Translator; n: PNode): seq[string] =
  case n.kind
  of nkIdent, nkAccQuoted: @[identText(n)]
  of nkStrLit..nkTripleStrLit: n.strVal.split('/')
  of nkInfix:
    if identText(n[0]) == "/": t.modulePath(n[1]) & t.modulePath(n[2])
    else:
      t.fail(n, "unsupported module path")
      @[]
  of nkPrefix:
    t.fail(n, "relative module paths are unsupported")
    @[]
  of nkDotExpr: t.modulePath(n[0]) & t.modulePath(n[1])
  else:
    t.fail(n, "unsupported module path: " & $n.kind)
    @[]

proc splitAlias(t: var Translator; n: PNode): (seq[string], string) =
  if n.kind == nkInfix and identText(n[0]) == "as":
    (t.modulePath(n[1]), identText(n[2]))
  else:
    (t.modulePath(n), "")

proc collect(t: var Translator; module: PNode)

proc findModule(t: Translator; path: seq[string]): string =
  ## The `.nim` file of a cimported module, or "" (e.g. `libc/stdint`).
  let rel = path.join($DirSep) & ".nim"
  for dir in @[t.dir] & t.searchPaths:
    let f = dir / rel
    if fileExists(f): return absolutePath(f)

proc noteImport(t: Translator; n: PNode; file: string) =
  let me = if t.filename.isAbsolute: t.filename else: t.dir / t.filename
  let site = (lineOf(n), file)
  if site notin importSites.mgetOrPut(me, @[]): importSites[me].add site

proc loadIface(t: var Translator; file: string): Iface =
  if file notin t.loaded: t.loaded.add file
  if file in ifaceCache:
    result = ifaceCache[file]
    if result.loading or result.entryBound: inc entryBoundUses
    for e in result.errors: t.errors.add (0, 0, e)
    return
  result = Iface(loading: true)
  if file notin loadedFiles: loadedFiles.add file
  ifaceCache[file] = result   # before collecting: import cycles see it empty
  let usesBefore = entryBoundUses
  let parsed = parseNim(readFile(file), file)
  var sub = Translator(filename: file, dir: parentDir(file),
    searchPaths: t.searchPaths, defines: t.defines)
  sub.pushScope()
  sub.collect(parsed.tree)
  result.deps = sub.loaded
  result.loading = false
  if entryBoundUses != usesBefore:
    result.entryBound = true
    inc entryBoundUses   # and so is the module importing this one
  else:
    # Its own, with what it imports (they are in the messages' file names);
    # not of one read half-collected, of an import cycle, which lacks what
    # the rest of the cycle declares.
    result.errors = sub.errors.mapIt(it[2]).deduplicate
    for e in result.errors: t.errors.add (0, 0, e)
  for k, ti in sub.types:
    if not ti.foreign and ti.kind == okClass and not ti.pyclass:
      # As in Nim, a field without `*` is the declaring module's own. (It
      # is in the .pxd all the same: Cython needs the whole layout there.)
      # `{.public.}` and `{.readonly.}` fields are open to all through Python.
      for k, f in ti.fields:
        if not f.exported and ti.fieldVis.getOrDefault(k).len == 0:
          f.hidden = true
    ti.foreign = true
    result.types[k] = ti
  for k, v in sub.ctProcs: result.ctProcs[k] = v
  for k, v in sub.globals:
    # As in Nim, a proc without `*` is its module's own (and is not in
    # its .pxd).
    if v.kind == syProc and not v.exported: v.hidden = true
    result.globals[k] = v

proc useIface(t: var Translator; iface: Iface; alias: string;
              names: seq[string] = @[]; module = "") =
  ## Makes an imported module's declarations known: under `alias.` when
  ## given, else (from-imports) the listed names unqualified.
  for k, ti in iface.types:
    if ti.module.len == 0: ti.module = module
    if k notin t.foreignTypes: t.foreignTypes[k] = ti
  if alias.len > 0:
    t.modules[alias] = iface
  for k, n in iface.ctProcs:
    if (alias.len > 0 or names.anyIt(norm(it) == k)) and k notin t.ctProcs:
      t.ctProcs[k] = n
      t.whenDecls.add n   # for the scripts that evaluate calls
  for name in names:
    let k = norm(name)
    if k in iface.types:
      if k notin t.types: t.types[k] = iface.types[k]
    elif k in iface.globals:
      t.globals[k] = iface.globals[k]

proc addImport(t: var Translator; n: PNode; path: seq[string]; alias: string) =
  ## `import m` is a cimport; `import py/m` is a regular Python import.
  if path.len == 0: return
  if path[0] == "cython" and path.len == 1:
    t.moduleAliases.incl "cython"
    return
  if path[0] == "std" or path[0] == "nimtocy":
    # Nim-side imports for the checker (std/..., nimtocy/cy); of Nim's
    # library, what the translator gives Python
    if path.len == 2 and path[0] == "std" and alias.len == 0:
      for name in stdProcs.getOrDefault(path[1]): t.stdNames.incl norm(name)
    if path.len >= 2 and path[0] == "std":
      t.stdImports.add "import " & path.join("/") & (if alias.len > 0: " as " & alias else: "")
    return
  let asPart = if alias.len > 0: " as " & alias else: ""
  let local = if alias.len > 0: alias else: path[^1]
  t.moduleAliases.incl local
  if path[0] == "py":
    let mods = path[1..^1]
    if mods.len == 0:
      t.fail(n, "missing module after py/")
      return
    t.pyImports.add "import " & mods.join(".") & asPart
    t.pyPaths[norm(local)] = mods.join(".")
    return
  let file = t.findModule(path)
  if file.len > 0:
    t.noteImport(n, file)
    t.useIface(t.loadIface(file), local, module = path.join("."))
  else: t.cModules[local] = path[0]
  if path.len == 1:
    t.cimportsPxd.add "cimport " & path[0] & asPart
    t.cimportsPy.add "from cython.cimports import " & path[0] & asPart
  else:
    let pkg = path[0..^2].join(".")
    t.cimportsPxd.add "from " & pkg & " cimport " & path[^1] & asPart
    t.cimportsPy.add "from cython.cimports." & pkg & " import " & path[^1] &
      asPart

proc importName(n: PNode): (string, string) =
  ## `name` or `name as alias` in a from-import list.
  if n.kind == nkInfix and identText(n[0]) == "as":
    (identText(n[1]), identText(n[2]))
  else:
    (identText(n), "")

proc renamedOverload(g: Sym; name, module: string): Sym =
  ## A copy of the imported proc `g`, spelled `module_name`.
  result = Sym()
  result[] = g[]
  result.outName = module & "_" & name

proc addOverload(t: var Translator; k: string; known, added: Sym) =
  if k notin t.overloads: t.overloads[k] = @[known]
  t.overloads[k].add added

proc renameImported(t: var Translator; k: string; imported, local: Sym) =
  ## A proc of this module overloads the from-imported `f`: import that as
  ## `module_f` instead.
  let (pyLine, name, module) = t.importedProcs[k]
  t.importedProcs.del k
  let renamed = renamedOverload(imported, name, module)
  if k in t.overloads:
    for o in t.overloads[k].mitems:
      if o == imported: o = renamed
  t.addOverload(k, renamed, local)
  for (lines, start) in [(addr t.cimportsPy, pyLine),
      (addr t.cimportsPxd, "from " & pyLine["from cython.cimports.".len ..
        ^(" import ".len + 1)] & " cimport ")]:
    for line in lines[].mitems:
      if line.startsWith(start):
        line = start & line[start.len .. ^1].split(", ").mapIt(
          if it == name: name & " as " & renamed.outName else: it).join(", ")

proc collectImport(t: var Translator; n: PNode) =
  case n.kind
  of nkImportStmt:
    for it in n:
      if it.kind == nkImportExceptStmt:
        t.fail(it, "`import ... except` is unsupported")
        continue
      if it.kind == nkInfix and identText(it[0]) == "/" and
          it[2].kind == nkBracket:
        # `import std/[strutils, os]`: each of them
        let dir = t.modulePath(it[1])
        for m in it[2]:
          let (path, alias) = t.splitAlias(m)
          if path.len > 0: t.addImport(m, dir & path, alias)
        continue
      let (path, alias) = t.splitAlias(it)
      t.addImport(it, path, alias)
  of nkFromStmt:
    let (path, alias) = t.splitAlias(n[0])
    if path.len >= 2 and path[0] == "std":
      t.stdImports.add "import " & path.join("/")
    if path.len == 2 and path[0] == "std" and alias.len == 0:
      let known = stdProcs.getOrDefault(path[1]).mapIt(norm(it))
      for it in n.sons[1..^1]:
        let (name, asName) = importName(it)
        if asName.len == 0 and norm(name) in known: t.stdNames.incl norm(name)
    if path.len == 0 or path[0] in ["std", "nimtocy"]: return
    var names, spelled: seq[string]
    for it in n.sons[1..^1]:
      let (name, asName) = importName(it)
      names.add name
      spelled.add(if asName.len > 0: name & " as " & asName else: name)
      if asName.len > 0: t.qualified[norm(asName)] = asName
    if alias.len > 0:
      # `from libav as lib import AVCodec` -> `cimport libav as lib`, and
      # every listed name is spelled `lib.AVCodec` in the output.
      t.addImport(n, path, alias)
      for name in names: t.qualified[norm(name)] = alias & "." & name
    elif path[0] == "py":
      # (a builtin by its own name is Python's without the import, which
      # Cython then knows: its `sorted`, its `bytearray`)
      let kept = if path.len == 2 and path[1] == "builtins":
                   spelled.filterIt(" as " in it) else: spelled
      if kept.len > 0:
        t.pyImports.add "from " & path[1..^1].join(".") & " import " &
          kept.join(", ")
      for it in n.sons[1..^1]:
        let (name, asName) = importName(it)
        t.pyPaths[norm(if asName.len > 0: asName else: name)] =
          path[1..^1].join(".") & "." & name
      for name in names: t.moduleAliases.incl name
      for it in n.sons[1..^1]:
        let (name, asName) = importName(it)
        t.pyValues.incl norm(if asName.len > 0: asName else: name)
    else:
      let m = path.join(".")
      let file = t.findModule(path)
      if file.len > 0: t.noteImport(n, file)
      let iface = if file.len > 0: t.loadIface(file) else: nil
      let pyLine = "from cython.cimports." & m & " import "
      var known, listed: seq[string]
      for i, name in names:
        let k = norm(name)
        let g = if iface != nil: iface.globals.getOrDefault(k) else: nil
        if iface != nil and k in iface.ctProcs:
          known.add name   # evaluated when translating: nothing to cimport
          continue
        if g == nil and iface != nil and
            toSeq(iface.types.values).anyIt(it.methods.anyIt(
              norm(it.node[0].identText) == k)):
          continue   # a method: Nim needs it imported, Python does not
        listed.add spelled[i]
        if g == nil or g.kind != syProc or spelled[i] != name:
          known.add name
          continue
        let prev = t.globals.getOrDefault(k)
        if prev != nil and prev.kind == syProc:
          # Nim overloads this `f` with one already here; Python needs a
          # name for each.
          let renamed = renamedOverload(g, name, path[^1])
          t.addOverload(k, prev, renamed)
          listed[^1] = name & " as " & renamed.outName
        else:
          t.importedProcs[k] = (pyLine, name, path[^1])
          known.add name
      if iface == nil:
        for name in names: t.cNames[norm(name)] = path[0]
      if listed.len > 0:
        t.cimportsPxd.add "from " & m & " cimport " & listed.join(", ")
        t.cimportsPy.add pyLine & listed.join(", ")
      if iface != nil: t.useIface(iface, "", known, module = m)
  of nkExportStmt:
    # `export Name`: a cimported name that is part of this module's .pxd
    for it in n:
      if it.kind in {nkIdent, nkAccQuoted}: t.pxdExports.incl identText(it)
      else: t.fail(it, "export: expected a name")
  of nkIncludeStmt:
    for it in n:
      let path = t.modulePath(it)
      t.includes.add path.join("/")
      let file = t.findModule(path)
      if file.len > 0:
        if file notin includedFiles: includedFiles.add file
        let iface = t.loadIface(file)
        t.useIface(iface, "")
        for k, ti in iface.types:
          if k notin t.types: t.types[k] = ti
        for k, v in iface.globals:
          if k notin t.globals: t.globals[k] = v
  else: discard

proc pragmaList(n: PNode): seq[PNode] =
  if n != nil and n.kind == nkPragma: n.sons else: @[]

proc pragmaKey(p: PNode): string =
  norm(identText(if p.kind == nkExprColonExpr: p[0] else: p))

proc registerTypeName(t: var Translator; td: PNode;
                      pushed: Table[string, PNode]) =
  let nd = nameDef(td[0])
  if td[1].kind != nkEmpty:
    t.fail(td, "generic types are unsupported")
  var body = td[2]
  var kind = okAlias
  var typ: CyType
  case body.kind
  of nkRefTy:
    if body.len > 0 and body[0].kind == nkObjectTy:
      kind = okClass
      typ = newClass(nd.name)
  of nkObjectTy:
    kind = okStruct
    typ = newNamed(nd.name)
  of nkEnumTy:
    kind = okEnum
    typ = newNamed(nd.name)
    typ.isInt = true
  else: discard
  let pr = merged(pushed, nd.pragmas)
  let ti = TypeInfo(kind: kind, name: nd.name, node: td, typ: typ,
    doc: td.comment, extern: externOf(pr, nd.name, isType = true),
    exported: nd.exported)
  if td[0].kind == nkPragmaExpr: ti.pragmas = pragmaList(td[0][1])
  ti.pyclass = "pyclass" in pr
  ti.final = "final" in pr
  ti.noGcClear = "nogcclear" in pr or ti.pragmas.anyIt(
    pragmaKey(it) == "decorator" and it.kind == nkExprColonExpr and
    renderTree(it[1]) == "cython.no_gc_clear")
  if "nogcclear" in pr and (kind != okClass or "pyclass" in pr):
    t.fail(td, "{.noGcClear.} is for a class")
  ti.anonymous = "anonymous" in pr
  ti.cpdefEnum = "cpdef" in pr
  if kind == okEnum and "size" in pr and ti.extern == nil:
    # `{.size: 1.}`: stored in that many bytes, as Nim's C has it (in a
    # struct, as C's struct it mirrors); C's enum is an `int`
    let sz = pr["size"]
    var bytes = -1
    if sz != nil and sz.kind in {nkIntLit..nkInt64Lit}: bytes = int(sz.intVal)
    elif sz != nil and sz.kind in {nkCall, nkCommand} and sz.len == 2 and
        identText(sz[0]) == "sizeof":
      bytes = case norm(identText(sz[1]))
        of "int8", "uint8", "cchar", "cuchar", "cschar", "char", "byte", "bool": 1
        of "int16", "uint16", "cshort", "cushort": 2
        of "int32", "uint32", "cint", "cuint", "float32", "cfloat": 4
        of "int64", "uint64", "clonglong", "culonglong", "float64", "cdouble",
            "int", "uint", "csize_t", "pointer": 8
        else: -1
    if bytes notin [1, 2, 4, 8]:
      t.fail(td, "an enum's {.size.} is 1, 2, 4 or 8 (or `sizeof` of a " &
        "type of that many bytes)")
    elif bytes != 4:
      if ti.cpdefEnum or ti.anonymous:
        t.fail(td, "a " & (if ti.cpdefEnum: "{.cpdef.}" else: "{.anonymous.}") &
          " enum is C's `int`: drop {.size.}, or the other pragma")
      else:
        var negative = false
        for f in body.sons[1..^1]:
          if f.kind == nkEnumFieldDef:
            var v = f[1]
            if v.kind in {nkPar, nkTupleConstr} and v.len == 2: v = v[0]
            if v.kind == nkPrefix and identText(v[0]) == "-": negative = true
            elif v.kind in {nkIntLit..nkInt64Lit} and v.intVal < 0: negative = true
        ti.storage = (if negative: "" else: "unsigned ") &
          (case bytes
           of 1: (if negative: "signed char" else: "char")
           of 2: "short"
           else: "long long")
  ti.incomplete = "incompletestruct" in pr
  if ti.pyclass:
    ti.typ = newPy(nd.name)
  if kind in {okClass, okStruct}:
    let obj = if kind == okClass: body[0] else: body
    if obj.len > 2 and obj[2].kind == nkRecList and obj[2].comment.len > 0:
      ti.doc = obj[2].comment
  if ti.extern != nil:
    if kind == okClass:
      t.fail(td, "an imported C type must be `object`, not `ref object`")
    t.externs.add ExternItem(kind: eiType, header: ti.extern.header, ti: ti,
      node: td, verbatim: strPragma(pr, "verbatim"))
  if ti.anonymous and kind != okEnum:
    t.fail(td, "{.anonymous.} is for enums")
  # A bodiless redeclaration (another header's forward declaration) is still
  # emitted, but must not hide the fields of the full one.
  if not (ti.incomplete and norm(nd.name) in t.types):
    t.types[norm(nd.name)] = ti
  t.typeOrder.add ti

proc fillType(t: var Translator; ti: TypeInfo) =
  let body = ti.node[2]
  case ti.kind
  of okAlias:
    if body.kind == nkInfix and identText(body[0]) == "|":
      # `type X = A | B`: a union of Python types. Python sees a
      # `TypeAlias`; a value of it is any object to Cython.
      proc alternatives(t: var Translator; n: PNode; into: var seq[CyType]) =
        if n.kind == nkInfix and identText(n[0]) == "|":
          alternatives(t, n[1], into)
          alternatives(t, n[2], into)
        elif n.kind == nkPar and n.len == 1: alternatives(t, n[0], into)
        else:
          let alt = t.resolveType(n)
          if alt == nil or stripConst(alt).kind notin {tkPy, tkClass, tkNamed}:
            t.fail(n, "a union's alternatives are Python types")
          else: into.add alt
      alternatives(t, body, ti.union)
      ti.typ = newPy("object")
      return
    let target = t.resolveType(body)
    ti.typ =
      if target == nil: newNamed(ti.name)
      elif stripConst(target).kind in {tkPy, tkClass}: target
      else: newAlias(ti.name, target)
  of okEnum:
    for f in body.sons[1..^1]:
      let nameNode = if f.kind == nkEnumFieldDef: f[0] else: f
      let nd = nameDef(nameNode)
      t.globals[norm(nd.name)] = Sym(kind: syEnumField, outName: nd.name,
        typ: ti.typ)
  of okClass, okStruct:
    let obj = if ti.kind == okClass: body[0] else: body
    if ti.pyclass:
      for p in ti.pragmas:
        if pragmaKey(p) == "bases" and p.kind == nkExprColonExpr:
          ti.pyBases = p[1].sons
      if obj[1].kind != nkEmpty: ti.pyBases.insert(obj[1][0], 0)
      if obj[2].kind == nkRecList:
        for defs in obj[2]:
          if defs.kind == nkIdentDefs: ti.attrs.add defs
          elif defs.kind != nkEmpty:
            t.fail(defs, "unsupported class attribute syntax")
      return
    if obj[1].kind != nkEmpty:
      if ti.kind == okStruct:
        t.fail(obj, "`object of` needs `ref object of` (a cdef class)")
      elif norm(identText(obj[1][0])) == norm("RootObj"):
        discard   # Nim needs `of RootObj` to allow inheritance; no base here
      else:
        ti.base = norm(identText(obj[1][0]))
        if ti.base notin t.types:
          # (The name stays: read for a module of an import cycle, whose
          # base is of one not collected yet, the class is still its
          # base's to whoever imports both.)
          t.fail(obj[1], "unknown base class: " & identText(obj[1][0]))
    if obj[2].kind == nkRecList:
      for defs in obj[2]:
        if defs.kind != nkIdentDefs:
          t.fail(defs, "unsupported object field syntax (case objects?)")
          continue
        let ft = t.resolveType(defs[^2])
        for nameNode in defs.sons[0..^3]:
          let nd = nameDef(nameNode)
          let k = norm(identText(nameNode))
          ti.fields[k] = Sym(kind: syField, outName: nd.name, typ: ft,
            exported: nd.exported, owner: ti.name)
          ti.fieldVis[k] =
            if "readonly" in nd.pragmas: "readonly"
            elif "public" in nd.pragmas: "public"
            elif nd.exported and ti.kind == okClass and not ti.exported:
              "public"
            else: ""
          if defs.comment.len > 0: ti.fieldDocs[k] = defs.comment

proc exceptSpec(t: var Translator; info: ProcInfo; suffixForPxd: bool): string

proc isDunder(name: string): bool
proc shownName(info: ProcInfo): string
proc nameRef(t: var Translator; n: PNode): string
proc calleeSym(t: var Translator; n: PNode): Sym

proc raisesList(t: var Translator; lst: PNode): seq[string] =
  ## The exceptions a `{.raises: [...].}` list names, by Python name. As in
  ## Nim's effect system, defects are not tracked.
  for e in lst:
    if e.kind notin {nkIdent, nkAccQuoted, nkDotExpr}:
      t.fail(e, "{.raises.} lists exception classes")
    elif not (let k = norm(identText(if e.kind == nkDotExpr: e[1] else: e));
        exceptionNames.anyIt(norm(it[0]) == k and it[0].endsWith("Defect"))):
      result.add t.excName(e)

proc excName(t: var Translator; n: PNode): string =
  ## The Python name of an exception class named in `{.raises.}`, a `raise`
  ## or an `except`: `ValueError`, `CatchableError` -> `Exception`.
  if n.kind in {nkIdent, nkAccQuoted, nkDotExpr}:
    let name = if n.kind == nkDotExpr: identText(n[1]) else: identText(n)
    let k = norm(name)
    if k in ["IOError", "EnvironmentError"].mapIt(norm(it)): return "OSError"
    for (nimName, pyName) in exceptionNames:
      if norm(nimName) == k: return pyName
    if k in t.types: return t.types[k].name
    return name
  "Exception"

proc uniqueMember(t: var Translator; n: PNode; owner: TypeInfo;
                  info: ProcInfo): bool =
  ## Whether method `info` can join class `owner`: Python keeps only the last
  ## of two methods of one name, and Nim, which ignores case and `_` after
  ## the first letter, would see two procs of one name as overloads.
  let special = isDunder(info.name)
  for m in owner.methods:
    if m.isSetter != info.isSetter: continue   # a property and its setter
    let sameOut = m.name == info.name
    let sameNim = norm(m.nimName) == norm(info.nimName) and
      not special and not isDunder(m.name)
    if not (sameOut or sameNim): continue
    let at = "class " & owner.name & " already has " & shownName(m) &
      ", at line " & $lineOf(m.node)
    if special and sameOut:
      t.fail(n, at & "; Python has one " & info.name & " per class, so " &
        "merge them into one proc")
    elif sameNim and m.nimName != info.nimName:
      t.fail(n, at & " (to Nim, `" & m.nimName & "` and `" & info.nimName &
        "` are one name); Python has no overloads, so rename one")
    elif not sameOut:
      t.fail(n, at & "; Nim would see two overloads of " & info.nimName &
        ", which a call can't tell apart here, so rename one")
    else:
      t.fail(n, at & "; Python has no overloads, so rename one")
    return false
  if not info.isSetter and norm(info.name) in owner.fields:
    t.fail(n, "class " & owner.name & " has a field " & info.name &
      "; a method of that name would hide it, so rename one")
    return false
  if info.isSetter and not owner.methods.anyIt(it.name == info.name and
      it.isProperty and not it.isSetter):
    t.fail(n, "`" & info.nimName & "` sets a property; declare the " &
      "{.property.} `" & info.name & "` before it")
    return false
  # A subclass's method must be spelled as its base's: Python sees two names
  # where Nim sees an override.
  var base = owner.base
  while base.len > 0:
    let ti = if base in t.types: t.types[base]
             else: t.foreignTypes.getOrDefault(base)
    if ti == nil: break
    for m in ti.methods:
      if m.isSetter == info.isSetter and not special and
          not isDunder(m.name) and
          norm(m.nimName) == norm(info.nimName) and m.name != info.name:
        t.fail(n, shownName(info) & " overrides " & shownName(m) & " of " &
          ti.name & "; spell it as the base does, the name Python sees")
        return false
    base = ti.base
  true

proc isDunder(name: string): bool =
  name.len > 4 and name.startsWith("__") and name.endsWith("__")

proc shownName(info: ProcInfo): string =
  ## A proc's name as written, and as Python sees it where that differs:
  ## `` `=eq` (__eq__) ``, `` `[]` (__getitem__) ``, `` `f` (exported as f1) ``.
  var written = info.nimName
  if written == info.name and isDunder(written) and written[2..^3] in pyHooks:
    written = "=" & written[2..^3]   # `=eq` reads back as `__eq__`
  if written == info.name or (info.isSetter and written == info.name & "=") or
      info.isTwin:
    "`" & written & "`"
  elif isDunder(info.name): "`" & written & "` (" & info.name & ")"
  else: "`" & written & "` (exported as " & info.name & ")"

proc collectProc(t: var Translator; n: PNode; pushed: Table[string, PNode];
                 nested = false) =
  let nd = nameDef(n[0])
  var pr = merged(pushed, pragmaTable(n[4]))
  for k, v in nameDef(n[0]).pragmas: pr[k] = v
  if "compiletime" in pr:
    # Plain Nim, run by Nim itself when translating: calls are replaced by
    # their result (see `compileTimeCall`), and nothing is emitted.
    if nested: t.fail(n, "a {.compileTime.} proc must be at module level")
    t.ctProcs[norm(nd.name)] = n
    return
  if n[2].kind != nkEmpty:
    t.fail(n, "generic procs are unsupported")
    return
  var outName = nd.name
  if "exportc" in pr and pr["exportc"] != nil and
      pr["exportc"].kind in {nkStrLit..nkTripleStrLit}:
    outName = pr["exportc"].strVal
  # Hook-style names for a class's constructors and destructor: `=init` is
  # `__init__`, `=cinit` is a cdef class's `__cinit__`, and `=destroy`
  # (Nim's own hook) is its `__dealloc__`.
  let isHook = outName in ["=init", "__init__", "=cinit", "=destroy"]
  if isHook:
    outName = case outName
      of "=init", "__init__": "__init__"
      of "=cinit": "__cinit__"
      else: "__dealloc__"
  let info = ProcInfo(node: n, name: outName, nimName: nd.name,
    exported: nd.exported)
  if outName.len > 1 and outName.endsWith("=") and outName != "[]=" and
      n.kind != nkIteratorDef:
    info.isSetter = true
    info.name = outName[0..^2]
  info.isIter = n.kind == nkIteratorDef
  info.flavor =
    if "cpdef" in pr: pfCpdef
    elif "def" in pr or "py" in pr or isHook: pfDef
    else: pfCdef
  info.inline = "inline" in pr
  info.nogil = "nogil" in pr
  if "noexcept" in pr:
    t.fail(n, "{.noexcept.} is spelled {.raises: [].} (checked, and " &
      "emitted as Cython's noexcept)")
  if "raises" in pr:
    info.hasRaises = true
    let lst = pr["raises"]
    if lst == nil or lst.kind != nkBracket:
      t.fail(n, "{.raises.} takes a list: {.raises: [ValueError].}")
      info.hasRaises = false
    else:
      info.raises = t.raisesList(lst)
  info.withGil = "withgil" in pr
  info.varargs = "varargs" in pr
  info.isProperty = "property" in pr
  if "staticmethod" in pr:
    t.fail(n, "a proc whose first parameter is `typedesc[C]` is a static " &
      "method already: drop {.staticmethod.}")
  info.isClassMethod = "classmethod" in pr
  if "exceptval" in pr: info.exceptval = pr["exceptval"]
  if "exceptvalcheck" in pr:
    info.exceptval = pr["exceptvalcheck"]
    info.exceptCheck = true
  info.extern = externOf(pr, nd.name)
  if info.extern != nil:
    info.name = nd.name
    if n.kind == nkMethodDef:
      t.fail(n, "an imported C function cannot be a method")
  elif n[6].kind == nkEmpty:
    return   # forward declaration; the definition is emitted later
  let fp = n[3]
  let lent = if fp[0].kind != nkEmpty: modified(fp[0], "lent") else: nil
  if lent != nil:
    info.lentRet = true
    info.ret = t.resolveType(lent)
  elif fp[0].kind != nkEmpty and typeHead(fp[0]) == "auto":
    info.autoRet = true
  else:
    info.ret = if fp[0].kind == nkEmpty: nil else: t.resolveType(fp[0])
  var ownerName = ""
  for i, defs in fp.sons[1..^1]:
    var tn = defs[^2]
    let sunk = modified(tn, "sink")
    if sunk != nil: tn = sunk
    if tn.kind == nkVarTy:
      # `x: var T`: passed by reference, as Nim does to a C function: a
      # pointer, read and written as `x[0]`, that callers fill with
      # `cython.address(arg)`.
      var pt = t.resolveType(tn[0])
      if pt == nil: continue
      if isCSeq(pt) and (info.flavor == pfCdef or info.extern != nil):
        # (a `seq` of C values: the seq itself, which the callee changes in
        # place, a whole assignment too)
        let r = CyType()
        r[] = stripConst(pt)[]
        r.byRef = true
        for nameNode in defs.sons[0..^3]:
          info.params.add Param(name: identText(nameNode), typ: r,
            default: defs[^1], kind: pkNormal)
        continue
      if stripConst(pt).kind in {tkPy, tkClass} and info.flavor != pfCdef:
        t.fail(defs, "`var " & pyAnn(pt) & "`: a `var` parameter of a " &
          "Python type needs a cdef proc: Python callers cannot pass a variable")
      if stripConst(pt).kind in {tkPy, tkClass} and info.extern == nil:
        # (of a Python type: the proc gives its new value back with its
        # result, and each call stores it in the caller's variable)
        let r = CyType()
        r[] = stripConst(pt)[]
        r.outVar = true
        for nameNode in defs.sons[0..^3]:
          info.outs.add info.params.len
          info.params.add Param(name: identText(nameNode), typ: r,
            default: defs[^1], kind: pkNormal)
        continue
      if stripConst(pt).kind notin {tkPrim, tkNamed, tkPtr}:
        t.fail(defs, "`var " & pyAnn(pt) & "`: only a C type or a Python " &
          "object can be passed by reference")
      elif info.flavor != pfCdef and info.extern == nil:
        t.fail(defs, "a `var` parameter needs a cdef proc: Python callers " &
          "cannot pass a variable by reference")
      else:
        pt = newPtr(pt)
        pt.byRef = true
      for nameNode in defs.sons[0..^3]:
        info.params.add Param(name: identText(nameNode), typ: pt,
          default: defs[^1], kind: pkNormal)
      continue
    let head = typeHead(tn)
    var kind = pkNormal
    var pt: CyType = nil
    case head
    of "auto": discard
    of "varargs":
      kind = pkVarargs
      if tn.kind == nkBracketExpr and typeHead(tn[1]) != "Pyobject":
        pt = t.resolveType(tn[1])
    of "Pykwargs":
      kind = pkKwargs
      pt = dictType   # what `**kwargs` holds
    of "Kwonly": kind = pkKwOnly
    of "Posonly": kind = pkPosOnly
    of "typedesc":
      if i == 0 and tn.kind == nkBracketExpr:
        # Nim's proc of a type (`C.f(x)`), which has no value when the
        # program runs, is a static method. Python's class method, given
        # the class it is called on (maybe a subclass), is marked, but for
        # those Python makes so itself; `__new__` takes the class too.
        ownerName = identText(tn[1])
        if info.name in ["__init_subclass__", "__class_getitem__", "__new__"]:
          info.isClassMethod = true
        info.isStatic = not info.isClassMethod
        for nameNode in defs.sons[0..^3]:
          let pname = identText(nameNode)
          if info.isClassMethod:
            info.params.add Param(name: pname, typ: nil, default: defs[^1])
        continue
      t.fail(defs, "typedesc is only for the first parameter")
    else:
      if tn.kind != nkEmpty: pt = t.resolveType(tn)
    if tn.kind == nkEmpty and defs[^1].kind == nkEmpty:
      # (as Nim says it: `proc f(x)` is no declaration of `x`)
      t.fail(defs, "parameter '" & identText(defs[0]) & "' requires a " &
        "type; write `PyObject` for any Python object")
    if pt == nil and kind == pkNormal and defs[^1].kind != nkEmpty and
        tn.kind == nkEmpty:
      pt = t.typeOfExpr(defs[^1])
    for nameNode in defs.sons[0..^3]:
      info.params.add Param(name: identText(nameNode), typ: pt,
        default: defs[^1], kind: kind, sink: sunk != nil)
  # Methods: a first parameter `self: C` (or a typedesc) of a class
  # declared in this module.
  if ownerName.len == 0 and info.params.len > 0 and
      info.params[0].name == "self" and fp.len > 1 and
      fp[1][^2].kind != nkEmpty:
    ownerName = identText(fp[1][^2])
  var owner: TypeInfo = nil
  if ownerName.len > 0:
    owner = t.types.getOrDefault(norm(ownerName))
    if owner != nil and (owner.foreign or owner.kind != okClass):
      owner = nil
  if info.extern != nil or nested:
    owner = nil   # an imported C function or a closure: no method
  if n.kind == nkMethodDef and owner == nil and info.extern == nil:
    t.fail(n, "a method's first parameter must be a class of this module")
    return
  if (info.isStatic or info.isClassMethod or info.isProperty or
      info.isSetter) and owner == nil:
    t.fail(n, "a static/class method or property needs a class of this " &
      "module as its first parameter")
    return
  if owner != nil and info.extern == nil:
    # Nim's names for what Python spells as special methods: a class's own
    # `=repr`, `=bool`, `=eq`, `=hash`, `$`, `len`, `[]`, `[]=`, `=del`, `contains`, the
    # buffer protocol's `=getbuffer`/`=releasebuffer` and `items` iterator.
    let special =
      if info.isIter:
        (if info.name == "items" and info.params.len == 1: "__iter__" else: "")
      else:
        case info.name & "/" & $info.params.len
        of "__repr__/1": "__repr__"
        of "__bool__/1": "__bool__"
        of "$/1": "__str__"
        of "len/1": "__len__"
        of "[]/2": "__getitem__"
        of "[]=/3": "__setitem__"
        of "=del/2": "__delitem__"
        of "=del/1": "__del__"
        of "contains/2": "__contains__"
        of "__getbuffer__/3": "__getbuffer__"
        of "__releasebuffer__/2": "__releasebuffer__"
        else: ""
    if info.name == "__new__" and not owner.pyclass:
      t.fail(n, "`=new` is a Python class's (`{.pyclass.}`): Cython has no " &
        "`__new__` for an extension type; use `=cinit`")
    if info.name == "__init_subclass__" and not owner.pyclass:
      t.fail(n, "`=init_subclass` is a Python class's (`{.pyclass.}`): " &
        "Cython has no `__init_subclass__` for an extension type")
    if special == "__del__" and not owner.pyclass:
      t.fail(n, "`=del` without a key would be `__del__`, which Cython " &
        "drops from limited-API builds for Python before 3.15, silently; " &
        "free a resource in `=destroy` (see the README's \"Destructors " &
        "and the GC\"), or give it an object of its own that does")
    if special.len > 0:
      info.name = special
      info.flavor = pfDef
    elif info.name.len > 4 and info.name.startsWith("__") and
        info.name.endsWith("__"):
      info.flavor = pfDef   # `=lt` and the like: Python calls them
  if owner != nil and owner.pyclass: info.flavor = pfDef
  if n.kind == nkMethodDef and info.name.len > 4 and
      info.name.startsWith("__") and info.name.endsWith("__"):
    # Python finds a special method through the type's slot, overriding it
    # itself; there is no vtable entry for `method` to claim.
    t.fail(n, shownName(info) & " is a special method, which Python dispatches " &
      "itself; declare it with `proc`")
    return
  if info.isProperty or info.isSetter or info.isIter:
    # (a generator is Python's: Cython has no cdef one, of a class or not)
    if info.flavor == pfCdef and "cpdef" notin pr and
        (owner != nil or info.isIter):
      info.flavor = pfDef
  if owner != nil and n.kind == nkMethodDef and "base" notin pr and
      info.flavor == pfCdef:
    # (an override of a cpdef method is one too, as Cython requires)
    var base = owner.base
    while base.len > 0:
      let ti = if base in t.types: t.types[base]
               else: t.foreignTypes.getOrDefault(base)
      if ti == nil: break
      if ti.methods.anyIt(norm(it.nimName) == norm(info.nimName) and
          it.flavor == pfCpdef and not it.isSetter):
        info.flavor = pfCpdef
        break
      base = ti.base
  var asFunction = false
  if owner != nil and n.kind != nkMethodDef and info.extern == nil and
      not (info.isStatic or info.isClassMethod):
    # Only `method` puts a proc in the class's vtable (a cdef or cpdef
    # method); a cdef proc taking `self: C` is a plain function of the
    # module. Python methods (`def`, properties, special methods) are the
    # class's own either way.
    case info.flavor
    of pfCpdef:
      t.fail(n, "a cpdef proc of class " & owner.name & " is a method in " &
        "its vtable; declare it with `method`")
      return
    of pfCdef:
      # Nim would dispatch `x.f()` to the method of x's class (or a
      # base's) of that name; Cython would too, never reaching this proc.
      let m = t.memberOf(owner, info.name)
      if m != nil and m.kind == syMethod:
        t.fail(n, "proc " & info.name & " of class " & owner.name & " has " &
          "the name of a method of " & owner.name & " or a base; declare " &
          "it with `method` to override it, or rename it")
        return
      owner = nil
      asFunction = true
    of pfDef: discard
  if info.flavor != pfCdef and info.extern == nil:
    # cpdef/def procs get a Python-callable entry point; Cython can't convert
    # Python objects to C pointers/arrays there.
    let special = info.name.startsWith("__") and info.name.endsWith("__")
    for i, p in info.params:
      if owner != nil and i == 0 or special: continue
      if p.typ != nil and stripConst(p.typ).kind in {tkPtr, tkArray}:
        t.fail(n, "parameter '" & p.name & "' has a C pointer/array type, " &
          "but " & $info.flavor & " procs are callable from Python; " &
          "make the proc cdef (drop {." & $info.flavor & ".})")
    if info.ret != nil and stripConst(info.ret).kind in {tkPtr, tkArray}:
      t.fail(n, "a " & $info.flavor & " proc cannot return a C pointer/array")
  # Decorators, in pragma order (the flavor first).
  case info.flavor
  of pfCdef:
    if info.extern == nil: info.decorators.add "@cython.cfunc"
  of pfCpdef: info.decorators.add "@cython.ccall"
  of pfDef: discard
  if info.isStatic: info.decorators.add "@staticmethod"
  # `{.raises: [].}`: nothing escapes, which Cython spells `noexcept` (a
  # Python function always reports its exceptions).
  if owner != nil and (if n.kind == nkMethodDef: "base" notin pr
                       else: info.flavor != pfCdef):
    # An override raises no more than the method it overrides: a `method`'s
    # in the vtable, or a Python method's, which Python looks up.
    var base = owner.base
    var found: ProcInfo = nil
    var foundIn = ""
    while base.len > 0 and found == nil:
      let ti = if base in t.types: t.types[base]
               else: t.foreignTypes.getOrDefault(base)
      if ti == nil: break
      for m in ti.methods:
        if norm(m.nimName) == norm(info.nimName) and m.hasRaises and
            m.isSetter == info.isSetter and
            (m.flavor == pfCdef) == (info.flavor == pfCdef):
          found = m
          foundIn = ti.name
      base = ti.base
    if found != nil:
      if not info.hasRaises:
        info.hasRaises = true
        info.raises = found.raises
        info.raisesFrom = foundIn & "." & found.nimName
      else:
        for e in info.raises:
          if not found.raises.anyIt(t.excIsA(e, it)):
            t.fail(n, "an override may raise only what the method it " &
              "overrides allows, {.raises: [" & found.raises.join(", ") &
              "].}; " & e & " is not among them")
  if info.outs.len > 0 and (owner != nil or info.exceptval != nil or
      info.isIter or info.inline):
    t.fail(n, "a `var` parameter of a Python type is a module's proc's " &
      "(not a method's, an iterator's or an inline or {.exceptval.} one's)")
  let pyResult = info.autoRet or info.outs.len > 0 or (info.ret != nil and
    stripConst(info.ret) != nil and stripConst(info.ret).kind in {tkPy, tkClass})
  info.borrowed = "borrowed" in pr and info.extern != nil
  if info.borrowed and not pyResult:
    t.fail(n, "{.borrowed.} is of an imported C function's object result")
  info.noexcept = info.hasRaises and info.raises.len == 0 and
    info.flavor != pfDef and not pyResult   # Python reports its own errors
  if info.extern != nil and info.raises.len > 0 and info.exceptval == nil:
    t.fail(n, "an imported C function can report an exception only " &
      "through an error value: add {.exceptval: v.} (or exceptvalCheck), " &
      "or declare {.raises: [].}")
  if info.noexcept and info.exceptval != nil:
    t.fail(n, "{.raises: [].} says nothing is raised, so there is no " &
      "error value to return; drop {.exceptval.}")
  for p in pragmaList(n[4]):
    case pragmaKey(p)
    of "inline": info.decorators.add "@cython.inline"
    of "nogil": info.decorators.add "@cython.nogil"
    of "raises":
      if info.noexcept: info.decorators.add "@cython.exceptval(check=False)"
    of "exceptval", "exceptvalcheck": info.decorators.add "@" & t.exceptSpec(info, false)
    of "withgil": info.decorators.add "@cython.with_gil"
    of "final":
      if owner != nil and not owner.final and info.flavor == pfCpdef:
        t.fail(n, "a cpdef method can be {.final.} only in a {.final.} " &
          "class, as Cython requires; mark " & owner.name &
          " {.final.}, or make the method cdef")
      info.decorators.add "@cython.final"
    of "binding": info.decorators.add "@cython.binding(True)"
    of "property":
      # (a setter, `name=`, is the property's already: `@name.setter`)
      if not info.isSetter: info.decorators.add "@property"
    of "classmethod":
      if info.name == "__new__":
        t.fail(n, "`=new` takes its class without {.classmethod.}, as " &
          "Python's `__new__` does")
      info.decorators.add "@classmethod"
    of "decorator":
      if p.kind == nkExprColonExpr: info.decorators.add "@" & t.exprCode(p[1])
    else: discard
  if info.noexcept and "raises" notin pr:
    # inherited from the overridden method: Cython wants it repeated
    info.decorators.add "@cython.exceptval(check=False)"
  if info.isSetter: info.decorators.insert("@" & info.name & ".setter", 0)
  let isMethod = owner != nil
  let firstParams = if isMethod and not info.isStatic: 1 else: 0
  let own = info.params[min(firstParams, info.params.len)..^1]
  info.sym = Sym(kind: syProc, outName: safeName(info.name), typ: info.ret,
    outs: info.outs, params: own.mapIt(it.typ), sinks: own.mapIt(it.sink),
    sinkNames: own.filterIt(it.sink).mapIt(norm(it.name)),
    lentRet: info.lentRet,
    flavor: info.flavor, discardable: "discardable" in pr,
    exported: info.exported, isIter: info.isIter, hasRaises: info.hasRaises,
    raises: info.raises, isExtern: info.extern != nil, info: info)
  if isMethod:
    info.isMethod = true
    info.owner = norm(owner.name)
    info.sym.kind = syMethod
    if not nested and not t.uniqueMember(n, owner, info): return
    if not nested: owner.methods.add info   # a closure is no member
    if staticDef(info, owner) and not nested:
      # The body is a cdef function, which Nim's calls of the proc go to; the
      # Python method calls it.
      let tw = ProcInfo()
      tw[] = info[]
      tw.twin = ""
      tw.isTwin = true
      tw.isProperty = false
      tw.isSetter = false
      tw.name = "_" & owner.name & "_" & info.name &
        (if info.isSetter: "_setter" else: "")
      tw.flavor = pfCdef
      tw.decorators = @["@cython.cfunc"]
      tw.isMethod = false
      tw.owner = ""
      tw.exported = owner.exported
      tw.sym = Sym(kind: syProc, outName: tw.name, typ: info.ret,
        params: info.sym.params, flavor: pfCdef, info: tw)
      info.twin = tw.name
      t.procs.add tw
  elif not nested:
    let k = norm(identText(n[0]))
    let prev = t.globals.getOrDefault(k)
    if prev != nil and prev.kind == syProc and k in t.importedProcs:
      # Nim overloads the from-imported `f` with this one.
      t.renameImported(k, prev, info.sym)
    elif prev != nil and prev.kind == syProc:
      # Nim overloads by parameter types; a Python module has one `f`.
      t.fail(n, "a proc named " & info.name & " is already declared or " &
        "imported here, and a Python module has one " & info.name &
        "; rename one" & (if asFunction: ", or make it a `method`" else: ""))
    t.globals[k] = info.sym
    if info.flavor == pfDef and info.extern == nil and not info.isIter and
        info.params.allIt(it.kind == pkNormal) and
        (isCSeq(info.ret) or info.params.anyIt(isCSeq(it.typ))):
      # A `seq` of C values crosses into Python as a list: the body is a
      # cdef function, which Nim's calls go to; the def converts.
      let tw = ProcInfo()
      tw[] = info[]
      tw.twin = ""
      tw.isTwin = true
      tw.name = "_ntc_" & info.name
      tw.flavor = pfCdef
      tw.decorators = @["@cython.cfunc"]
      tw.sym = Sym(kind: syProc, outName: tw.name, typ: info.ret,
        params: info.sym.params, sinks: info.sym.sinks,
        sinkNames: info.sym.sinkNames, flavor: pfCdef, exported: info.exported,
        hasRaises: info.hasRaises, raises: info.raises, info: tw)
      info.twin = tw.name
      t.globals[k] = tw.sym
      t.procs.add tw
  if not nested: t.procs.add info
  t.lastProc = info
  if info.extern != nil:
    t.externs.add ExternItem(kind: eiProc, header: info.extern.header,
      info: info, node: n)

proc exceptSpec(t: var Translator; info: ProcInfo; suffixForPxd: bool): string =
  ## `cython.exceptval(v, check=...)` or, for the .pxd, ` except[?] v`.
  let v = t.exprCode(info.exceptval)
  if suffixForPxd:
    " except" & (if info.exceptCheck: "? " else: " ") & v
  else:
    "cython.exceptval(" & v & ", check=" &
      (if info.exceptCheck: "True" else: "False") & ")"

proc cythonCall(n: PNode; name: string): bool =
  ## Whether `n` is a call `cython.<name>(...)`.
  n.kind in {nkCall, nkCommand} and n[0].kind == nkDotExpr and
    n[0][0].kind == nkIdent and identText(n[0][0]) == "cython" and
    identText(n[0][1]) == name

var ctResults: Table[string, string]
var staticEcho* = true
  ## Whether what a `static:` block prints is shown: not where Nim's
  ## checker runs it too, and shows it.
  ## what each script run by `runNim` printed, for the files of one run

proc selfContained(script: string): bool =
  ## Whether what `script` prints can depend on nothing but its text, the
  ## defines and the Nim running it: it reads no file, environment or clock.
  ## (Erring on the side of "no" only costs a run of Nim.)
  # (`{.compileTime.}` itself is in the message a script ends with.)
  let text = script.toLowerAscii.replace("_", "").replace("{.compiletime.}", "")
  for word in ["read", "slurp", "exec", "gorge", "env", "exists", "listfiles",
      "listdirs", "walk", "compiledate", "compiletime", "sourcepath",
      "currentdir", "param"]:
    if word in text: return false
  true

proc runNim(t: var Translator; n: PNode; script, what: string; quiet = false): string =
  ## Runs `script` with `nim e` (NimScript) and returns what it printed, or
  ## "" after reporting a failure to evaluate `what`. A result is kept for
  ## the rest of the run, and that of a `selfContained` script for later
  ## runs too, in the temp dir (`NIMTOCY_NO_CACHE=1` turns that off).
  var nim = getEnv("NIMTOCY_NIM")
  if nim.len == 0: nim = findExe("nim")
  if nim.len == 0:
    t.fail(n, what & " needs `nim` on PATH (or set NIMTOCY_NIM)")
    return
  let dir = getTempDir() / "nimtocy-ct"
  var key = nim & "\n"
  try:
    let info = getFileInfo(nim)
    key.add $info.size & " " & $info.lastWriteTime.toUnix & "\n"
  except OSError: discard
  key.add t.defines.join(" ") & "\n" & script
  if key in ctResults: return ctResults[key]
  let onDisk = selfContained(script) and getEnv("NIMTOCY_NO_CACHE").len == 0
  let saved = dir / ("r" & toHex(cast[uint64](hash(key))) & ".txt")
  if onDisk and fileExists(saved):
    # The file holds the key too: a hash can collide.
    let text = try: readFile(saved) except IOError: ""
    if text.startsWith(key & "\0") and text.len > key.len + 1:
      result = text[key.len + 1 .. ^1]
      ctResults[key] = result
      return
  createDir(dir)
  let file = dir / ("ct" & $getCurrentProcessId() & ".nims")
  writeFile(file, script)
  var cmd = quoteShell(nim) & " e --hints:off --colors:off"
  for d in t.defines: cmd.add " " & quoteShell("-d:" & d)
  let (output, code) = execCmdEx(cmd & " " & quoteShell(file))
  removeFile(file)
  result = output.strip(leading = false, chars = {'\n', '\r'})
  if (code != 0 or result.len == 0) and quiet:
    ctResults[key] = ""
    return ""
  if code != 0 or result.len == 0:
    # Nim's messages, without its positions, which are in the script
    var msgs: seq[string]
    for line in output.splitLines:
      let at = line.find(") Error: ")
      if at >= 0: msgs.add line[at + 9 .. ^1]
    var said = if msgs.len > 0: msgs.join("; ") else: output.strip
    # (without the script's own path and position: `x.nims(6, 3) `)
    var at = said.find(".nims(")
    while at >= 0:
      var start = at
      while start > 0 and said[start - 1] notin {' ', '\n'}: dec start
      let stop = said.find(") ", at)
      if stop < 0: break
      said = said[0 ..< start] & said[stop + 2 .. ^1]
      at = said.find(".nims(")
    t.fail(n, "compile-time evaluation of " & what & " failed: " & said)
    return ""
  ctResults[key] = result
  if onDisk:
    # (Renamed into place: another nimtocy may be writing the same result.)
    try:
      writeFile(saved & "." & $getCurrentProcessId(), key & "\0" & result)
      moveFile(saved & "." & $getCurrentProcessId(), saved)
    except IOError, OSError: discard

proc isStaticTemplate(n: PNode): bool =
  ## A template whose parameters are all `static[T]`: each call is a
  ## constant, which Nim computes when translating.
  if n.kind != nkTemplateDef or n[2].kind != nkEmpty: return false
  for i in 1 ..< n[3].len:
    let ty = n[3][i][^2]
    if not (ty.kind == nkStaticTy or
        ty.kind in {nkBracketExpr, nkCall, nkCommand} and ty.len == 2 and
        ty[0].kind == nkIdent and norm(identText(ty[0])) == "static"):
      return false
  true

proc isCompileTimeProc(n: PNode): bool =
  isStaticTemplate(n) or n.kind in {nkProcDef, nkFuncDef} and
    ("compiletime" in pragmaTable(n[4]) or
     "compiletime" in nameDef(n[0]).pragmas)

proc identsIn(n: PNode; acc: var HashSet[string]) =
  case n.kind
  of nkIdent, nkAccQuoted: acc.incl norm(identText(n))
  of nkCharLit..nkTripleStrLit, nkEmpty, nkNilLit: discard
  else:
    for i in 0 ..< n.safeLen: identsIn(n[i], acc)

proc ctScript(t: Translator; uses: PNode): string =
  ## NimScript declaring the `{.compileTime.}` procs, and the module's
  ## consts that `uses` refers to (directly or through other consts), after
  ## its imports of Nim's library.
  for it in t.stdImports: result.add it & "\n"
  var needed: HashSet[string]
  identsIn(uses, needed)
  var consts: seq[PNode]
  var changed = true
  while changed:
    changed = false
    for d in t.whenDecls:
      if d.kind == nkConstDef and d notin consts and
          d.sons[0..^3].anyIt(norm(identText(it)) in needed):
        consts.add d
        identsIn(d[^1], needed)
        changed = true
  for d in t.whenDecls:
    if d.kind == nkConstDef:
      if d in consts:
        result.add "const " & renderTree(d, {renderNoComments}) & "\n"
    else:
      result.add renderTree(d, {renderNoComments}).replace(
        "{.compileTime.}", "") & "\n\n"

proc whenCond(t: var Translator; n: PNode): bool =
  ## Evaluates a `when` condition, as Nim would when compiling.
  case n.kind
  of nkIdent:
    case norm(identText(n))
    of "true": return true
    of "false": return false
    of "ismainmodule": return false   # an extension module is imported
    else: discard
  of nkPar:
    if n.len == 1: return t.whenCond(n[0])
  of nkPrefix:
    if identText(n[0]) == "not": return not t.whenCond(n[1])
  of nkInfix:
    case identText(n[0])
    of "and": return t.whenCond(n[1]) and t.whenCond(n[2])
    of "or": return t.whenCond(n[1]) or t.whenCond(n[2])
    else: discard
  of nkCall, nkCommand:
    if n[0].kind == nkIdent and norm(identText(n[0])) in
        ["declared", "declaredinscope", "compiles"]:
      t.fail(n, "`" & identText(n[0]) & "` can't be evaluated when " &
        "translating: NimToCy evaluates a `when` condition without the " &
        "module's other declarations")
      return false
  else: discard
  let cond = renderTree(n, {renderNoComments})
  let script = t.ctScript(n) & "echo (" & cond & ")\n"
  var text = t.ctCache.getOrDefault(script)
  if text.len == 0:
    text = t.runNim(n, script, "`when " & cond & "`")
    t.ctCache[script] = text
  case text
  of "true": true
  of "false": false
  of "": false
  else:
    t.fail(n, "a `when` condition must be a bool")
    false

proc whenBranch(t: var Translator; w: PNode): PNode =
  ## The body of the branch of `when` statement `w` that is taken, or nil.
  for br in w:
    case br.kind
    of nkElifBranch, nkElifExpr:
      if t.whenCond(br[0]): return br[1]
    of nkElse, nkElseExpr: return br[0]
    else: discard

proc resolveWhens(t: var Translator; n: PNode) =
  ## Replaces each `when` below `n` by the branch taken.
  if n.safeLen == 0 or isCompileTimeProc(n): return   # (plain Nim)
  var sons: seq[PNode]
  for c in n.sons:
    if c.kind notin {nkWhenStmt, nkRecWhen}:
      t.resolveWhens(c)
      sons.add c
      continue
    let b = t.whenBranch(c)
    if n.kind in {nkStmtList, nkStmtListExpr, nkRecList}:
      if b != nil:
        let body = (if b.kind in {nkStmtList, nkRecList}: b
                    else: newTree(n.kind, b))
        t.resolveWhens(body)
        sons.add body.sons
    elif b == nil:
      sons.add newTree(nkDiscardStmt, newNode(nkEmpty))
    else:
      var b = b
      if b.kind == nkStmtList and b.len == 1: b = b[0]
      let wrap = newTree(nkStmtList, b)
      t.resolveWhens(wrap)
      sons.add (if wrap.len == 1: wrap[0] else: wrap)
  n.sons = sons

proc resolveTopWhens(t: var Translator; n: PNode; acc: var seq[PNode]) =
  ## Module level: in order, so that a condition sees the consts and
  ## `{.compileTime.}` procs declared before it, also in branches taken.
  for c in n:
    if c.kind == nkWhenStmt:
      let b = t.whenBranch(c)
      if b != nil:
        t.resolveTopWhens(if b.kind == nkStmtList: b
                          else: newTree(nkStmtList, b), acc)
      continue
    if c.kind == nkConstSection:
      for d in c:
        if d.kind == nkConstDef: t.whenDecls.add d
    elif isCompileTimeProc(c):
      t.whenDecls.add c
    t.resolveWhens(c)
    acc.add c

proc collect(t: var Translator; module: PNode) =
  var top: seq[PNode]
  t.resolveTopWhens(module, top)
  module.sons = top
  t.computePushed(module)
  for i, n in module:
    case n.kind
    of nkImportStmt, nkFromStmt, nkIncludeStmt, nkExportStmt: t.collectImport(n)
    of nkTypeSection:
      for td in n:
        if td.kind == nkTypeDef: t.registerTypeName(td, t.pushed[i])
    else: discard
  for n in module:
    if n.kind in {nkConstSection, nkVarSection, nkLetSection}:
      for d in n:
        # (`cython.struct(...)` and `cython.typedef(...)` are C types)
        if d.kind in {nkIdentDefs, nkConstDef} and
            not (cythonCall(d[^1], "struct") or cythonCall(d[^1], "typedef")):
          for nameNode in d.sons[0..^3]: t.pyValues.incl norm(identText(nameNode))
          if d[^1].kind == nkBracketExpr and d[^1][0].kind == nkIdent and
              d[^1][0].ident.s == "Literal":
            for nameNode in d.sons[0..^3]:
              t.literalNames.incl norm(identText(nameNode))
  for ti in t.typeOrder: t.fillType(ti)
  for i, n in module:
    case n.kind
    of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef:
      t.collectProc(n, t.pushed[i])
    of nkTemplateDef:
      if isStaticTemplate(n):
        # Plain Nim, as a {.compileTime.} proc: calls become their value.
        t.ctProcs[norm(nameDef(n[0]).name)] = n
      else:
        t.fail(n, "templates are unsupported, except one whose parameters " &
          "are all `static[T]`, which Nim evaluates when translating")
    of nkMacroDef: t.fail(n, "macros are unsupported")
    of nkConverterDef: t.fail(n, "converters are unsupported")
    of nkConstSection, nkVarSection, nkLetSection:
      for d in n:
        if d.kind in {nkIdentDefs, nkConstDef}:
          let typ =
            if d[^2].kind != nkEmpty: t.resolveType(d[^2])
            elif d[^1].kind != nkEmpty: t.typeOfExpr(d[^1])
            else: nil
          let init = d[^1]
          let fnPtr = init.kind == nkCall and init.len == 2 and
            init[0].kind == nkDotExpr and
            init[0][0].kind == nkIdent and identText(init[0][0]) == "cython" and
            identText(init[0][1]) == "typedef" and
            init[1].kind in {nkStrLit..nkTripleStrLit} and "(*" in init[1].strVal
          for nameNode in d.sons[0..^3]:
            let nd = nameDef(nameNode)
            if fnPtr: t.fnPtrTypedefs.incl norm(identText(nameNode))
            t.globals[norm(identText(nameNode))] = Sym(
              kind: if n.kind == nkConstSection: syConst else: syVar,
              outName: safeName(nd.name), typ: typ)
            let ext = externOf(merged(t.pushed[i], nd.pragmas), nd.name)
            if ext != nil:
              if typ == nil: t.fail(d, "an imported variable needs a type")
              t.externs.add ExternItem(kind: eiVar, header: ext.header, node: d,
                v: ExternVar(name: nd.name, cname: ext.cname, typ: typ))
              if n notin t.externNodes: t.externNodes.add n
    else: discard
  t.externs = t.externs.sortedByIt((lineOf(it.node), colOf(it.node)))

# ---------------------------------------------------------------------------
# expression typing (best effort; nil = unknown)

const
  stdintLimits = ["INT8_MIN", "INT8_MAX", "UINT8_MAX", "INT16_MIN",
    "INT16_MAX", "UINT16_MAX", "INT32_MIN", "INT32_MAX", "UINT32_MAX",
    "INT64_MIN", "INT64_MAX", "UINT64_MAX", "PTRDIFF_MIN", "PTRDIFF_MAX",
    "SIZE_MAX"]
  limitsLimits = ["CHAR_MIN", "CHAR_MAX", "SCHAR_MIN", "SCHAR_MAX",
    "UCHAR_MAX", "SHRT_MIN", "SHRT_MAX", "USHRT_MAX", "INT_MIN", "INT_MAX",
    "UINT_MAX", "LONG_MIN", "LONG_MAX", "ULONG_MAX", "LLONG_MIN", "LLONG_MAX",
    "ULLONG_MAX"]

proc intLimit(ty: CyType; high: bool): string =
  ## `high(T)`/`low(T)` of an integer type: C's own name for the limit, from
  ## `<stdint.h>` or `<limits.h>` (cimported when used), so it is right on
  ## every platform. "" when `ty` is not a C integer.
  let s = stripConst(ty)
  if s == nil or s.kind notin {tkPrim, tkNamed}: return ""
  let stem = case s.cName
    of "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t",
        "uint32_t", "uint64_t": s.cName[0..^3].toUpperAscii
    of "Py_ssize_t", "ptrdiff_t": "PTRDIFF"
    of "size_t": "SIZE"
    of "char": "UCHAR"   # (Nim's, `'\0' .. '\xFF'`: see `pyAnn`)
    of "signed char": "SCHAR"
    of "unsigned char": "UCHAR"
    of "short": "SHRT"
    of "unsigned short": "USHRT"
    of "int": "INT"
    of "unsigned int": "UINT"
    of "long": "LONG"
    of "unsigned long": "ULONG"
    of "long long": "LLONG"
    of "unsigned long long": "ULLONG"
    else:
      return if s.kind == tkNamed and s.base != nil: intLimit(s.base, high)
             else: ""
  let name = if high: stem & "_MAX"
             elif stem[0] == 'U' or stem == "SIZE": "0"
             else: stem & "_MIN"
  # (Cython's `libc.stdint` has `PTRDIFF_MAX` an anonymous enum, which it
  # takes for an `int`: made an object, it would be cut short)
  if stem == "PTRDIFF": "cython.cast(cython.Py_ssize_t, " & name & ")" else: name

proc checkCond(t: var Translator; n: PNode)

proc isBitwise(t: var Translator; n: PNode): bool =
  ## Whether the `and`/`or`/`xor` infix `n` works on integers, as in Nim.
  ## An integer variable decides for an operand whose type is not known; a
  ## literal does not, so that `value or 0` stays Python's.
  proc literal(n: PNode): bool =
    var n = n
    while n.kind == nkPar and n.len == 1: n = n[0]
    n.kind in {nkCharLit..nkUInt64Lit}
  proc operand(t: var Translator; n: PNode): CyType =
    # an `if` expression has the type of its branches, which agree in Nim
    var n = n
    while n.kind in {nkPar, nkStmtList, nkStmtListExpr} and n.len == 1: n = n[0]
    if n.kind in {nkIfExpr, nkIfStmt}:
      for branch in n:
        let bt = operand(t, branch[^1])
        if bt != nil: return bt
      nil
    else: t.typeOfExpr(n)
  let a = operand(t, n[1])
  let b = operand(t, n[2])
  if isIntLike(a) and isIntLike(b): true
  elif isIntLike(a) and b == nil: not literal(n[1])
  elif isIntLike(b) and a == nil: not literal(n[2])
  else: false

proc plainCallProc(t: var Translator; fname: string; args: seq[PNode]): Sym =
  ## The proc or method `f(args)` calls, when this module can tell: as
  ## `callExpr` resolves it.
  let s = t.lookupProc(fname, if args.len > 0: t.typeOfExpr(args[0]) else: nil)
  if s != nil and s.kind in {syProc, syMethod} and
      not (args.len > 0 and t.misfits(s, t.typeOfExpr(args[0]))):
    return s
  if args.len > 0:
    let ty = t.typeOfExpr(args[0])
    let ti = t.typeInfoOf(ty)
    let m = if ti != nil: t.memberOf(ti, fname) else: nil
    if m != nil: return (if m.kind == syMethod: m else: nil)
    return t.ufcsProc(ty, fname)[1]

proc checkCond(t: var Translator; n: PNode) =
  ## As in Nim, a condition is a `bool`: a C pointer or a class instance is
  ## not one, and is tested against `nil`. (A Python value keeps Python's
  ## truthiness, which `cy.nim`'s `toBool` stands for.)
  var n = n
  while n.kind == nkPar and n.len == 1: n = n[0]
  if n.kind == nkPrefix and identText(n[0]) == "not":
    t.checkCond(n[1])
    return
  if n.kind == nkInfix and identText(n[0]) in ["and", "or"] and
      not t.isBitwise(n):
    t.checkCond(n[1])
    t.checkCond(n[2])
    return
  if not (n.kind == nkInfix and identText(n[0]) in cmpOps) and t.pyValue(n):
    t.note(n, @["Exception"], "the truth of a Python value")
  let ty = t.typeOfExpr(n)
  if isPtr(ty):
    t.fail(n, "a pointer is not a bool, as in Nim; test it with `== nil` " &
      "or `!= nil`")
  elif isClass(ty):
    let ti = t.typeInfoOf(ty)
    var msg = "an instance of " & stripConst(ty).pyName & " is not a " &
      "bool, as in Nim; test it with `== nil` or `!= nil`"
    if ti != nil:
      for (hook, call) in [("__bool__", "`=bool`"), ("__len__", "`len`")]:
        let m = t.memberOf(ti, hook)
        if m != nil:
          msg.add " (Python's truth test would call its " & call &
            "; call that to mean it)"
          break
    t.fail(n, msg)

proc moduleCtCall(t: Translator; n: PNode): PNode

proc typeOfExpr(t: var Translator; n: PNode): CyType =
  case n.kind
  of nkCharLit: charType
  of nkIntLit..nkUInt64Lit: intType
  of nkFloatLit..nkFloat128Lit: floatType
  of nkStrLit..nkTripleStrLit: strType
  of nkIdent, nkAccQuoted:
    let name = identText(n)
    if name == "NULL": return newPtr(voidType)
    if norm(name) in ["true", "false"]: return boolType
    if norm(name) == "result" and t.fn.active: return t.fn.ret
    let s = t.lookup(name)
    if s == nil and t.globals.getOrDefault(norm(name)) == nil and
        norm(name) notin t.pyValues and norm(name) notin t.qualified and
        norm(name) notin t.cNames and
        norm(name) in floatConsts.mapIt(norm(it[0])):
      return floatType
    if s != nil and s.kind notin {syProc, syMethod}:
      return if s.typ != nil and s.typ.byRef and s.typ.kind == tkPtr: s.typ.base
             else: s.typ
    if s == nil:
      let q = t.qualifiedSym(name)   # `from libav as lib import X`
      if q != nil and q.kind notin {syProc, syMethod}: return q.typ
    nil
  of nkPar:
    if n.len == 1: t.typeOfExpr(n[0]) else: nil
  of nkIfExpr, nkIfStmt:
    # (a seq of C values, which each branch gives: else untyped, as Python's)
    if n.kind == nkIfStmt and (n.len == 0 or n[^1].kind notin {nkElse, nkElseExpr}):
      return nil
    var r: CyType = nil
    # (a C pointer, which each branch gives or is `nil`)
    var pt: CyType = nil
    var ptrs = true
    for b in n:
      var v = b[^1]
      while v.kind in {nkStmtList, nkStmtListExpr, nkPar} and v.len == 1: v = v[0]
      if v.kind == nkNilLit: continue
      let ty = stripConst(t.typeOfExpr(v))
      if ty == nil or ty.kind != tkPtr or pt != nil and cDecl(pt) != cDecl(ty):
        ptrs = false
        break
      pt = ty
    # (not a `cstring`, which is Python's `str` or None)
    if ptrs and pt != nil and stripConst(pt.base) != nil and
        not (stripConst(pt.base).kind == tkPrim and "char" in stripConst(pt.base).cName):
      return pt
    for b in n:
      var v = b[^1]
      while v.kind in {nkStmtList, nkStmtListExpr} and v.len == 1: v = v[0]
      let ty = t.typeOfExpr(v)
      if isPyKind(stripConst(ty), "list") and stripConst(ty).valueSeq:
        # (a seq of objects, which each branch gives)
        if r != nil and not (isPyKind(stripConst(r), "list") and stripConst(r).valueSeq):
          return nil
      elif not isCSeq(ty) or r != nil and seqKey(ty) != seqKey(r): return nil
      if r == nil: r = ty
    r
  of nkStmtListExpr:
    if n.len == 2 and n[0].kind in {nkVarSection, nkLetSection}:
      t.typeOfExpr(n[1])
    elif n.len == 1: t.typeOfExpr(n[0])
    else: nil
  of nkDotExpr:
    if n[0].kind in {nkIdent, nkAccQuoted} and identText(n[0]) in t.modules:
      let g = t.modules[identText(n[0])].globals.getOrDefault(norm(identText(n[1])))
      return if g != nil and g.kind notin {syProc, syMethod}: g.typ else: nil
    let recvType = t.typeOfExpr(n[0])
    let ti = t.typeInfoOf(recvType)
    let m = if ti != nil: t.memberOf(ti, identText(n[1])) else: nil
    if m != nil and m.kind == syField: m.typ
    elif m != nil and m.kind == syMethod and not m.isIter:
      m.typ   # `x.f`: a property, or a call of method f
    elif m == nil and recvType != nil and recvType.kind != tkPy and
        t.ufcsProc(recvType, identText(n[1]))[1] != nil:
      t.ufcsProc(recvType, identText(n[1]))[1].typ   # `x.f` calls `f(x)`
    elif m == nil and t.dotConversion(n) != nil:
      t.dotConversion(n)   # `x.cint`, a conversion
    elif t.stdProc(identText(n[1]), @[n[0]]).len > 0:
      t.stdType(t.stdProc(identText(n[1]), @[n[0]]), @[n[0]])
    else:
      case norm(identText(n[1]))
      of "len", "high": intType
      of "totable", "toorderedtable": dictType
      of "tohashset": setType
      of "isnil": boolType
      else: nil
  of nkBracketExpr:
    var bt = stripConst(t.typeOfExpr(n[0]))
    let isSlice = n.len == 2 and n[1].kind == nkInfix and
      identText(n[1][0]) in ["..", "..<", "..^", "..<^"]
    if isCSeq(bt): return (if isSlice: bt elif n.len == 2: bt.elem else: nil)
    if isPyKind(bt, "list") and bt.valueSeq:
      # (a seq of objects: a slice is one too; an item, a value if a list)
      return (if isSlice: bt elif n.len == 2: bt.elem else: nil)
    while bt != nil and bt.kind == tkNamed and bt.base != nil:
      bt = stripConst(bt.base)   # `type PP = ptr ptr T`
    if bt == nil or bt.kind notin {tkPtr, tkArray}: nil
    elif not isSlice: bt.base
    elif bt.base != nil and stripConst(bt.base).kind == tkPrim and
        stripConst(bt.base).cName in ["char", "unsigned char", "signed char"]:
      newPy("bytes")   # `p[0..^1]` of a `char *`: a bytes copy
    else: nil
  of nkCast: t.resolveType(n[0])
  of nkCallStrLit:
    case norm(identText(n[0]))
    of "b": newPy("bytes")
    else: strType
  of nkObjConstr: t.resolveType(n[0])
  of nkCall, nkCommand:
    let callee = n[0]
    if n.len == 1 and t.dotConversion(callee) != nil:
      return t.dotConversion(callee)   # `x.cdouble()`
    if callee.kind == nkBracketExpr and callee.len == 2 and
        callee[0].kind in {nkIdent, nkAccQuoted} and
        norm(identText(callee[0])) in ["newseq", "newsequninit", "newseqofcap"] and
        t.lookup(identText(callee[0])) == nil:
      let item = t.resolveType(callee[1])
      return if item != nil and t.seqItemOk(item): t.seqType(item) else: listType
    block:
      let first = if callee.kind == nkDotExpr: callee[0]
                  elif n.len > 1: n[1] else: nil
      if first != nil and first.kind != nkExprEqExpr and
          (callee.kind == nkDotExpr or callee.kind in {nkIdent, nkAccQuoted} and
           t.lookup(identText(callee)) == nil):
        let st = t.typeOfExpr(first)
        if isCSeq(st):
          let f = norm(identText(if callee.kind == nkDotExpr: callee[1] else: callee))
          case f
          of "pop": return stripConst(st).elem
          of "len", "high", "low": return intType
          of "contains": return boolType
          of "$": return strType
          of "topy": return listType
          else: discard
    let unqualified = t.moduleCtCall(n)
    if unqualified != nil: return t.typeOfExpr(unqualified)
    if callee.kind == nkDotExpr:
      if identText(callee[1]) == "__new__" and n.len >= 2 and t.looksLikeType(n[1]):
        return t.resolveType(n[1])   # ``C.`=new`(C)`` is a `C`
      if callee[0].kind in {nkIdent, nkAccQuoted} and
          identText(callee[0]) in t.modules:
        let g = t.modules[identText(callee[0])].globals.getOrDefault(
          norm(identText(callee[1])))
        if g != nil and g.kind == syProc: return g.typ
        let ti = t.modules[identText(callee[0])].types.getOrDefault(
          norm(identText(callee[1])))
        if ti != nil: return t.resolveType(callee)
        return nil
      if t.stdProc(identText(callee[1]), @[callee[0]] & n.sons[1..^1]).len > 0:
        return t.stdType(t.stdProc(identText(callee[1]), @[callee[0]] & n.sons[1..^1]),
          @[callee[0]] & n.sons[1..^1])
      let ti = t.typeInfoOf(t.typeOfExpr(callee[0]))
      let m = if ti != nil: t.memberOf(ti, identText(callee[1])) else: nil
      if m != nil and m.kind == syMethod: return m.typ
      let (_, g) = t.ufcsProc(t.typeOfExpr(callee[0]), identText(callee[1]))
      if g != nil: return g.typ
      return nil
    let name = norm(identText(callee))
    if identText(callee) == "static" and n.len == 2 and t.lookup("static") == nil:
      return t.typeOfExpr(n[1])   # (`static(e)`: e's value)
    if t.stdProc(identText(callee), n.sons[1..^1]).len > 0:
      return t.stdType(name, n.sons[1..^1])
    if name in t.ctProcs:
      let ret = t.ctProcs[name][3][0]
      return if ret.kind == nkEmpty: nil else: t.resolveType(ret)
    if name in ["high", "low"] and n.len == 2 and t.looksLikeType(n[1]):
      return t.resolveType(n[1])   # `high(int32)` is an int32
    case name
    of "len", "high", "low", "ord", "sizeof": return intType
    of "chr": return charType
    of "addr":
      let inner = t.typeOfExpr(n[1])
      return if inner != nil: newPtr(inner) else: nil
    of "isnil": return boolType
    of "$": return strType
    else: discard
    if t.looksLikeType(callee): return t.resolveType(callee)
    let s = t.plainCallProc(identText(callee), n.sons[1..^1])
    if s != nil: return s.typ
    if t.lookup(identText(callee)) == nil:
      let q = t.qualifiedSym(identText(callee))
      if q != nil and q.kind == syProc: return q.typ
    nil
  of nkInfix:
    let op = identText(n[0])
    if op in cmpOps:
      return boolType
    let a = t.typeOfExpr(n[1])
    let b = t.typeOfExpr(n[2])
    if op in ["and", "or", "xor"]:
      # Python's `a or b` yields an operand: only bools give a bool
      return if t.isBitwise(n): (if isIntLike(a): a else: b)
             elif a in [boolType, bintType] and b in [boolType, bintType]: a
             else: nil
    if op == "/": return floatType
    if op in ["shl", "shr"]: return a   # (a shift's is its left side's)
    if op == "&" and (isCSeq(a) or isCSeq(b)):
      return if isCSeq(a): a else: b
    if op == "&":
      # (of two lists, tuples or `bytes`: one of their kind, as cy.nim has it)
      if a != nil and b != nil and a.kind == tkPy and b.kind == tkPy and
          a.pyName == b.pyName and a.pyName in ["list", "tuple", "bytes"] and
          not a.orNone and not b.orNone:
        return newPy(a.pyName)
      return strType
    if a != nil and b != nil and stripConst(a).isFloat: return a
    if b != nil and stripConst(b).isFloat: return b
    if a != nil: a else: b
  of nkPrefix:
    let op = identText(n[0])
    if op == "not":
      let a = t.typeOfExpr(n[1])
      return if isIntLike(a): a else: boolType
    if op == "$" or op == "&": return strType
    if op == "@":
      let st = t.atSeqType(n, nil)
      return if st != nil: st else: t.typeOfExpr(n[1])
    if op in ["*", "**"]: return nil
    t.typeOfExpr(n[1])
  of nkBracket:
    # (Nim's array, a value: copied where a variable's is stored; of seqs,
    # its items are values too)
    let ty = newPy("list")
    ty.valueSeq = true
    if n.len > 0 and n[0].kind != nkForStmt:
      let it = stripConst(t.typeOfExpr(n[0]))
      if it != nil and (isPyKind(it, "list") and it.valueSeq or it.pyName == "bytearray"):
        ty.elem = it
    ty
  of nkTableConstr: dictType
  of nkCurly:
    let bits = t.curlySetType(n)
    if bits != nil: return bits   # (`{fA, fC}` of an enum's members)
    if n.len == 1 and n[0].kind == nkForStmt:
      var body = n[0][^1]
      while true:
        while body.kind in {nkStmtList, nkStmtListExpr, nkPar} and body.len == 1:
          body = body[0]
        if body.kind in {nkIfStmt, nkIfExpr} and body.len == 1:
          body = body[0][1]
        elif body.kind == nkForStmt:
          body = body[^1]
        else: break
      if body.kind == nkTableConstr: dictType else: setType
    else: setType
  else: nil

# ---------------------------------------------------------------------------
# expressions

proc expr(t: var Translator; n: PNode; expected: CyType = nil): (string, int)

proc ex(t: var Translator; n: PNode; expected: CyType = nil): string =
  t.expr(n, expected)[0]

proc exprCode(t: var Translator; n: PNode): string = t.ex(n)

proc exPrec(t: var Translator; n: PNode; need: int;
            expected: CyType = nil): string =
  let (code, prec) = t.expr(n, expected)
  paren(code, prec, need)

proc typeExpr(t: var Translator; n: PNode): string =
  let ty = t.resolveType(n)
  if ty == nil: "object" else: pyAnn(ty)

proc nameRef(t: var Translator; n: PNode): string =
  let name = identText(n)
  if name == "NULL": return "cython.NULL"
  let k = norm(name)
  if t.lookup(name) == nil and t.globals.getOrDefault(k) == nil and
      k notin t.pyValues and k notin t.qualified and k notin t.cNames:
    for (nimName, c) in floatConsts:
      if k == norm(nimName):
        t.floatsUsed.incl c.strip(chars = {'(', ')', '-'})
        return c
    for (nimName, lit) in endianLits:
      if k == norm(nimName): return lit
    if k == norm("cpuEndian"):
      # the C compiler's own host decides, not the one translating (which
      # the `const cpuEndian` itself would fold to): see `endianLits` above
      t.cpuEndianUsed = true
      return "(" & endianLits[1][1] & " if PY_BIG_ENDIAN else " &
        endianLits[0][1] & ")"
  case norm(name)
  of "true": return "True"
  of "false": return "False"
  of "result":
    if t.fn.active:
      t.fn.usesResult = true
      return "result"
  else: discard
  let s = t.lookup(name)
  if s != nil:
    if s == t.walrusSym:
      t.walrusSym = nil
      return "(" & s.outName & " := " & t.walrusValue & ")"
    if s.kind == syParam and s.typ != nil and s.typ.byRef and s.typ.kind == tkPtr:
      return s.outName & "[0]"   # a `var` parameter
    return s.outName
  if t.fn.active and k in t.fn.closed:
    t.fail(n, "`" & name & "` was declared in a block that has ended; " &
      "declare it before that block to use it here")
  if k in t.qualified: return t.qualified[k]
  if k in t.types: return t.types[k].name
  for (nimName, pyName) in exceptionNames:
    if norm(nimName) == k: return pyName
  let py = pythonType(k)
  if py != nil: return py.pyName
  let prim = primitive(k)
  if prim != nil and (k.startsWith("c") or k in ["Pyssizet", "bint"]):
    return prim.pyName
  safeName(name)

proc isText(n: PNode; ty: CyType): bool =
  ## Whether `n` is known to be a `str`, `bytes` or `bytearray`: by its
  ## type or as a literal.
  let ty = stripConst(ty)
  if ty != nil:
    let py = ty.pyName.replace(" | None", "")
    # (`bytearray` is a name Cython knows, not one of the Python types)
    if (ty.kind == tkPy and py in ["str", "bytes"]) or
        (ty.kind in {tkPy, tkNamed} and py == "bytearray"):
      return true
  n.kind in {nkStrLit..nkTripleStrLit} or
    (n.kind == nkCallStrLit and norm(identText(n[0])) in ["b", "fmt", "f", "r"]) or
    (n.kind == nkPrefix and identText(n[0]) == "&")

proc nilFor(expected: CyType): string =
  if isPtr(expected): "cython.NULL" else: "None"

proc moduleCtCall(t: Translator; n: PNode): PNode =
  ## `m.f(args)`, `f` an imported module's {.compileTime.} proc or static
  ## template, as `f(args)` (its declaration is in the evaluating script),
  ## or nil.
  if n.kind notin {nkCall, nkCommand} or n[0].kind != nkDotExpr: return nil
  let recv = n[0][0]
  if recv.kind notin {nkIdent, nkAccQuoted}: return nil
  let iface = t.modules.getOrDefault(identText(recv))
  if iface == nil or norm(identText(n[0][1])) notin iface.ctProcs: return nil
  result = copyTree(n)
  result[0] = n[0][1]

const ctLiterals = """
proc ntcLit(x: bool): string = (if x: "True" else: "False")
proc ntcLit(x: SomeInteger): string = $x
proc ntcLit(x: char): string = $ord(x)
proc ntcLit(x: SomeFloat): string =
  if x != x: "float('nan')" elif x == Inf: "float('inf')"
  elif x == NegInf: "float('-inf')" else: $x
proc ntcLit(x: string): string =
  const hex = "0123456789abcdef"
  result = "\""
  for c in x:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\0' .. '\x08', '\x0b', '\x0c', '\x0e' .. '\x1f', '\x7f':
      result.add "\\x" & hex[ord(c) shr 4] & hex[ord(c) and 15]
    else: result.add c
  result.add "\""
proc ntcLit(x: tuple): string =
  result = "("
  var n = 0
  for f in fields(x):
    if n > 0: result.add ", "
    result.add ntcLit(f)
    inc n
  result.add(if n == 1: ",)" else: ")")
proc ntcLit[T](x: openArray[T]): string =
  result = "["
  for i, it in x:
    if i > 0: result.add ", "
    result.add ntcLit(it)
  result.add "]"
"""
  ## Python literals of what Nim computes: a number, bool or string, and a
  ## seq, array or tuple of them (a list, or a tuple). Of anything else,
  ## Nim's error.

proc compileTimeCall(t: var Translator; n: PNode; quiet = false): string =
  ## Evaluates a call to a `{.compileTime.}` proc with Nim (as NimScript),
  ## or any expression Nim can compute (`static(e)`, a const's value), and
  ## returns the result as a Python literal. Quiet, "" if Nim cannot.
  let call = renderTree(n, {renderNoComments})
  if call in t.ctCache: return t.ctCache[call]
  result = if quiet: "" else: "None"
  let script = t.ctScript(n) & ctLiterals & "let nimtocyValue = " & call & "\n" &
    "when nimtocyValue is string: echo \"s\", nimtocyValue\n" &
    "elif nimtocyValue is bool: echo \"b\", nimtocyValue\n" &
    "elif nimtocyValue is SomeFloat: echo \"f\", nimtocyValue\n" &
    "elif nimtocyValue is SomeInteger: echo \"i\", nimtocyValue\n" &
    "else: echo \"l\", ntcLit(nimtocyValue)\n"
  let text = t.runNim(n, script, "`" & call & "`", quiet)
  if text.len == 0: return
  let value = text[1..^1]
  result = case text[0]
    of 's': strLit(value)
    of 'b': (if value == "true": "True" else: "False")
    else: value
  t.ctCache[call] = result

proc staticStmt(t: var Translator; n: PNode) =
  ## `static: body`: run when translating, as Nim runs it when compiling
  ## (a failed `doAssert` is an error); what it prints is shown. Nothing of
  ## it is translated.
  let body = renderTree(n[0], {renderNoComments})
  var lines: seq[string]
  for line in body.splitLines: lines.add "  " & line
  let script = t.ctScript(n) & "block:\n" & lines.join("\n") & "\necho \"\\0ntc\"\n"
  let text = t.runNim(n, script, "a `static:` block")
  let at = text.rfind("\0ntc")
  if at > 0 and staticEcho: stderr.writeLine text[0 ..< at].strip(leading = false)

proc cLiteral(n: PNode): bool =
  ## Whether a `[...]` in a const's value is of C values (numbers, bools,
  ## characters, or such `[...]`), which stays Nim's array, so that Nim can
  ## compute with it; a literal of strs or tuples is a Python list.
  case n.kind
  of nkCharLit .. nkUInt64Lit, nkFloatLit .. nkFloat128Lit: true
  of nkIdent: norm(identText(n)) in ["true", "false"]
  of nkPrefix: identText(n[0]) == "-" and cLiteral(n[1])
  of nkBracket: n.sons.allIt(cLiteral(it))
  else: false

proc hasPyLiteral(t: Translator; n: PNode; depth = 0): bool =
  ## Whether `n` has a Python literal: a `[...]` not of C values, a set or
  ## a dict; or a const of the module it names has one.
  if n.kind in {nkBracket, nkCurly, nkTableConstr} and not cLiteral(n): return true
  if n.kind in {nkIdent, nkAccQuoted} and depth < 20:
    for d in t.whenDecls:
      if d.kind == nkConstDef and d.sons[0..^3].anyIt(norm(identText(it)) == norm(identText(n))):
        return t.hasPyLiteral(d[^1], depth + 1)
  for i in 0 ..< n.safeLen:
    if t.hasPyLiteral(n[i], depth): return true

proc callsUnknown(t: var Translator; n: PNode): bool =
  ## Whether `n` calls a proc the translator does not know: Nim's.
  case n.kind
  of nkCall, nkCommand:
    let f = n[0]
    if f.kind in {nkIdent, nkAccQuoted} and t.lookup(identText(f)) == nil and
        identText(f) notin t.moduleAliases and norm(identText(f)) notin t.pyValues and
        norm(identText(f)) notin t.qualified and not t.looksLikeType(f):
      return true
    if f.kind == nkDotExpr and f[1].kind in {nkIdent, nkAccQuoted} and
        not (f[0].kind in {nkIdent, nkAccQuoted} and identText(f[0]) in t.moduleAliases) and
        t.lookup(identText(f[1])) == nil and not t.looksLikeType(f[1]):
      return true
  of nkDotExpr:
    if n[1].kind in {nkIdent, nkAccQuoted} and
        not (n[0].kind in {nkIdent, nkAccQuoted} and identText(n[0]) in t.moduleAliases) and
        n[0].kind != nkIdent and t.lookup(identText(n[1])) == nil:
      return true   # (`[3, 1, 2].sorted`)
  else: discard
  for i in 0 ..< n.safeLen:
    if t.callsUnknown(n[i]): return true

proc ctWorthy(t: var Translator; n: PNode): bool =
  ## Whether a const's value `n` calls a proc the translator does not know,
  ## Nim's (`sorted([3, 1, 2])` of std/algorithm): then Nim computes it. Not
  ## where it has a Python literal (`["b", "a"]`, a list of strs), which
  ## only runs when the module is imported.
  not t.hasPyLiteral(n) and t.callsUnknown(n)

proc checkAssignable(t: var Translator; target: PNode)


proc seqItemOk(t: Translator; item: CyType): bool =
  ## Whether a `seq` of `item` holds C values: a number, `bool`, `char`,
  ## an enum or a C pointer.
  let s = stripConst(item)
  if s == nil or s.orNone: return false
  case s.kind
  of tkPrim: s.cName != "void"
  of tkPtr: true
  of tkNamed:
    if s.isInt or s.isFloat: return true
    let ti = t.typeInfoOf(s)
    ti != nil and ti.kind == okEnum
  else: false

proc seqType(t: var Translator; item: CyType): CyType =
  ## Nim's `seq[item]`: `_ntc_Seq_K`, a class of the module, which Python
  ## frees with its items.
  var key = ""
  # (`char`'s own: a `seq[char]` is not a `seq[byte]`, whose `$` differs)
  for c in cDecl(stripConst(item), "", isCharPrim(stripConst(item))):
    key.add(if c in IdentChars: c else: '_')
  let name = "_ntc_Seq_" & key
  if name notin t.seqItems:
    t.seqItems[name] = stripConst(item)
    t.helpers[name] = "@cython.cclass\n" &
      "class " & name & ":\n" &
      "    \"\"\"Nim's `seq[" & pyAnn(stripConst(item)) & "]`: a length, a capacity and the items.\"\"\"\n\n" &
      "    def __dealloc__(self):\n" &
      "        PyMem_Free(self.data)"
    t.twinImports.mgetOrPut("cpython.mem", initOrderedSet[string]()).incl "PyMem_Free"
  result = CyType(kind: tkClass, cName: name, pyName: name, elem: stripConst(item),
    valueSeq: true)
  discard t.seqHelper(result, "new")   # (what `defaultValue` gives)

proc seqHelper(t: var Translator; ty: CyType; op: string): string =
  ## The name of helper `op` of the seq type `ty`, which it adds to the
  ## module the first time.
  let ty = stripConst(ty)
  let k = seqKey(ty)
  let c = ty.cName
  let a = pyAnn(ty.elem)
  let size = "cython.sizeof(" & a & ")"
  result = "_ntc_seq_" & op & k
  if op == "ix": result = "_ntc_ix"
  if result in t.helpers: return
  proc mem(t: var Translator; names: varargs[string]) =
    for n in names:
      let module = if n.startsWith("PyMem"): "cpython.mem" else: "libc.string"
      t.twinImports.mgetOrPut(module, initOrderedSet[string]()).incl n
  const inl = "@cython.cfunc\n@cython.inline\n"
  const fn = "@cython.cfunc\n"
  var code = ""
  case op
  of "ix":
    # (the check inline, small; the error, which no index is, apart)
    code = fn & "@cython.exceptval(-1, check=False)\n" &
      "def _ntc_ix_fail(n: cython.Py_ssize_t, i: cython.Py_ssize_t) -> cython.Py_ssize_t:\n" &
      "    if n == 0:\n" &
      "        raise IndexError(\"index out of bounds, the container is empty\")\n" &
      "    raise IndexError(\"index \" + str(i) + \" not in 0 .. \" + str(n - 1))\n\n\n" &
      inl & "@cython.exceptval(-1, check=False)\n" &
      "def _ntc_ix(n: cython.Py_ssize_t, i: cython.Py_ssize_t) -> cython.Py_ssize_t:\n" &
      "    if cython.cast(cython.size_t, i) >= cython.cast(cython.size_t, n):\n" &
      "        return _ntc_ix_fail(n, i)\n" &
      "    return i"
  of "new":
    t.mem("PyMem_Calloc")
    code = fn &
      "def " & result & "(n: cython.Py_ssize_t) -> " & c & ":\n" &
      "    s: " & c & " = " & c & ".__new__(" & c & ")\n" &
      "    if n < 0:\n" &
      "        raise ValueError(\"a seq's length is \" + str(n))\n" &
      "    s.data = cython.cast(cython.pointer[" & a & "], PyMem_Calloc(n if n > 0 else 1, " & size & "))\n" &
      "    if s.data == cython.NULL:\n" &
      "        raise MemoryError()\n" &
      "    s.n = n\n" &
      "    s.cap = n if n > 0 else 1\n" &
      "    return s"
  of "copyto", "renew":
    # (into `d`, the variable's own seq, where nothing else holds it, as
    # Nim reuses a seq's memory: no new object)
    t.twinImports.mgetOrPut("cpython.ref", initOrderedSet[string]()).incl "Py_REFCNT"
    let rs = t.seqHelper(ty, "reserve")
    if op == "copyto":
      let cp = t.seqHelper(ty, "copy")
      t.mem("memcpy")
      code = fn &
        "def " & result & "(d: " & c & " | None, s: " & c & ") -> " & c & ":\n" &
        "    if d is None or Py_REFCNT(d) != 1:\n" &
        "        return " & cp & "(s)\n" &
        "    if d is not s:\n" &
        "        " & rs & "(d, s.n)\n" &
        "        memcpy(d.data, s.data, s.n * " & size & ")\n" &
        "        d.n = s.n\n" &
        "    return d"
    else:
      let nw = t.seqHelper(ty, "new")
      t.mem("memset")
      code = fn &
        "def " & result & "(d: " & c & " | None, n: cython.Py_ssize_t) -> " & c & ":\n" &
        "    if d is None or Py_REFCNT(d) != 1 or n < 0:\n" &
        "        return " & nw & "(n)\n" &
        "    " & rs & "(d, n)\n" &
        "    memset(d.data, 0, n * " & size & ")\n" &
        "    d.n = n\n" &
        "    return d"
  of "reserve":
    t.mem("PyMem_Realloc")
    code = fn & "@cython.exceptval(-1, check=False)\n" &
      "def " & result & "(s: " & c & ", need: cython.Py_ssize_t) -> cython.int:\n" &
      "    cap: cython.Py_ssize_t = s.cap * 2\n" &
      "    p: cython.p_void\n" &
      "    if need <= s.cap:\n" &
      "        return 0\n" &
      "    if cap < need:\n" &
      "        cap = need\n" &
      "    p = PyMem_Realloc(s.data, cap * " & size & ")\n" &
      "    if p == cython.NULL:\n" &
      "        raise MemoryError()\n" &
      "    s.data = cython.cast(cython.pointer[" & a & "], p)\n" &
      "    s.cap = cap\n" &
      "    return 0"
  of "ofcap":
    let nw = t.seqHelper(ty, "new")
    let rs = t.seqHelper(ty, "reserve")
    code = fn &
      "def " & result & "(n: cython.Py_ssize_t) -> " & c & ":\n" &
      "    s: " & c & " = " & nw & "(0)\n" &
      "    " & rs & "(s, n)\n" &
      "    return s"
  of "add":
    let rs = t.seqHelper(ty, "reserve")
    code = inl & "@cython.exceptval(-1, check=False)\n" &
      "def " & result & "(s: " & c & ", v: " & a & ") -> cython.int:\n" &
      "    if s.n == s.cap:\n" &
      "        " & rs & "(s, s.n + 1)\n" &
      "    s.data[s.n] = v\n" &
      "    s.n += 1\n" &
      "    return 0"
  of "extend":
    let rs = t.seqHelper(ty, "reserve")
    t.mem("memcpy")
    code = fn & "@cython.exceptval(-1, check=False)\n" &
      "def " & result & "(s: " & c & ", o: " & c & ") -> cython.int:\n" &
      "    n: cython.Py_ssize_t = o.n\n" &
      "    " & rs & "(s, s.n + n)\n" &
      "    memcpy(s.data + s.n, o.data, n * " & size & ")\n" &
      "    s.n += n\n" &
      "    return 0"
  of "setlen":
    let rs = t.seqHelper(ty, "reserve")
    t.mem("memset")
    code = fn & "@cython.exceptval(-1, check=False)\n" &
      "def " & result & "(s: " & c & ", n: cython.Py_ssize_t) -> cython.int:\n" &
      "    if n < 0:\n" &
      "        raise ValueError(\"a seq's length is \" + str(n))\n" &
      "    " & rs & "(s, n)\n" &
      "    if n > s.n:\n" &
      "        memset(s.data + s.n, 0, (n - s.n) * " & size & ")\n" &
      "    s.n = n\n" &
      "    return 0"
  of "copy":
    # (of memory it fills, not zeroed first)
    t.mem("PyMem_Malloc", "memcpy")
    code = fn &
      "def " & result & "(s: " & c & ") -> " & c & ":\n" &
      "    r: " & c & " = " & c & ".__new__(" & c & ")\n" &
      "    r.cap = s.n if s.n > 0 else 1\n" &
      "    r.data = cython.cast(cython.pointer[" & a & "], PyMem_Malloc(r.cap * " & size & "))\n" &
      "    if r.data == cython.NULL:\n" &
      "        raise MemoryError()\n" &
      "    memcpy(r.data, s.data, s.n * " & size & ")\n" &
      "    r.n = s.n\n" &
      "    return r"
  of "assign":
    let sl = t.seqHelper(ty, "setlen")
    t.mem("memmove")
    code = fn & "@cython.exceptval(-1, check=False)\n" &
      "def " & result & "(s: " & c & ", o: " & c & ") -> cython.int:\n" &
      "    n: cython.Py_ssize_t = o.n\n" &
      "    " & sl & "(s, n)\n" &
      "    memmove(s.data, o.data, n * " & size & ")\n" &
      "    return 0"
  of "cat":
    let nw = t.seqHelper(ty, "new")
    t.mem("memcpy")
    code = fn &
      "def " & result & "(s: " & c & ", o: " & c & ") -> " & c & ":\n" &
      "    r: " & c & " = " & nw & "(s.n + o.n)\n" &
      "    memcpy(r.data, s.data, s.n * " & size & ")\n" &
      "    memcpy(r.data + s.n, o.data, o.n * " & size & ")\n" &
      "    return r"
  of "slice":
    let nw = t.seqHelper(ty, "new")
    t.mem("memcpy")
    code = fn &
      "def " & result & "(s: " & c & ", a: cython.Py_ssize_t, b: cython.Py_ssize_t) -> " & c & ":\n" &
      "    r: " & c & "\n" &
      "    if b < a:\n" &
      "        b = a\n" &
      "    if a < 0 or b > s.n:\n" &
      "        raise IndexError(\"index \" + str(a if a < 0 else b - 1) + \" not in 0 .. \" + str(s.n - 1))\n" &
      "    r = " & nw & "(b - a)\n" &
      "    memcpy(r.data, s.data + a, (b - a) * " & size & ")\n" &
      "    return r"
  of "of":
    let nw = t.seqHelper(ty, "new")
    let ad = t.seqHelper(ty, "add")
    code = fn &
      "def " & result & "(o: object) -> " & c & ":\n" &
      "    s: " & c & " = " & nw & "(0)\n" &
      "    x: " & a & "\n" &
      "    for x in o:\n" &
      "        " & ad & "(s, x)\n" &
      "    return s"
  of "list":
    code = fn &
      "def " & result & "(s: " & c & ") -> list:\n" &
      "    i: cython.Py_ssize_t\n" &
      "    return [s.data[i] for i in range(s.n)]"
  of "has":
    code = inl & "@cython.exceptval(check=False)\n" &
      "def " & result & "(s: " & c & ", v: " & a & ") -> cython.bint:\n" &
      "    i: cython.Py_ssize_t\n" &
      "    for i in range(s.n):\n" &
      "        if s.data[i] == v:\n" &
      "            return True\n" &
      "    return False"
  of "eq":
    code = inl & "@cython.exceptval(check=False)\n" &
      "def " & result & "(s: " & c & ", o: " & c & ") -> cython.bint:\n" &
      "    i: cython.Py_ssize_t\n" &
      "    if s.n != o.n:\n" &
      "        return False\n" &
      "    for i in range(s.n):\n" &
      "        if s.data[i] != o.data[i]:\n" &
      "            return False\n" &
      "    return True"
  of "pop":
    code = fn & "@cython.exceptval(check=True)\n" &
      "def " & result & "(s: " & c & ") -> " & a & ":\n" &
      "    if s.n == 0:\n" &
      "        raise IndexError(\"index out of bounds, the container is empty\")\n" &
      "    s.n -= 1\n" &
      "    return s.data[s.n]"
  of "at":
    let ix = t.seqHelper(ty, "ix")
    code = inl & "@cython.exceptval(check=True)\n" &
      "def " & result & "(s: " & c & ", i: cython.Py_ssize_t) -> " & a & ":\n" &
      "    return s.data[" & ix & "(s.n, i)]"
  of "str":
    let item = ty.elem
    let one =
      if item == boolType or item == bintType: "(\"true\" if s.data[i] else \"false\")"
      elif item == charType: "repr(chr(s.data[i]))"
      elif item.isFloat: "repr(s.data[i])"
      else: "str(s.data[i])"
    code = fn &
      "def " & result & "(s: " & c & ") -> str:\n" &
      "    i: cython.Py_ssize_t\n" &
      "    return \"@[\" + \", \".join([" & one & " for i in range(s.n)]) + \"]\""
  else: raise newException(Defect, "no seq helper " & op)
  t.helpers[result] = code

proc copyKind(ty: CyType): string =
  ## "list" or "bytearray" for a type Nim holds by value, a `seq` (not a
  ## `PyList`, a reference): what a copy of one is made with. "" for any
  ## other.
  let ty = stripConst(ty)
  if ty == nil: ""
  elif isCSeq(ty): "_ntc_seq_copy" & seqKey(ty)
  elif isPyKind(ty, "list") and ty.valueSeq: "list"
  elif ty.kind in {tkPy, tkNamed} and ty.pyName == "bytearray": "bytearray"
  else: ""

proc heldByValue(ty: CyType): bool =
  ## Whether a value of `ty` is the variable's own: a C scalar, struct or
  ## array, or a list (Nim's `seq`), not a pointer, class instance or other
  ## Python object.
  if copyKind(ty).len > 0: return true
  var s = stripConst(ty)
  while s != nil and s.kind == tkNamed and s.base != nil:
    s = stripConst(s.base)   # `type PP = ptr T`
  s != nil and s.kind in {tkPrim, tkNamed, tkArray}

proc argList(t: var Translator; args: openArray[PNode];
             params: seq[CyType] = @[]; callee: Sym = nil;
             skipped = 0): string =
  ## A call's arguments. `callee` says which parameters are `sink` (the
  ## first `skipped` of its parameters are not among `args`): a value given
  ## to one is the callee's own, a copy unless the caller's last read moves
  ## it.
  var parts: seq[string]
  for i, a in args:
    if a.kind == nkExprEqExpr:
      let sunk = callee != nil and norm(identText(a[0])) in callee.sinkNames
      parts.add identText(a[0]) & "=" &
        (if sunk: t.copied(a[1], t.ex(a[1])) else: t.ex(a[1]))
    elif callee != nil and i + skipped in 0 ..< callee.sinks.len and
        callee.sinks[i + skipped]:
      let exp = if i < params.len: params[i] else: nil
      parts.add t.copied(a, t.ex(a, exp), exp)
    else:
      let exp = if i < params.len: params[i] else: nil
      if exp != nil and exp.outVar:
        # (a `var` parameter of a Python type: a variable or a field, which
        # the call stores the proc's new value in)
        let ok = a.kind in {nkIdent, nkAccQuoted} or a.kind == nkDotExpr and
          (var r = a[0]; (while r.kind == nkDotExpr: r = r[0]); r.kind in {nkIdent, nkAccQuoted})
        if not ok:
          t.fail(a, "a `var` parameter of a Python type takes a variable or " &
            "a field, which the proc may change; this is neither")
        else: t.checkAssignable(a)
        parts.add t.ex(a)
      elif exp != nil and exp.byRef and isCSeq(exp):
        # a `var seq`: the seq itself, which the callee changes in place
        t.checkAssignable(a)
        parts.add t.ex(a)
      elif exp != nil and exp.byRef:
        # a `var` parameter takes a variable, which the callee may change
        var root = a
        while root.kind in {nkDotExpr, nkBracketExpr, nkPar} and root.len > 0:
          root = root[0]
        if root.kind notin {nkIdent, nkAccQuoted} or
            a.kind notin {nkIdent, nkAccQuoted, nkDotExpr, nkBracketExpr}:
          t.fail(a, "a `var` parameter takes a variable, which the proc " &
            "may change; this is a value")
        else:
          t.checkAssignable(a)
        let s = if a.kind in {nkIdent, nkAccQuoted}: t.lookup(identText(a))
                else: nil
        if s != nil and s.kind == syParam and s.typ != nil and s.typ.byRef:
          parts.add s.outName   # passed on: already the caller's pointer
        else:
          parts.add "cython.address(" & t.ex(a) & ")"
      else:
        parts.add t.ex(a, exp)
  # (named ones in the order of the parameters, as Nim computes them;
  # Python's is the order written)
  var named: seq[int]
  for i, a in args:
    if a.kind == nkExprEqExpr: named.add i
  if named.len > 1 and callee != nil and callee.info != nil:
    let names = callee.info.params.mapIt(norm(it.name))
    var keyed: seq[(int, int)]   # (its parameter's place, where it is)
    for i in named:
      let k = names.find(norm(identText(args[i][0])))
      keyed.add ((if k < 0: high(int) else: k), i)
    keyed.sort(proc (x, y: (int, int)): int = cmp(x, y))
    let was = parts
    for j, i in named: parts[i] = was[keyed[j][1]]
  parts.join(", ")

proc lateChange(n: PNode; names: seq[string]; late: bool): PNode =
  ## Where a `finally` or a `defer` (`late`) may change one of `names`: an
  ## assignment to it or a field of it, or a call it is passed to.
  if n == nil: return nil
  case n.kind
  of nkFinally, nkDefer:
    for x in n:
      let r = lateChange(x, names, true)
      if r != nil: return r
    return nil
  of nkProcDef, nkFuncDef, nkLambda, nkIteratorDef, nkTemplateDef, nkMacroDef:
    return nil
  of nkAsgn, nkFastAsgn:
    if late:
      var x = n[0]
      while x.kind in {nkDotExpr, nkBracketExpr} and x.len > 0: x = x[0]
      if x.kind in {nkIdent, nkAccQuoted} and norm(identText(x)) in names: return n
  of nkCall, nkCommand, nkInfix:
    if late:
      for i in 1 ..< n.len:
        var x = n[i]
        if x.kind == nkExprEqExpr: x = x[1]
        if x.kind in {nkIdent, nkAccQuoted} and norm(identText(x)) in names: return n
  else: discard
  for i in 0 ..< n.safeLen:
    let r = lateChange(n[i], names, late)
    if r != nil: return r

proc outCall(t: var Translator; n: PNode; s: Sym; args: seq[PNode];
             call: string): (string, int) =
  ## A call of `s`, a proc with `var` parameters of Python types: it gives
  ## their new values back, which are stored in the caller's variables
  ## first, ahead of the statement the call is the value of; its value is
  ## then its result's.
  if not t.fn.active or not t.fn.outOk.anyIt(it == n):
    t.fail(n, "a call of " & s.outName & ", which changes a `var` " &
      "parameter of a Python type, is a statement, or the whole value of " &
      "an assignment, a `let` or `var`, a `return` or a `discard`")
    return (call, atomPrec)
  var targets: seq[string]
  for i in s.outs:
    if i < args.len:
      var a = args[i]
      if a.kind == nkExprEqExpr: a = a[1]
      targets.add t.ex(a)
  for i, x in targets:
    if x in targets[0 ..< i]:
      # (each is given back on its own: Nim's two names of one variable
      # are not)
      t.fail(n, "`" & x & "` passed to two `var` parameters of a Python " &
        "type is not done yet")
  if s.typ == nil:
    t.emit(t.fn.stmtInd, targets.join(", ") & " = " & call)
    return ("", atomPrec)
  let tmp = "_r" & $t.fn.tmpCounter
  inc t.fn.tmpCounter
  let name = t.declareLocal(tmp, s.typ).outName
  t.emit(t.fn.stmtInd, name & ", " & targets.join(", ") & " = " & call)
  t.fn.outTemps.add name
  (name, atomPrec)

proc cdefOrder(t: Translator; s: Sym; args: seq[PNode]): seq[PNode] =
  ## The arguments of a call of the cdef function `s`, named ones in their
  ## places and those left out before them their defaults: Cython does not
  ## skip an optional parameter of a C function for a named one.
  if s.info == nil or s.info.flavor != pfCdef or s.info.extern != nil or
      not args.anyIt(it.kind == nkExprEqExpr):
    return args
  # (a default that is not a literal only of the module's own: it may name
  # what only its module has)
  let local = t.globals.getOrDefault(norm(s.info.nimName)) == s
  result = ordered(s, args, local = local, receiver = false)
  # (as written where no default is filled in; else Cython's to report)
  if result.len == 0 or result.len == args.len: result = args

proc twinCall(t: var Translator; m: Sym; recv: PNode;
              args: openArray[PNode]): string =
  ## `recv.m(args)` as a call of the def proc's cdef function, or "".
  if m == nil or m.info == nil or m.info.twin.len == 0: return ""
  let owner = t.types.getOrDefault(m.info.owner)
  let given = ordered(m, args, local = owner != nil and not owner.foreign)
  if given.len == 0 and args.len > 0: return ""   # (Python's to sort out)
  let twin = t.twinOf(m, args)
  if twin.len == 0: return ""
  twin & "(" & t.ex(recv) &
    (if given.len > 0: ", " & t.argList(given, m.params, m) else: "") & ")"

proc article(name: string): string =
  if name.len > 0 and name[0].toLowerAscii in {'a', 'e', 'i', 'o', 'u'}: "an"
  else: "a"

proc neverNil(t: var Translator; ty: CyType): string =
  ## The name of `ty` when no value of it is nil, else "".
  let ty = stripConst(ty)
  if ty == nil or ty.orNone: return ""
  case ty.kind
  of tkPrim, tkNamed:
    let ti = t.typeInfoOf(ty)
    if ti != nil and ti.kind == okEnum: return ti.name
    if ty.isInt or ty.isFloat or ty.cName in ["c_bool", "bint"]: return ty.cName
  of tkPy:
    if norm(ty.pyName) in t.literalNames: return ty.pyName
    if t.typeInfoOf(ty) != nil: return ""
    let py = ty.pyName.split('[')[0]
    if py in ["str", "bytes", "bytearray", "list", "dict", "set", "tuple",
        "int", "float", "bool"]:
      return py
  else: discard
  ""

proc nilCompare(t: var Translator; other: PNode; negate: bool): (string, int) =
  let ot = t.typeOfExpr(other)
  var never = t.neverNil(ot)
  if never.len > 0 and stripConst(ot).kind == tkPy:
    # Of a Python type, only a parameter is sure to hold a value: a class's
    # field and a variable declared without one start as None (and the GC
    # may clear a field to None).
    let s = if other.kind in {nkIdent, nkAccQuoted}: t.lookup(identText(other))
            else: nil
    if s == nil or s.kind != syParam: never = ""
  if never.len > 0:
    let shown =
      if stripConst(ot).kind == tkPy: "a Python `" & never & "`"
      elif t.typeInfoOf(ot) != nil: article(never) & " `" & never & "`"
      else: "a C `" & (if never == "c_bool": "bool" else: never) & "`"
    t.fail(other, "`" & renderTree(other) & "` (" & shown & ") is " &
      "never nil, so this test is always " &
      (if negate: "true" else: "false") & "; give it an `OrNone[...]` " &
      "type if it may be")
  let lhs = t.exPrec(other, 5)
  if isPtr(ot):
    (lhs & (if negate: " != " else: " == ") & "cython.NULL", 4)
  else:
    (lhs & (if negate: " is not None" else: " is None"), 4)

proc offsetBy(t: var Translator; n: PNode; delta: int): string =
  ## `n + delta`, folded when `n` is an integer literal.
  if n.kind in {nkIntLit..nkInt64Lit}: return $(n.intVal + delta)
  if delta == 0: return t.ex(n)
  t.exPrec(n, 9) & (if delta > 0: " + " else: " - ") & $abs(delta)

proc fromEndCode(t: var Translator; k: PNode; size: string): string =
  ## The index `^k` is: `-k` in a Python sequence, `N - k` in a C array of N.
  if size.len == 0: return "-" & t.exPrec(k, 11)
  if k.kind in {nkIntLit..nkInt64Lit} and size.allIt(it in Digits):
    return $(parseInt(size) - k.intVal)
  size & " - " & t.exPrec(k, 10)

proc sliceCode(t: var Translator; n: PNode; size = ""): string =
  ## `a[1..3]` -> `a[1:4]`, `a[1..<3]` -> `a[1:3]`, `a[1..^1]` -> `a[1:]`.
  ## `size`: the length of a C array, which Cython does not count from the
  ## end of.
  var op = identText(n[0])
  proc bare(n: PNode): PNode =
    # (`(^1)`, as `a ..< (^1)` needs it: `^1`)
    result = n
    while result.kind == nkPar and result.len == 1: result = result[0]
  let loNode = bare(n[1])
  let lo =
    if loNode.kind == nkPrefix and identText(loNode[0]) == "^":
      t.fromEndCode(loNode[1], size)
    else: t.ex(n[1])
  var hiNode = bare(n[2])
  var fromEnd = hiNode.kind == nkPrefix and identText(hiNode[0]) == "^"
  if fromEnd:
    hiNode = hiNode[1]
  elif op in ["..^", "..<^"]:   # `a..^1` lexes as the operator `..^`
    fromEnd = true
    op = if op == "..^": ".." else: "..<"
  var hi: string
  if fromEnd and size.len > 0:
    hi = t.fromEndCode(hiNode, size)   # `N - k`, past the end for `..<`
    if op == "..":
      hi = if hi.allIt(it in Digits): $(parseInt(hi) + 1) else: hi & " + 1"
  elif fromEnd:
    let k = t.ex(hiNode)
    if op == "..":
      hi =
        if k == "1": ""
        elif hiNode.kind in {nkIntLit..nkInt64Lit}: "-" & $(hiNode.intVal - 1)
        else: "-(" & k & " - 1)"
    else:
      hi = "-" & t.exPrec(hiNode, 11)
  else:
    hi = if op == "..": t.offsetBy(hiNode, 1) else: t.ex(hiNode)
  (if lo == "0": "" else: lo) & ":" & hi

proc callExpr(t: var Translator; n: PNode): (string, int)

proc intRange(ty: CyType): (bool, int, int)
proc narrowInt(ty: CyType): CyType =
  ## `ty`, if an integer type narrower than C's `int` (but `char`), whose
  ## arithmetic C does in `int`: else nil.
  if ty == nil: return nil
  let s = stripConst(ty)
  if s.cName in ["char", "signed char", "unsigned char"] and s.kind == tkPrim:
    return nil   # (Nim's `char`, which has no arithmetic)
  let (_, lo, hi) = intRange(s)
  if lo > 0 and hi <= 2: s else: nil

proc intRange(ty: CyType): (bool, int, int) =
  ## (signed, smallest size, largest size) in bytes of a C integer type
  ## across platforms, or size 0 when unknown.
  var ty = stripConst(ty)
  while ty != nil and ty.kind == tkNamed and ty.base != nil and
      ty.cName notin ["int8_t", "uint8_t", "int16_t", "uint16_t", "int32_t",
        "uint32_t", "int64_t", "uint64_t"]:
    ty = stripConst(ty.base)
  if ty == nil or not ty.isInt: return (true, 0, 0)
  case ty.cName
  of "signed char": (true, 1, 1)
  of "char", "unsigned char": (false, 1, 1)   # (Nim's `char`: see `pyAnn`)
  of "short": (true, 2, 2)
  of "unsigned short": (false, 2, 2)
  of "int": (true, 4, 4)
  of "unsigned int": (false, 4, 4)
  of "long": (true, 4, 8)
  of "unsigned long": (false, 4, 8)
  of "long long": (true, 8, 8)
  of "unsigned long long": (false, 8, 8)
  of "Py_ssize_t", "ssize_t", "ptrdiff_t", "intptr_t": (true, 4, 8)
  of "size_t", "uintptr_t": (false, 4, 8)
  of "int8_t": (true, 1, 1)
  of "uint8_t": (false, 1, 1)
  of "int16_t": (true, 2, 2)
  of "uint16_t": (false, 2, 2)
  of "int32_t": (true, 4, 4)
  of "uint32_t": (false, 4, 4)
  of "int64_t", "intmax_t": (true, 8, 8)
  of "uint64_t", "uintmax_t": (false, 8, 8)
  else: (true, 0, 0)

proc checkIntCompare(t: var Translator; n: PNode) =
  ## Nim compares neither a signed with an unsigned integer nor an enum
  ## with an integer; C does, converting the signed side to unsigned (a
  ## `-Wsign-compare` warning, and a wrong answer for a negative value).
  let a = t.typeOfExpr(n[1])
  let b = t.typeOfExpr(n[2])
  if a == nil or b == nil: return
  let literal = n[1].kind in nkIntLit..nkUInt64Lit or
    n[2].kind in nkIntLit..nkUInt64Lit
  let ea = t.typeInfoOf(a)
  let eb = t.typeInfoOf(b)
  let aEnum = ea != nil and ea.kind == okEnum
  let bEnum = eb != nil and eb.kind == okEnum
  let op = identText(n[0])
  proc enumMember(t: Translator; x: PNode): bool =
    ## A member is a C `int`: only an enum variable or field may be stored
    ## as unsigned (when the enum has no negative member).
    var s: Sym = nil
    if x.kind in {nkIdent, nkAccQuoted}: s = t.lookup(identText(x))
    elif x.kind == nkDotExpr and x[0].kind in {nkIdent, nkAccQuoted}:
      let iface = t.modules.getOrDefault(identText(x[0]))
      if iface != nil: s = iface.globals.getOrDefault(norm(identText(x[1])))
    s != nil and s.kind == syEnumField
  if aEnum != bEnum and not literal:
    let (e, other, eNode, oNode) =
      if aEnum: (a, b, n[1], n[2]) else: (b, a, n[2], n[1])
    let (signed, lo, _) = intRange(other)
    if lo > 0 and signed and not t.enumMember(eNode) and
        not t.enumMember(oNode):
      t.fail(n, "`" & op & "` compares an enum value (" & e.cName &
        ") with a signed integer (" & other.cName & "), which Nim does " &
        "not; C may store the enum as unsigned, so a negative value " &
        "compares as huge: give the integer the enum's type")
    return
  if literal: return
  let (sa, loA, hiA) = intRange(a)
  let (sb, loB, hiB) = intRange(b)
  if loA == 0 or loB == 0 or sa == sb: return
  # C first promotes a type smaller than int to int, which is signed; then
  # the signed side becomes unsigned unless it is the larger type.
  let (uHi, sLo) = if sa: (hiB, loA) else: (hiA, loB)
  if uHi >= 4 and uHi >= sLo:
    t.fail(n, "`" & op & "` compares a signed integer (" &
      (if sa: a.cName else: b.cName) & ") with an unsigned one (" &
      (if sa: b.cName else: a.cName) & "), which Nim does not: C would " &
      "convert the signed one, so a negative value compares as huge; " &
      "convert one side")

proc literalInt(n: PNode): (bool, BiggestInt) =
  ## An integer literal's value, `-5` written with a prefix included.
  if n.kind in {nkIntLit..nkInt64Lit}: return (true, n.intVal)
  if n.kind == nkPrefix and identText(n[0]) == "-" and
      n[1].kind in {nkIntLit..nkInt64Lit}:
    if n[1].intVal == low(BiggestInt): return (false, 0)
    return (true, -n[1].intVal)
  (false, 0)

proc checkLiteralRange(t: var Translator; n: PNode) =
  ## `u == -1` of an unsigned `u`, `i < 300` of an `int8`: a literal that
  ## the integer cannot reach, wherever it is compiled, makes the result
  ## the same for every value.
  var op = identText(n[0])
  var (isLit, c) = literalInt(n[2])
  var x = n[1]
  if not isLit:
    (isLit, c) = literalInt(n[1])
    if not isLit: return
    x = n[2]
    op = case op   # `3 < x` is `x > 3`
      of "<": ">"
      of "<=": ">="
      of ">": "<"
      of ">=": "<="
      else: op
  if literalInt(x)[0]: return
  let ty = t.typeOfExpr(x)
  if ty == nil: return
  let (signed, _, hi) = intRange(ty)
  if hi == 0 or hi > 8: return
  if hi == 8 and not signed and c > 0: return   # (its top is past int64's)
  let bits = 8 * hi
  let (lo, top) =
    if hi == 8: ((if signed: low(BiggestInt) else: 0), high(BiggestInt))
    elif signed: (-(BiggestInt(1) shl (bits - 1)), (BiggestInt(1) shl (bits - 1)) - 1)
    else: (BiggestInt(0), (BiggestInt(1) shl bits) - 1)
  proc holds(op: string; a, b: BiggestInt): bool =
    case op
    of "==": a == b
    of "!=": a != b
    of "<": a < b
    of "<=": a <= b
    of ">": a > b
    else: a >= b
  let constant =
    if op in ["==", "!="]: c < lo or c > top
    else: holds(op, lo, c) == holds(op, top, c)
  if constant:
    t.fail(n, "`" & renderTree(n) & "` is always " &
      (if holds(op, lo, c): "true" else: "false") & ": `" & ty.cName & "` " &
      (if not signed and c <= 0: "is never negative"
       else: "holds " & $lo & " to " & $top))

type CmpKind = enum
  ckUnknown   ## anything: a Python object, a class that may define `__eq__`
  ckNumber    ## a C number or bool, or Python's int, float or bool
  ckEnum
  ckStr
  ckBytes
  ckList
  ckTuple
  ckDict
  ckSet
  ckPtr
  ckClass     ## a final cdef class with no `__eq__`, nor a base with one

proc cmpKind(t: var Translator; ty: CyType): (CmpKind, string) =
  ## What `==` can tell of a value of type `ty`, and the type's name.
  let ty = stripConst(ty)
  if ty == nil: return (ckUnknown, "")
  let ti = t.typeInfoOf(ty)
  if ty.kind == tkPtr: return (ckPtr, "")
  if ty.flags.len > 0: return (ckUnknown, "")   # a `set[E]`
  if ti != nil and ti.kind == okEnum and ty.kind != tkPy:
    return (ckEnum, ti.name)
  case ty.kind
  of tkPrim, tkNamed:
    if ty.isInt or ty.isFloat or ty.cName in ["c_bool", "bint"]:
      return (ckNumber, ty.cName)
  of tkPy:
    if ti != nil or norm(ty.pyName) in t.literalNames: return (ckUnknown, "")
    let py = ty.pyName.split('[')[0]
    case py
    of "int", "float", "bool": return (ckNumber, py)
    of "str": return (ckStr, py)
    of "bytes", "bytearray": return (ckBytes, py)
    of "list": return (ckList, py)
    of "tuple": return (ckTuple, py)
    of "dict": return (ckDict, py)
    of "set", "frozenset": return (ckSet, py)
    else: discard
  of tkClass:
    if ti != nil and ti.kind == okClass and ti.final and not ti.pyclass and
        t.memberOf(ti, "__eq__") == nil:
      return (ckClass, ti.name)
  else: discard
  (ckUnknown, "")

proc cmpShown(t: var Translator; n: PNode; k: CmpKind; name: string): string =
  ## What a side of a comparison is, for an error.
  if n.kind in {nkIntLit..nkFloat128Lit, nkStrLit..nkTripleStrLit} or
      literalInt(n)[0]:
    return "`" & renderTree(n) & "`"
  let ty = stripConst(t.typeOfExpr(n))
  case k
  of ckPtr: "a pointer"
  of ckEnum: article(name) & " `" & name & "` (an enum)"
  of ckClass: article(name) & " `" & name & "`"
  else:
    if ty != nil and ty.kind == tkPy: "a Python `" & name & "`"
    else: "a C `" & (if name == "c_bool": "bool" else: name) & "`"

proc isSubclass(t: Translator; cls, base: string): bool =
  var k = norm(cls)
  while k.len > 0:
    if k == norm(base): return true
    let ti = if k in t.types: t.types[k] else: t.foreignTypes.getOrDefault(k)
    if ti == nil: return false
    k = ti.base

proc checkImpossibleOf(t: var Translator; x, typ: PNode) =
  ## `c of Dog` where `c` is a `Cat`: two cdef classes, neither the other's
  ## base, have no instance in common, since a cdef class has one base.
  let a = t.typeInfoOf(t.typeOfExpr(x))
  if a == nil or a.kind != okClass or a.pyclass: return
  if not t.namesType(typ): return
  let b = t.typeInfoOf(t.resolveType(typ))
  if b == nil or b.kind != okClass or b.pyclass: return
  if t.isSubclass(a.name, b.name) or t.isSubclass(b.name, a.name): return
  t.fail(x, "`" & renderTree(x) & "` is " & article(a.name) & " `" & a.name &
    "`, which is never " & article(b.name) & " `" & b.name & "`: neither " &
    "class derives from the other")

proc checkImpossibleCompare(t: var Translator; n: PNode) =
  ## `x == y` where no value of `x`'s type equals one of `y`'s: a `str` and
  ## an `int`, two enums, a final class and anything not of its line.
  # (a character, or a `[...]`/`{...}` built to its other side's type)
  const contextual = {nkCharLit, nkBracket, nkCurly, nkTableConstr, nkPar,
    nkTupleConstr}
  if n[1].kind in contextual or n[2].kind in contextual: return
  let (ka, na) = t.cmpKind(t.typeOfExpr(n[1]))
  let (kb, nb) = t.cmpKind(t.typeOfExpr(n[2]))
  if ka == ckUnknown or kb == ckUnknown: return
  let never =
    if ka == kb:
      case ka
      of ckEnum: norm(na) != norm(nb)
      of ckClass: not t.isSubclass(na, nb) and not t.isSubclass(nb, na)
      else: false
    else:
      # (an enum is a C int, which compares with a number; a pointer with a
      # number is the business of the C-level checks)
      not ({ka, kb} == {ckNumber, ckEnum} or {ka, kb} == {ckNumber, ckPtr})
  if not never: return
  let op = identText(n[0])
  t.fail(n, "`" & renderTree(n) & "` compares " & t.cmpShown(n[1], ka, na) &
    " with " & t.cmpShown(n[2], kb, nb) & ", which are never equal, so it " &
    "is always " & (if op == "==": "false" else: "true"))


proc unwrap(n: PNode): PNode =
  result = n
  while result.kind in {nkStmtList, nkStmtListExpr, nkPar} and result.len == 1:
    result = result[0]

proc loopVar(t: var Translator; n: PNode; typ: CyType): string

proc tupleTarget(t: var Translator; n: PNode; declare: bool): string =
  ## `(a, (b, c))` loop targets: a for-loop's nkVarTuple ends in one empty
  ## node (a `let`'s in a type and a value, which callers strip first).
  var parts: seq[string]
  for it in n:
    if it.kind == nkEmpty: discard
    elif it.kind in {nkVarTuple, nkTupleConstr, nkPar}: parts.add t.tupleTarget(it, declare)
    elif declare: parts.add t.loopVar(it, nil)
    else: parts.add t.ex(it)
  "(" & parts.join(", ") & ")"

proc forTargets(t: var Translator; n: PNode): string =
  ## Loop targets of a comprehension (not declared: comprehension scope).
  var parts: seq[string]
  for v in n.sons[0..^3]:
    if v.kind == nkVarTuple:
      parts.add t.tupleTarget(v, false)
    else:
      parts.add t.ex(v)
  parts.join(", ")

proc comprehensionSource(t: var Translator; n: PNode): string
proc comprehensionVarTypes(t: var Translator; n: PNode): seq[CyType]

proc comprehension(t: var Translator; forNode: PNode; open, close: string;
                   isDict = false): string =
  ## `[for x in xs: (if c: f(x))]` -> `[f(x) for x in xs if c]`.
  var clauses: seq[string]
  var node = forNode
  var body: PNode
  # its loop variables are its own, whatever ended block used the names
  let savedClosed = t.fn.closed
  defer: t.fn.closed = savedClosed
  # A variable typed as a loop's is declared in the function, which Cython
  # applies to the comprehension's (so that an item's C fields are reachable).
  t.pushScope()
  defer: t.popScope()
  while true:
    for v in node.sons[0..^3]:
      for name in (if v.kind == nkVarTuple: v.sons[0..^2] else: @[v]):
        if name.kind in {nkIdent, nkAccQuoted}:
          t.fn.closed.excl norm(identText(name))
    t.noteIter(node[^2])
    if t.fn.active:
      let types = t.comprehensionVarTypes(node)
      for i, v in node.sons[0..^3]:
        if types[i] != nil:
          t.declareLocal(identText(v), types[i]).immutable = "a loop variable"
    clauses.add "for " & t.forTargets(node) & " in " & t.comprehensionSource(node)
    body = unwrap(node[^1])
    while body.kind in {nkIfStmt, nkIfExpr} and body.len == 1 and
        body[0].kind in {nkElifBranch, nkElifExpr}:
      t.checkCond(body[0][0])
      clauses.add "if " & t.exPrec(body[0][0], 1)
      body = unwrap(body[0][1])
    if body.kind == nkForStmt:
      node = body
    else:
      break
  var elt: string
  if isDict:
    if body.kind != nkTableConstr or body.len != 1:
      t.fail(body, "a dict comprehension yields `{key: value}`")
      return "{}"
    elt = t.exPrec(body[0][0], 1) & ": " & t.exPrec(body[0][1], 1)
  else:
    elt = t.exPrec(body, 1)
  open & elt & " " & clauses.join(" ") & close

proc fstringPart(t: var Translator; n: PNode; src: string; base: int;
                 quote: var char; pieces: var seq[(bool, string)])

proc placeSnippet(t: var Translator; n: PNode; lit: PNode; offset: int) =
  ## Moves the positions of `n`, parsed from a format string's expression
  ## that starts `offset` characters into the literal `lit`'s text, to where
  ## it is in the file. (Escapes before it may put a column a little off.)
  let text = lit.strVal
  var line = lit.info.line.int
  var col = lit.info.col.int +
    (if lit.kind == nkTripleStrLit: 3 else: 1)   # past the opening quote(s)
  if lit.kind == nkTripleStrLit:
    # Nim drops a line break right after the opening `"""` from the text.
    if t.sourceLines.len == 0:
      for path in [t.filename, t.dir / extractFilename(t.filename)]:
        if fileExists(path):
          t.sourceLines = readFile(path).splitLines
          break
    if line - 1 < t.sourceLines.len and col <= t.sourceLines[line - 1].len and
        t.sourceLines[line - 1][col .. ^1].strip.len == 0:
      inc line
      col = 0
  for i in 0 ..< min(offset, text.len):
    if text[i] == '\n':
      inc line
      col = 0
    else:
      inc col
  proc walk(m: PNode; line, col: int) =
    if m.info.line.int == 1: m.info.col = int16(col + m.info.col.int)
    m.info.line = uint16(line + m.info.line.int - 1)
    for i in 0 ..< m.safeLen: walk(m[i], line, col)
  walk(n, line, col)

proc translateSnippet(t: var Translator; lit: PNode; src: string;
                      offset: int): string =
  ## A Nim expression embedded in a format string, `offset` characters into
  ## the literal `lit`.
  var parsed: ParsedModule
  try:
    parsed = parseNim(src, t.filename)
  except NimSyntaxError:
    parsed.tree = newNode(nkEmpty)
  if parsed.tree.len != 1:
    t.fail(lit, "bad expression in format string: " & src)
    return "None"
  t.placeSnippet(parsed.tree[0], lit, offset)
  t.ex(parsed.tree[0])

proc fstringPart(t: var Translator; n: PNode; src: string; base: int;
                 quote: var char; pieces: var seq[(bool, string)]) =
  ## Splits `text {expr!r:spec} text` into literal and replacement pieces;
  ## replacement fields are translated (format specs recursively).
  var i = 0
  var lit = ""
  while i < src.len:
    let c = src[i]
    if c == '{' and i + 1 < src.len and src[i+1] == '{':
      lit.add "{{"
      i += 2
    elif c == '}' and i + 1 < src.len and src[i+1] == '}':
      lit.add "}}"
      i += 2
    elif c == '{':
      if lit.len > 0: pieces.add (false, lit)
      lit = ""
      # find the matching `}`, tracking nesting and string literals
      var depth = 0
      var j = i + 1
      var inStr = '\0'
      var exprEnd = -1     # end of the expression part (before ! or :)
      var conv = ""
      while j < src.len:
        let d = src[j]
        if inStr != '\0':
          if d == '\\': inc j
          elif d == inStr: inStr = '\0'
        elif d in {'"', '\''}: inStr = d
        elif d in {'(', '[', '{'}: inc depth
        elif d in {')', ']'}: dec depth
        elif d == '}':
          if depth == 0: break
          dec depth
        elif depth == 0 and exprEnd < 0:
          if d == '!' and j + 1 < src.len and src[j+1] in {'r', 's', 'a'} and
              (j + 2 >= src.len or src[j+2] in {':', '}'}):
            exprEnd = j
            conv = src[j..j+1]
            j += 1
          elif d == ':':
            exprEnd = j
            break
        inc j
      if exprEnd < 0: exprEnd = j
      let exprSrc = src[i+1 ..< exprEnd]
      let lead = exprSrc.len - exprSrc.strip(trailing = false).len
      var code = t.translateSnippet(n, exprSrc.strip, base + i + 1 + lead)
      if '"' in code: quote = '\''
      var field = "{" & code & conv
      var k = exprEnd + conv.len
      if k < src.len and src[k] == ':':
        # the spec runs to the matching close brace
        var depth2 = 0
        var m = k + 1
        while m < src.len:
          if src[m] == '{': inc depth2
          elif src[m] == '}':
            if depth2 == 0: break
            dec depth2
          inc m
        var sub: seq[(bool, string)]
        t.fstringPart(n, src[k+1 ..< m], base + k + 1, quote, sub)
        field.add ":"
        for (isCode, text) in sub: field.add(if isCode: text else: "\0" & text)
        k = m
      elif k < src.len and src[k] != '}':
        t.fail(n, "malformed format string")
      field.add "}"
      pieces.add (true, field)
      i = k + 1
    else:
      lit.add c
      inc i
  if lit.len > 0: pieces.add (false, lit)

proc fstring(t: var Translator; n: PNode; src: string): (string, int) =
  var quote = '"'
  var pieces: seq[(bool, string)]
  let lit = if n.kind in {nkCallStrLit, nkPrefix}: n[1] else: n
  t.fstringPart(lit, src, 0, quote, pieces)
  var body = ""
  for (isCode, text) in pieces:
    if isCode:
      # literal text inside a spec was marked with a NUL prefix
      var out2 = ""
      var i = 0
      while i < text.len:
        if text[i] == '\0':
          var j = i + 1
          while j < text.len and text[j] notin {'{', '}', '\0'}: inc j
          out2.add strBody(text[i+1 ..< j], quote)
          i = j
        else:
          out2.add text[i]
          inc i
      body.add out2
    else:
      body.add strBody(text, quote)
  ("f" & quote & body & quote, atomPrec)

proc bytesLit(s: string): string =
  ## `b"..."` holds Python escapes verbatim (a raw literal).
  var body = ""
  var i = 0
  while i < s.len:
    if s[i] == '\\' and i + 1 < s.len:
      body.add s[i] & s[i+1]
      i += 2
    elif s[i] == '\\':
      body.add "\\\\"   # (last: itself, not the closing quote's escape)
      inc i
    else:
      if s[i] == '"': body.add '\\'
      body.add s[i]
      inc i
  "b\"" & body & "\""



# ---------------------------------------------------------------------------
# effects: what a proc may raise, for `{.raises.}`

const excParents = {
  "Exception": "BaseException", "ArithmeticError": "Exception",
  "ZeroDivisionError": "ArithmeticError", "OverflowError": "ArithmeticError",
  "FloatingPointError": "ArithmeticError", "LookupError": "Exception",
  "IndexError": "LookupError", "KeyError": "LookupError",
  "ValueError": "Exception", "UnicodeError": "ValueError",
  "UnicodeDecodeError": "UnicodeError", "UnicodeEncodeError": "UnicodeError",
  "TypeError": "Exception", "AttributeError": "Exception",
  "NameError": "Exception", "RuntimeError": "Exception",
  "NotImplementedError": "RuntimeError", "RecursionError": "RuntimeError",
  "OSError": "Exception", "IOError": "OSError", "EnvironmentError": "OSError",
  "FileNotFoundError": "OSError", "FileExistsError": "OSError",
  "PermissionError": "OSError", "TimeoutError": "OSError",
  "BlockingIOError": "OSError", "InterruptedError": "OSError",
  "IsADirectoryError": "OSError", "NotADirectoryError": "OSError",
  "ConnectionError": "OSError", "BrokenPipeError": "ConnectionError",
  "MemoryError": "Exception", "BufferError": "Exception",
  "EOFError": "Exception", "ImportError": "Exception",
  "ModuleNotFoundError": "ImportError", "StopIteration": "Exception",
  "AssertionError": "Exception", "SystemError": "Exception",
  "Warning": "Exception", "DeprecationWarning": "Warning",
  "UserWarning": "Warning", "RuntimeWarning": "Warning",
  "KeyboardInterrupt": "BaseException", "SystemExit": "BaseException",
  "GeneratorExit": "BaseException"}.toTable

proc excParent(t: Translator; name: string): string =
  if name in excParents: return excParents[name]
  for ti in toSeq(t.types.values) & toSeq(t.foreignTypes.values):
    if ti.name == name:
      if ti.pyBases.len > 0:
        let b = ti.pyBases[0]
        return if b.kind == nkDotExpr: identText(b[1]) else: identText(b)
      if ti.base.len > 0 and ti.base in t.types: return t.types[ti.base].name
      if ti.base.len > 0 and ti.base in t.foreignTypes:
        return t.foreignTypes[ti.base].name
  ""

proc excIsA(t: Translator; e, base: string): bool =
  ## Whether exception `e` is `base` or a subclass. An exception of unknown
  ## ancestry is at least an `Exception`.
  if base == "BaseException": return true
  var c = e
  var steps = 0
  while c.len > 0 and steps < 32:
    if c == base: return true
    if c == "BaseException": return false   # the root: not an `Exception`
    let parent = t.excParent(c)
    if parent.len == 0:
      # unknown ancestry: an `Exception`, unless one of the few that are not
      return base == "Exception" and c notin
        ["KeyboardInterrupt", "SystemExit", "GeneratorExit"]
    c = parent
    inc steps
  false

proc note(t: var Translator; n: PNode; names: seq[string]; why: string;
          callee: Sym = nil) =
  ## Records that `n` may raise `names` (or what `callee` raises).
  if not t.fn.active or t.fn.muted > 0: return
  t.fn.effects.add Effect(names: names, callee: callee, node: n, why: why,
    caught: t.fn.catching)

proc funcOf(ty: CyType): CyType =
  ## The C function type `ty` is (a function, a pointer to one, or a
  ## typedef of either), or nil.
  var ty = stripConst(ty)
  while ty != nil and ty.kind in {tkNamed, tkPtr} and ty.base != nil and
      (ty.kind == tkNamed or stripConst(ty.base).kind in {tkFunc, tkNamed}):
    ty = stripConst(ty.base)
  if ty != nil and ty.kind == tkFunc: ty else: nil

proc funcType(t: var Translator; n: PNode): CyType =
  ## The C function type of what `n` names, or nil.
  funcOf(t.typeOfExpr(n))

const cpythonQuiet = ["Py_INCREF", "Py_DECREF", "Py_XINCREF", "Py_XDECREF",
  "Py_CLEAR", "Py_IsInitialized", "PyCapsule_IsValid", "PyErr_Occurred",
  "PyErr_Clear", "PyErr_Display", "PyErr_Print", "PyErr_PrintEx",
  "PyErr_Fetch", "PyGILState_Ensure", "PyGILState_Release",
  "PyBuffer_Release", "PyMem_Free", "PyObject_Free", "PyBytes_AS_STRING",
  "PyBytes_GET_SIZE", "PyTuple_GET_SIZE", "PyList_GET_SIZE",
  "PyTuple_GET_ITEM", "PyList_GET_ITEM", "PyObject_TypeCheck"]
  ## C-API functions whose Cython declarations report no exception

proc cName(t: var Translator; n: PNode): string =
  ## The module (`libc`, `cpython`) a name is cimported from without a Nim
  ## interface, or "".
  if n.kind notin {nkIdent, nkAccQuoted}: return ""
  if t.lookup(identText(n)) != nil: return ""
  t.cNames.getOrDefault(norm(identText(n)))

const valueCalls = ["inc", "dec", "ord", "high", "low", "chr", "echo", "min",
  "max", "abs", "incl", "excl", "card", "contains"]
  ## raise nothing, as in Nim, on C values
const quietCalls = ["sizeof", "addr", "unsafeAddr", "cast", "isNil",
  "releaseGil", "acquireGil", "dereference", "preincrement", "predecrement",
  "global", "nonlocal", "assert", "doAssert"]
  ## raise nothing (an assertion's failure is a defect, as in Nim)

proc pyValue(t: var Translator; n: PNode): bool =
  ## Whether `n` is a Python object, whose operations may raise.
  case n.kind
  of nkCharLit..nkUInt64Lit, nkFloatLit..nkFloat128Lit, nkNilLit: false
  of nkPar:
    n.len == 1 and t.pyValue(n[0])
  of nkCurly:
    n.sons.anyIt(t.pyValue(it))   # of C values: a bitset
  else:
    if n.kind == nkIdent and norm(identText(n)) in ["true", "false", "NULL"]:
      return false
    if t.cName(n).len > 0: return false   # a C constant
    if n.kind in {nkIdent, nkAccQuoted}:
      let s = t.lookup(identText(n))
      if s != nil and s.typ == nil and s.immutable == "a loop variable":
        return false   # see `surelyPython`
    if n.kind in nkCallKinds:
      if t.cName(n[0]).len > 0: return false   # what a C function returns
      if n[0].kind == nkDotExpr and n[0][0].kind in {nkIdent, nkAccQuoted} and
          identText(n[0][0]) in t.cModules and
          t.lookup(identText(n[0][0])) == nil:
        return false   # `math.sqrt(x)`
      let fty = t.funcType(n[0])
      if fty != nil: return false
      if n[0].kind in {nkIdent, nkAccQuoted} and
          norm(identText(n[0])) in valueCalls.mapIt(norm(it)) and
          t.lookup(identText(n[0])) == nil and n.len > 1:
        return n.sons[1..^1].anyIt(t.pyValue(it))
    if n.kind == nkDotExpr:
      if t.dotConversion(n) != nil: return false   # `x.cint`, a conversion
      let recv = n[0]
      if recv.kind in {nkIdent, nkAccQuoted} and t.lookup(identText(recv)) == nil:
        let k = norm(identText(recv))
        if k in t.types and t.types[k].kind == okEnum: return false
        if identText(recv) in t.modules: return false
    var ty = stripConst(t.typeOfExpr(n))
    if ty == nil and n.kind in nkCallKinds:
      let s = t.calleeSym(n)
      if s != nil and s.kind in {syProc, syMethod}: ty = stripConst(s.typ)
    if ty == nil:
      # a member of a C struct, or an item of a C pointer or array, whose
      # type this module can't see (the struct is another module's)
      if n.kind == nkDotExpr:
        let rt = stripConst(t.typeOfExpr(n[0]))
        if rt != nil and rt.kind in {tkPtr, tkNamed, tkArray}: return false
      if n.kind == nkBracketExpr and n.len == 2 and not t.namesType(n[0]):
        let rt = stripConst(t.typeOfExpr(n[0]))
        if rt != nil and rt.kind in {tkPtr, tkArray}: return false
        if rt == nil and n[0].kind == nkDotExpr and not t.pyValue(n[0]):
          return false
      # arithmetic on C values, typed or not by this module
      if n.kind == nkPrefix and identText(n[0]) in ["-", "+"]:
        return t.pyValue(n[1])
      if n.kind == nkInfix and identText(n[0]) in ["+", "-", "*", "div",
          "mod", "shl", "shr", "and", "or", "xor"]:
        return t.pyValue(n[1]) or t.pyValue(n[2])
    ty == nil or ty.kind in {tkPy, tkClass}

proc namesType(t: var Translator; n: PNode): bool =
  ## Whether `n` names a type, module or other namespace rather than a value.
  if n.kind notin {nkIdent, nkAccQuoted}: return false
  let name = identText(n)
  let k = norm(name)
  if t.lookup(name) != nil or k in t.pyValues: return false
  k in t.types or k in t.foreignTypes or name in t.modules or
    name in t.cModules or name == "cython" or primitive(k) != nil or
    libcType(name) != nil or
    (k in t.qualified and t.qualifiedSym(name) == nil and
     t.globals.getOrDefault(k) == nil)

proc qualifiedSym(t: Translator; name: string): Sym =
  ## What `X` is after `from libav as lib import X`: `lib.X`'s symbol.
  let k = norm(name)
  if k notin t.qualified: return nil
  let q = t.qualified[k].split('.')
  if q.len == 2 and q[0] in t.modules:
    t.modules[q[0]].globals.getOrDefault(norm(q[1]))
  else: nil

proc dotConversion(t: var Translator; n: PNode): CyType =
  ## The type `x.T` converts to, when it is method-call syntax for `T(x)`:
  ## T a C primitive, x a C value with no member or proc of that name.
  ## On a Python object or a module, `x.int` is an attribute.
  if n.kind != nkDotExpr or n[1].kind notin {nkIdent, nkAccQuoted}: return nil
  let prim = primitive(norm(identText(n[1])))
  if prim == nil or t.namesType(n[0]): return nil
  let rt = stripConst(t.typeOfExpr(n[0]))
  if rt == nil or rt.kind in {tkPy, tkClass}: return nil
  let ti = t.typeInfoOf(rt)
  if ti != nil and t.memberOf(ti, identText(n[1])) != nil: return nil
  if t.ufcsProc(rt, identText(n[1]))[1] != nil: return nil
  prim

proc noteSym(t: var Translator; n: PNode; s: Sym; why: string) =
  ## A call of proc `s`: what it declares, or, for a proc of this module,
  ## what its body raises. A `method` without `{.raises.}` may be
  ## overridden with anything; an imported C function raises nothing, unless
  ## it reports an error by a return value.
  if s.hasRaises:
    if s.raises.len > 0: t.note(n, s.raises, why)
  elif s.isExtern:
    # (or of an object result, NULL when it raised)
    if s.info != nil and (s.info.exceptval != nil or s.info.ret != nil and
        stripConst(s.info.ret) != nil and stripConst(s.info.ret).kind == tkPy):
      t.note(n, @["Exception"], why)
  elif s.kind == syMethod or s.info == nil:
    t.note(n, @["Exception"], why)
  elif s.info.isMethod and s.info.flavor != pfCdef and
      not t.types.getOrDefault(s.info.owner, TypeInfo()).final:
    # a Python method a subclass may override with anything
    t.note(n, @["Exception"], why)
  else:
    t.note(n, @[], why, s)

proc noteCall(t: var Translator; n: PNode) =
  ## A call may raise what its proc declares or is inferred to raise; a call
  ## into Python, anything.
  var callee = n[0]
  var args = n.sons[1..^1]
  if callee.kind == nkDotExpr and not t.namesType(callee[0]) and
      callee[1].kind in {nkIdent, nkAccQuoted} and
      valueCalls.anyIt(norm(it) == norm(identText(callee[1]))) and
      not t.pyValue(callee[0]):
    # `x.incl y`, method-call syntax for `incl(x, y)`
    args.insert callee[0]
    callee = callee[1]
  proc cCall(t: var Translator; n: PNode; name, module: string;
             args: seq[PNode]) =
    ## A call of a function cimported from a module without a Nim
    ## interface: libc's raise nothing (but take C values); the C API's
    ## may report a Python exception.
    if module in ["libc", "posix"]:
      for a in args:
        if t.surelyPython(a):
          t.note(a, @["Exception"], "passing a Python value to " & name)
    elif not cpythonQuiet.anyIt(norm(it) == norm(name)):
      t.note(n, @["Exception"], "a call of " & name &
        ", which may report a Python exception")
  if callee.kind == nkDotExpr and callee[0].kind in {nkIdent, nkAccQuoted} and
      identText(callee[0]) in t.cModules and t.lookup(identText(callee[0])) == nil:
    # `math.sqrt(x)` after `import libc/math`
    t.cCall(n, identText(callee[1]), t.cModules[identText(callee[0])], args)
    return
  if callee.kind == nkDotExpr and callee[0].kind in {nkIdent, nkAccQuoted} and
      identText(callee[0]) in t.modules and t.lookup(identText(callee[0])) == nil:
    let ti = t.modules[identText(callee[0])].types.getOrDefault(
      norm(identText(callee[1])))
    if ti != nil and ti.kind in {okStruct, okEnum, okAlias}:
      for a in args: t.noteConvert(a, t.resolveType(callee))
      return   # `lib.AVMediaType(x)`, a C type conversion or struct
  if callee.kind in {nkIdent, nkAccQuoted} and t.lookup(identText(callee)) == nil:
    let k = norm(identText(callee))
    if quietCalls.anyIt(norm(it) == k): return
    if k in ["inc", "dec"] and args.len > 0:
      let setter = t.setterOf(args[0])
      if setter != nil:
        t.noteSym(n, setter, "property setter " & setter.outName)
    if k == "len" and args.len == 1:
      let at = stripConst(t.typeOfExpr(args[0]))
      if at != nil and at.kind == tkArray: return   # a C array's length
    if valueCalls.anyIt(norm(it) == k) and args.allIt(
        it.kind in {nkStrLit..nkTripleStrLit} or not t.pyValue(it)):
      return
    let module = t.cName(callee)
    if module.len > 0:
      t.cCall(n, identText(callee), module, args)
      return
    # (`int64_t(x)`: C's own integer names convert as Nim's do)
    let prim = if primitive(k) != nil: primitive(k)
               else: libcType(identText(callee))
    if prim != nil:
      for a in args: t.noteConvert(a, prim)
      return
    let ti = if k in t.types: t.types[k] else: t.foreignTypes.getOrDefault(k)
    if ti != nil and ti.kind in {okStruct, okEnum, okAlias}:
      # a C type conversion or struct
      if ti.kind != okStruct:
        for a in args: t.noteConvert(a, t.resolveType(callee))
      return
  let fty = t.funcType(callee)
  if fty != nil:
    if fty.hasRaises:
      if fty.raises.len > 0:
        t.note(n, fty.raises, "a call through a function pointer")
    else:
      t.note(n, @["Exception"], "a call through a function pointer " &
        "without {.raises.}")
    return
  if callee.kind == nkDotExpr and t.namesType(callee[0]) and
      (norm(identText(callee[0])) in t.types or
       norm(identText(callee[0])) in t.foreignTypes):
    # `Base.m(self, ...)`, a call of the base class's method
    let ti = if norm(identText(callee[0])) in t.types:
               t.types[norm(identText(callee[0]))]
             else: t.foreignTypes[norm(identText(callee[0]))]
    let m = t.memberOf(ti, identText(callee[1]))
    if m != nil and m.kind in {syProc, syMethod}:
      t.noteSym(n, m, "a call of " & m.outName)
      return
  if callee.kind == nkDotExpr and not t.namesType(callee[0]):
    let rt = stripConst(t.typeOfExpr(callee[0]))
    if rt == nil or rt.kind == tkPy:
      t.note(n, @["Exception"], "a call into Python")
      return
  let s = t.calleeSym(n)
  if s != nil and s.kind in {syProc, syMethod}:
    t.noteSym(n, s, "a call of " & s.outName)
    return
  t.note(n, @["Exception"], "a call into Python")

proc noteConvert(t: var Translator; n: PNode; expected: CyType) =
  ## Taking a Python value as a C value (or as an instance of a class)
  ## checks and converts it, which may raise.
  if not t.fn.active or t.fn.muted > 0 or expected == nil: return
  if n.kind in {nkCharLit..nkTripleStrLit, nkNilLit, nkCallStrLit}: return
  if n.kind == nkCurly and n.sons.allIt(not t.pyValue(it)):
    return   # a set of C values, taken as a C bitset
  if n.kind == nkBracket and stripConst(expected) != nil and
      stripConst(expected).kind == tkArray and n.sons.allIt(not t.pyValue(it)):
    return   # an array of C values, taken as a C array
  if n.kind == nkPrefix and identText(n[0]) == "&": return
  var et = stripConst(expected)
  if et == nil: return
  if et.kind == tkPy:
    # `str`, `list`, ...: Cython checks the type of an `object` taken as one
    let ann = pyAnn(et)
    if ann == "object": return
    let vt = stripConst(t.typeOfExpr(n))
    if (vt == nil or pyAnn(vt) == "object") and t.surelyPython(n):
      t.note(n, @["Exception"], "taking a Python value as " & ann)
    return
  if et.kind notin {tkPrim, tkPtr, tkNamed, tkArray, tkClass}: return
  if t.surelyPython(n):
    t.note(n, @["Exception"], "taking a Python value as " & pyAnn(et))

proc defResult(t: var Translator; n: PNode): bool =
  ## Whether `n` is what a def proc returns, or a def property: a Python
  ## object to Cython, whatever the proc declares.
  let s =
    if n.kind in nkCallKinds: t.calleeSym(n)
    elif n.kind == nkDotExpr: t.calleeSym(newTree(nkCall, n))
    else: nil
  s != nil and s.kind in {syProc, syMethod} and s.flavor == pfDef and
    not s.isExtern and
    not (s.info != nil and s.info.twin.len > 0 and isClass(t.typeOfExpr(
      if n.kind == nkDotExpr: n[0]
      elif n[0].kind == nkDotExpr: n[0][0]
      elif n.len > 1: n[1]
      else: newNode(nkEmpty))))
    # (a call that goes to the proc's cdef function, of its C result)

proc cValue(t: var Translator; n: PNode): bool =
  ## Whether Cython takes `n` for a C number. (What this module types as a
  ## C number may still be an object there: `x * 2` of an object `x`.)
  case n.kind
  of nkCharLit..nkUInt64Lit, nkFloatLit..nkFloat128Lit: true
  of nkPar: n.len == 1 and t.cValue(n[0])
  of nkPrefix: identText(n[0]) in ["-", "+", "not"] and t.cValue(n[1])
  of nkInfix:
    if identText(n[0]) in ["+", "-", "*", "div", "mod", "shl", "shr", "and",
        "or", "xor"]:
      t.cValue(n[1]) and t.cValue(n[2])
    else: not t.pyValue(n)
  of nkIdent, nkAccQuoted:
    # (an untyped loop variable is no Python value to `pyValue`, nor C)
    let s = t.lookup(identText(n))
    if s != nil and s.kind in {syVar, syParam} and s.typ == nil: false
    else: not t.pyValue(n)
  else: not t.defResult(n) and not t.pyValue(n)

proc surelyPython(t: var Translator; n: PNode): bool =
  ## Whether `n` is surely a Python object: typed as one, an untyped local,
  ## a name imported from Python, or what a call into Python returns.
  ## (Fields and items this module can't type are often C.)
  if n.kind in {nkCharLit..nkTripleStrLit, nkNilLit}: return false
  let vt = stripConst(t.typeOfExpr(n))
  if vt != nil: return vt.kind == tkPy
  if n.kind in {nkIdent, nkAccQuoted}:
    let s = t.lookup(identText(n))
    if s != nil:
      # (an untyped loop variable is Python only if its loop iterates a
      # Python object, which is counted itself)
      return s.kind in {syVar, syParam} and s.typ == nil and
        s.immutable != "a loop variable"
    return norm(identText(n)) in t.pyValues
  if n.kind in nkCallKinds and t.namesType(n[0]): return false   # `T(x)`
  if n.kind in nkCallKinds and n[0].kind == nkDotExpr and
      t.namesType(n[0][0]) and not t.surelyPython(n[0][0]):
    return false   # `lib.T(x)`, `math.sqrt(x)`
  if n.kind in nkCallKinds and t.pyValue(n):
    return t.calleeSym(n) == nil and t.cName(n[0]).len == 0 and
      t.funcType(n[0]) == nil and not (n[0].kind in {nkIdent, nkAccQuoted} and
      quietCalls.anyIt(norm(it) == norm(identText(n[0]))))
  if n.kind in {nkDotExpr, nkBracketExpr}:
    return t.surelyPython(n[0])   # an attribute or item of a Python object
  false

proc noteIter(t: var Translator; iter: PNode) =
  ## Iterating anything but a range, a C array or one of this module's
  ## iterators goes through Python.
  if iter.kind == nkInfix and identText(iter[0]) in ["..", "..<"]:
    for b in iter.sons[1..2]: t.noteConvert(b, intType)
    return
  if iter.kind in nkCallKinds and iter[0].kind in {nkIdent, nkAccQuoted} and
      norm(identText(iter[0])) in ["countup", "countdown", "range"]:
    for b in iter.sons[1..^1]: t.noteConvert(b, intType)
    return
  let ty = stripConst(t.typeOfExpr(iter))
  if ty != nil and ty.kind == tkArray: return
  if iter.kind in nkCallKinds:
    let s = t.calleeSym(iter)
    if s != nil and s.isIter and s.info != nil and not s.info.isMethod:
      return   # the call itself is counted
  t.note(iter, @["Exception"], "iterating a Python object")

proc setterOf(t: var Translator; target: PNode): Sym =
  ## The property setter an assignment to `x.f` calls, if any.
  if target.kind != nkDotExpr: return nil
  var ti = t.typeInfoOf(t.typeOfExpr(target[0]))
  let k = norm(identText(target[1]))
  while ti != nil:
    for m in ti.methods:
      if m.isSetter and norm(m.name) == k: return m.sym
    ti = if ti.base.len == 0: nil
         elif ti.base in t.types: t.types[ti.base]
         else: t.foreignTypes.getOrDefault(ti.base)

proc paramIndex(t: var Translator; n: PNode): int =
  ## The index of the parameter holding a Python object that `n` names, or -1.
  if n.kind notin {nkIdent, nkAccQuoted}: return -1
  let s = t.lookup(identText(n))
  if s == nil or s.kind != syParam or
      not (s.typ == nil or isPyObject(stripConst(s.typ))): return -1
  t.fn.paramSyms.find(s)

proc noteGc(t: var Translator; n: PNode) =
  ## Records the uses of a parameter that `=destroy` must not make of the
  ## object it frees (see `checkGc`). A node is seen before its operands.
  if not t.fn.active: return
  case n.kind
  of nkIdent, nkAccQuoted:
    let i = t.paramIndex(n)
    if i >= 0 and not t.fn.gcOk.anyIt(it == n):
      t.fn.gcUses.add GcUse(param: i, node: n, escapes: true)
  of nkDotExpr:
    let i = t.paramIndex(n[0])
    if i < 0: return
    let ty = t.typeOfExpr(n[0])
    let ti = t.typeInfoOf(ty)
    var m = if ti != nil: t.memberOf(ti, identText(n[1])) else: nil
    if m == nil: m = t.ufcsProc(ty, identText(n[1]))[1]
    if m == nil: return
    t.fn.gcOk.add n[0]
    if m.kind == syField:
      let r = renderTree(n, {renderNoComments})
      if (m.typ == nil or isPyObject(stripConst(m.typ))) and
          not t.fn.gcOk.anyIt(it == n) and not t.fn.gcGuards.anyIt(it[0] == r):
        t.fn.gcUses.add GcUse(param: i, node: n, field: m)
    elif m.kind in {syProc, syMethod}:   # `p.f`: a property or UFCS call
      t.fn.gcUses.add GcUse(param: i, node: n, callee: m, arg: 0)
  of nkCall, nkCommand:
    let s = t.calleeSym(n)
    if s == nil or s.info == nil: return
    var args = n.sons[1..^1]
    if n[0].kind == nkDotExpr and not t.namesType(n[0][0]) and
        not (n[0][0].kind == nkIdent and identText(n[0][0]) in t.modules):
      args.insert n[0][0]   # `p.f(x)` is `f(p, x)`
    for j, a in args:
      var a = a
      var arg = j
      if a.kind == nkExprEqExpr:
        arg = s.info.params.mapIt(norm(it.name)).find(norm(identText(a[0])))
        a = a[1]
      let i = t.paramIndex(a)
      if i >= 0 and arg >= 0:
        t.fn.gcOk.add a
        t.fn.gcUses.add GcUse(param: i, node: a, callee: s, arg: arg)
  of nkInfix:
    if identText(n[0]) in ["==", "!=", "is", "isnot"]:
      if n[2].kind == nkNilLit: t.fn.gcOk.add n[1]
      if n[1].kind == nkNilLit: t.fn.gcOk.add n[2]
  of nkPrefix:
    if identText(n[0]) == "isNil": t.fn.gcOk.add n[1]
  else: discard

proc noteExpr(t: var Translator; n: PNode) =
  ## What evaluating `n` itself (not its operands) may raise. As in Nim,
  ## defects (division by zero, a nil access) are not counted.
  if not t.fn.active or t.fn.muted > 0: return
  if t.fn.skip.anyIt(it == n): return
  case n.kind
  of nkCall, nkCommand:
    t.noteCall(n)
  of nkCallStrLit:
    if norm(identText(n[0])) in ["fmt", "f"]:
      t.note(n, @["Exception"], "formatting Python values")
  of nkDotExpr:
    let recv = n[0]
    if t.namesType(recv): return
    let ty = t.typeOfExpr(recv)
    let ti = t.typeInfoOf(ty)
    if ti != nil:
      let m = t.memberOf(ti, identText(n[1]))
      if m != nil and m.kind in {syProc, syMethod}:
        t.noteSym(n, m, "property " & m.outName)
        return
      if m != nil: return   # a field
    if t.dotConversion(n) != nil: return   # `x.cint` of a C value
    let us = t.ufcsProc(ty, identText(n[1]))[1]
    if us != nil and us.kind == syProc:
      t.noteSym(n, us, "a call of " & us.outName)   # `x.f`, without parens
      return
    if t.pyValue(recv) and (ti == nil or ti.kind == okClass):
      t.note(n, @["Exception"], "an attribute of a Python object")
  of nkBracketExpr:
    if not t.namesType(n[0]) and t.pyValue(n[0]):
      t.note(n, @["Exception"], "indexing a Python object")
  of nkInfix:
    let op = identText(n[0])
    if op in ["==", "!=", "is", "isnot"] and
        (n[1].kind == nkNilLit or n[2].kind == nkNilLit):
      return
    if op in ["..", "..<", "as", "from", "of"]: return   # `of`: a type test
    if t.pyValue(n[1]) or t.pyValue(n[2]):
      t.note(n, @["Exception"], "`" & op & "` on a Python value")
  of nkPrefix:
    let op = identText(n[0])
    if op == "&":
      t.note(n, @["Exception"], "formatting Python values")
    elif op in ["not", "-", "$", "@"] and t.pyValue(n[1]):
      t.note(n, @["Exception"], "`" & op & "` on a Python value")
  of nkObjConstr:
    let ti = t.typeInfoOf(t.typeOfExpr(n))
    if ti == nil or ti.kind == okClass:
      t.note(n, @["Exception"], "constructing a Python object")
  of nkTableConstr:
    if n.sons.anyIt(it.kind == nkExprColonExpr and t.pyValue(it[0])):
      t.note(n, @["Exception"], "hashing a Python value")
  of nkCurly:
    if n.sons.anyIt(t.pyValue(it)):
      t.note(n, @["Exception"], "hashing a Python value")
  else: discard

proc checkRaises(t: var Translator) =
  ## Infers what each translated proc may raise (through the procs of this
  ## module it calls, to a fixed point) and checks it against `{.raises.}`.
  proc escaping(t: Translator; ev: Effect): seq[string] =
    var names = ev.names
    if ev.callee != nil:
      let c = ev.callee
      names =
        if c.hasRaises: c.raises
        elif c.info != nil and c.info.analyzed: c.info.escapes.mapIt(it[0])
        else: @["Exception"]
    for e in names:
      var caught = false
      for handled in ev.caught:
        if "*" in handled or handled.anyIt(t.excIsA(e, it)): caught = true
      if not caught: result.add e
  var changed = true
  var rounds = 0
  while changed and rounds < 100:
    changed = false
    inc rounds
    for p in t.analyzed:
      for i, ev in p.effects:
        for e in t.escaping(ev):
          if not p.escapes.anyIt(it[0] == e):
            p.escapes.add (e, i)
            changed = true
  for (n, s, allowed) in t.fnPtrChecks:
    let raised =
      if s.hasRaises: s.raises
      elif s.info != nil and s.info.analyzed: s.info.escapes.mapIt(it[0])
      else: @["Exception"]
    for e in raised:
      if not allowed.anyIt(t.excIsA(e, it)):
        t.fail(n, "`" & identText(n) & "` may raise " & e & ", which the " &
          "function-pointer type it is taken as, {.raises: [" &
          allowed.join(", ") & "].}, does not allow")
        break
  for p in t.analyzed:
    if not p.hasRaises: continue
    for (e, i) in p.escapes:
      if p.raises.anyIt(t.excIsA(e, it)): continue
      let ev = p.effects[i]
      let allowed = "{.raises: [" & p.raises.join(", ") & "].}" &
        (if p.raisesFrom.len > 0: " (inherited from " & p.raisesFrom & ")"
         else: "")
      var what = ev.why
      if ev.why == "a raise": what = "raising " & e
      elif ev.why.startsWith("a call of") or ev.why.startsWith("property"):
        what.add ", which may raise " & e
      t.fail(ev.node, shownName(p) & " may raise " & e & " here (" & what &
        "), which its " & allowed & " does not allow; catch it with " &
        "try/except, or list it")

proc checkGc(t: var Translator) =
  ## When a class instance in a reference cycle is collected, the GC first
  ## clears its fields that hold Python objects, setting them to None
  ## (Cython's `tp_clear`); then `=destroy` (`__dealloc__`) runs. Reading such
  ## a field there gets None, which Cython takes for the declared class:
  ## through it, a C field or cdef method reads None's memory. And an object
  ## being freed must not be handed to code that could keep it. So
  ## `=destroy`, and what it passes the object to, may not do either, unless
  ## the class declaring the field is `{.noGcClear.}`.
  proc kept(t: Translator; cls: string): bool =
    let k = norm(cls)
    let ti = if k in t.types: t.types[k] else: t.foreignTypes.getOrDefault(k)
    ti != nil and ti.noGcClear
  proc targets(t: Translator; info: ProcInfo): seq[ProcInfo] =
    ## The procs a call of `info` may run: a method's overrides too.
    result.add info
    if info.isMethod:
      for q in t.analyzed:
        if q != info and q.isMethod and norm(q.name) == norm(info.name) and
            t.isSubclass(q.owner, info.owner):
          result.add q
  var reported: seq[PNode]
  for d in t.analyzed:
    if d.name != "__dealloc__" or d.params.len == 0: continue
    let cls = d.params[0].typ
    let clsName = if cls != nil: pyAnn(cls) else: "its class"
    var stack = @[(d, 0, "")]
    var seen: seq[(ProcInfo, int)]
    while stack.len > 0:
      let (q, idx, via) = stack.pop()
      if seen.anyIt(it[0] == q and it[1] == idx): continue
      seen.add (q, idx)
      for u in q.gcUses:
        if u.param != idx or reported.anyIt(it == u.node): continue
        let at = "`=destroy` of " & clsName &
          (if via.len > 0: " (through " & via & ")" else: "")
        if u.field != nil:
          if t.kept(u.field.owner): continue
          reported.add u.node
          t.fail(u.node, "`" & renderTree(u.node) & "` is a Python object, " &
            "which " & at & " may find cleared to None: when the object is " &
            "in a reference cycle, the GC clears such fields first. Test it " &
            "for nil first, or mark " & u.field.owner & " {.noGcClear.}")
        elif u.escapes:
          reported.add u.node
          t.fail(u.node, at & " hands the object it frees to code NimToCy " &
            "can't follow, which could keep it or use its fields")
        elif u.callee != nil and u.callee.info != nil:
          for target in t.targets(u.callee.info):
            stack.add (target, u.arg,
              (if via.len > 0: via & ", " else: "") & target.nimName)

proc isPath(n: PNode): bool =
  ## Whether `n` names a location without calling anything: `xs`,
  ## `self.items`, which reading twice is reading once.
  case n.kind
  of nkIdent, nkAccQuoted: true
  of nkDotExpr: isPath(n[0])
  of nkPar: n.len == 1 and isPath(n[0])
  else: false

proc atSeqType(t: var Translator; n: PNode; expected: CyType): CyType =
  ## The `seq` of C values that `@x` makes, or nil: `@[1, 2]`, `@arr`.
  if isCSeq(expected): return stripConst(expected)
  if expected != nil and stripConst(expected).kind == tkPy: return nil
  let x = n[1]
  if x.kind == nkBracket:
    if x.len == 0 or x[0].kind == nkForStmt: return nil
    var item: CyType = nil
    for it in x:
      let ty = stripConst(t.typeOfExpr(it))
      if ty == nil or not t.seqItemOk(ty): return nil
      if item == nil: item = ty
    return t.seqType(item)
  let ty = stripConst(t.typeOfExpr(x))
  if ty != nil and ty.kind == tkArray and t.seqItemOk(ty.base):
    return t.seqType(ty.base)
  nil

proc callArgs(code, name: string): string =
  ## The arguments of `code` where it is one call of `name`, else "".
  if not code.startsWith(name & "(") or not code.endsWith(")"): return ""
  var depth = 0
  for i in name.len ..< code.len:
    case code[i]
    of '(': inc depth
    of ')':
      dec depth
      if depth == 0 and i != code.high: return ""
    else: discard
  code[name.len + 1 ..< code.high]

proc seqInto(t: var Translator; dst: string; st: CyType; rhs: string): string =
  ## `rhs`, a value for the local seq `dst`: a copy or a new seq made in the
  ## memory `dst` has, where nothing else holds it (see `seqHelper`).
  if not isCSeq(st) or not t.fn.active: return rhs
  for (op, into) in [("copy", "copyto"), ("new", "renew")]:
    let name = "_ntc_seq_" & op & seqKey(st)
    if name in t.helpers:
      let args = callArgs(rhs, name)
      if args.len > 0:
        return t.seqHelper(st, into) & "(" & dst & ", " & args & ")"
  rhs

proc plainIndex(n: PNode): bool =
  ## Whether `n`, an index, may be worked out twice: names, fields, numbers
  ## and arithmetic of them, which call nothing.
  case n.kind
  of nkIdent, nkAccQuoted, nkIntLit..nkInt64Lit: true
  of nkDotExpr: plainIndex(n[0]) and n[1].kind in {nkIdent, nkAccQuoted}
  of nkPar: n.len == 1 and plainIndex(n[0])
  of nkInfix:
    identText(n[0]) in ["+", "-", "*", "div", "mod", "shl", "shr", "and", "or"] and
      plainIndex(n[1]) and plainIndex(n[2])
  of nkPrefix: identText(n[0]) in ["-", "^"] and plainIndex(n[1])
  else: false

proc seqItemAt(t: var Translator; st: CyType; s, i: string): string =
  ## `s.data[i]`, `i` checked against `s.n` where it is read (`i` and `s`
  ## worked out twice): the check C's, inline, and the error apart, which
  ## Cython would not inline with it.
  discard t.seqHelper(st, "ix")
  let k = if i.allCharsInSet(IdentChars + {'.'}): i else: "(" & i & ")"
  let inRange =
    if i.allCharsInSet(Digits): k & " < " & s & ".n"   # (never negative)
    else: "cython.cast(cython.size_t, " & k & ") < cython.cast(cython.size_t, " &
      s & ".n)"
  s & ".data[" & k & " if " & inRange & " else _ntc_ix_fail(" & s & ".n, " & k & ")]"

proc seqIndex(t: var Translator; n: PNode; st: CyType): (string, int) =
  ## `s[i]`, `s[^k]` or a slice `s[a..b]` of a `seq` of C values: its item,
  ## checked against its length, as Nim's.
  let idx = n[1]
  let s = t.exPrec(n[0], atomPrec)
  proc negLit(x: PNode): bool =
    x.kind in {nkIntLit..nkInt64Lit} and x.intVal < 0 or
      x.kind == nkPrefix and identText(x[0]) == "-" and
      x[1].kind in {nkIntLit..nkInt64Lit}
  if idx.kind == nkInfix and identText(idx[0]) in ["..", "..<", "..^", "..<^"]:
    var op = identText(idx[0])
    var lo = idx[1]
    var hi = idx[2]
    if hi.kind == nkPrefix and identText(hi[0]) == "^" and op in ["..", "..<"]:
      op = if op == "..": "..^" else: "..<^"   # `a ..^ k` is `a .. ^k`
      hi = hi[1]
    let a = if lo.kind == nkPrefix and identText(lo[0]) == "^":
              s & ".n - " & t.exPrec(lo[1], 10)
            else: t.ex(lo, intType)
    let b = case op
      of "..": t.offsetBy(hi, 1)
      of "..<": t.ex(hi, intType)
      of "..^": s & ".n - " & t.exPrec(hi, 10) & " + 1"
      else: s & ".n - " & t.exPrec(hi, 10)
    return (t.seqHelper(st, "slice") & "(" & t.ex(n[0]) & ", " & a & ", " & b & ")",
      atomPrec)
  if negLit(idx):
    t.fail(idx, "a negative index is out of bounds, as in Nim; count " &
      "from the end with `^`: `a[^1]` is the last item")
  let i =
    if idx.kind == nkPrefix and identText(idx[0]) == "^":
      if idx[1].kind in {nkIntLit..nkInt64Lit} and idx[1].intVal <= 0:
        t.fail(idx, "`" & renderTree(idx) & "` is out of bounds, as in Nim: " &
          "`^1` is the last item")
      s & ".n - " & t.exPrec(idx[1], 10)
    else: t.ex(idx, intType)
  if isPath(n[0]) and plainIndex(idx):
    (t.seqItemAt(st, s, i), atomPrec)
  elif isPath(n[0]):
    (s & ".data[" & t.seqHelper(st, "ix") & "(" & s & ".n, " & i & ")]", atomPrec)
  else:
    (t.seqHelper(st, "at") & "(" & t.ex(n[0]) & ", " & i & ")", atomPrec)

proc seqCall(t: var Translator; n: PNode): (string, int) =
  ## A call of Nim's procs of a `seq` of C values (`newSeq[int](n)`,
  ## `s.add x`, `s.len`), or "" for any other.
  let callee = n[0]
  if callee.kind == nkBracketExpr and callee.len == 2 and
      callee[0].kind in {nkIdent, nkAccQuoted} and t.lookup(identText(callee[0])) == nil:
    let f = norm(identText(callee[0]))
    if f in ["newseq", "newsequninit", "newseqofcap"] and n.len <= 2:
      let item = t.resolveType(callee[1])
      if item != nil and t.seqItemOk(item):
        let st = t.seqType(item)
        let arg = if n.len > 1: t.ex(n[1], intType) else: "0"
        return (t.seqHelper(st, if f == "newseqofcap": "ofcap" else: "new") &
          "(" & arg & ")", atomPrec)
    return ("", 0)
  var fname: string
  var args: seq[PNode]
  if callee.kind == nkDotExpr:
    fname = identText(callee[1])
    args = @[callee[0]] & n.sons[1..^1]
  elif callee.kind in {nkIdent, nkAccQuoted}:
    fname = identText(callee)
    args = n.sons[1..^1]
    if t.lookup(fname) != nil: return ("", 0)   # the module's own
  else: return ("", 0)
  if args.len == 0 or args.anyIt(it.kind == nkExprEqExpr): return ("", 0)
  let st = t.typeOfExpr(args[0])
  if not isCSeq(st): return ("", 0)
  let s = t.exPrec(args[0], atomPrec)
  case norm(fname)
  of "len":
    if args.len == 1: return (s & ".n", atomPrec)
  of "high":
    if args.len == 1: return (s & ".n - 1", 9)
  of "low":
    if args.len == 1: return ("0", atomPrec)
  of "add":
    if args.len == 2:
      t.checkAssignable(args[0])
      if isCSeq(t.typeOfExpr(args[1])):
        return (t.seqHelper(st, "extend") & "(" & s & ", " & t.ex(args[1]) & ")", atomPrec)
      return (t.seqHelper(st, "add") & "(" & s & ", " & t.ex(args[1], st.elem) & ")",
        atomPrec)
  of "setlen":
    if args.len == 2:
      t.checkAssignable(args[0])
      return (t.seqHelper(st, "setlen") & "(" & s & ", " & t.ex(args[1], intType) & ")",
        atomPrec)
  of "pop":
    if args.len == 1:
      t.checkAssignable(args[0])
      return (t.seqHelper(st, "pop") & "(" & s & ")", atomPrec)
  of "contains":
    if args.len == 2:
      return (t.seqHelper(st, "has") & "(" & s & ", " & t.ex(args[1], st.elem) & ")",
        atomPrec)
  of "$":
    if args.len == 1: return (t.seqHelper(st, "str") & "(" & s & ")", atomPrec)
  of "topy":
    if args.len == 1: return (t.seqHelper(st, "list") & "(" & s & ")", atomPrec)
  else: discard
  ("", 0)

proc seqInfix(t: var Translator; n: PNode): (string, int) =
  ## `x in s`, `s == o`, `s & o` of `seq`s of C values, or "" for any other.
  let op = identText(n[0])
  let lt = t.typeOfExpr(n[1])
  let rt = t.typeOfExpr(n[2])
  case op
  of "in", "notin":
    if isCSeq(rt):
      let code = t.seqHelper(rt, "has") & "(" & t.ex(n[2]) & ", " &
        t.ex(n[1], stripConst(rt).elem) & ")"
      return (if op == "in": (code, atomPrec) else: ("not " & code, 3))
  of "==", "!=":
    if isCSeq(lt) and isCSeq(rt):
      let code = t.seqHelper(lt, "eq") & "(" & t.ex(n[1]) & ", " & t.ex(n[2]) & ")"
      return (if op == "==": (code, atomPrec) else: ("not " & code, 3))
  of "&":
    if isCSeq(lt) or isCSeq(rt):
      let st = if isCSeq(lt): lt else: rt
      proc side(t: var Translator; x: PNode; ty: CyType): string =
        if isCSeq(ty): t.ex(x)
        else: t.seqHelper(st, "of") & "((" & t.ex(x, stripConst(st).elem) & ",))"
      return (t.seqHelper(st, "cat") & "(" & t.side(n[1], lt) & ", " &
        t.side(n[2], rt) & ")", atomPrec)
  else: discard
  ("", 0)

proc folded(t: var Translator; n: PNode; called: var bool): (bool, BiggestInt) =
  ## The value of `n`, worked out now where Nim's checker would see a
  ## constant: char and integer literals, `ord`, `chr`, strutils'
  ## `toUpperAscii` and `toLowerAscii` of one, and `+`, `-`, `*` of them.
  ## `called`: whether a call was folded.
  case n.kind
  of nkCharLit: (true, n.intVal)
  of nkIntLit: (true, n.intVal)
  of nkPar:
    if n.len == 1: t.folded(n[0], called) else: (false, 0)
  of nkCall, nkCommand, nkDotExpr:
    var f, arg: PNode
    if n.kind == nkDotExpr: (f, arg) = (n[1], n[0])
    elif n.len == 2 and n[0].kind == nkDotExpr: return (false, 0)
    elif n.len == 2: (f, arg) = (n[0], n[1])
    elif n.len == 1 and n[0].kind == nkDotExpr: (f, arg) = (n[0][1], n[0][0])
    else: return (false, 0)
    if f.kind notin {nkIdent, nkAccQuoted}: return (false, 0)
    let name = norm(identText(f))
    if name notin ["ord", "chr", "toupperascii", "tolowerascii"] or
        t.lookup(identText(f)) != nil:
      return (false, 0)
    let (ok, v) = t.folded(arg, called)
    if not ok: return (false, 0)
    # (of a char: `toUpperAscii` of a str is another proc)
    if name in ["toupperascii", "tolowerascii"] and
        not (arg.kind == nkCharLit or t.typeOfExpr(arg) == charType):
      return (false, 0)
    if name == "chr" and v notin 0 .. 255: return (false, 0)
    called = true
    case name
    of "toupperascii": (true, (if v in ord('a') .. ord('z'): v - 32 else: v))
    of "tolowerascii": (true, (if v in ord('A') .. ord('Z'): v + 32 else: v))
    else: (true, v)
  of nkInfix:
    let op = identText(n[0])
    if op notin ["+", "-", "*"]: return (false, 0)
    let (a, x) = t.folded(n[1], called)
    if not a: return (false, 0)
    let (b, y) = t.folded(n[2], called)
    if not b: return (false, 0)
    if x.abs > 1 shl 40 or y.abs > 1 shl 20: return (false, 0)
    case op
    of "+": (true, x + y)
    of "-": (true, x - y)
    else: (true, x * y)
  else: (false, 0)

proc expr(t: var Translator; n: PNode; expected: CyType = nil): (string, int) =
  if n.kind in {nkCall, nkCommand, nkInfix, nkDotExpr}:
    # (an integer that Nim's checker sees as a constant: `ord('a')`,
    # `ord(toUpperAscii('q')) + 1`, its value)
    var called = false
    let (ok, v) = t.folded(n, called)
    if ok and called and t.typeOfExpr(n) in [intType, nil] and
        (n.kind != nkDotExpr or norm(identText(n[1])) == "ord"):
      if n.kind notin {nkInfix} and not (n.kind in {nkCall, nkCommand} and
          norm(identText(if n[0].kind == nkDotExpr: n[0][1] else: n[0])) == "ord"):
        discard   # (a char: written as it was)
      else:
        return ($v, if v < 0: 11 else: atomPrec)
  if expected != nil and n.kind in {nkIdent, nkAccQuoted, nkDotExpr, nkCall,
      nkCommand, nkBracketExpr, nkPrefix, nkInfix, nkPar} and
      stripConst(expected).kind == tkPy:
    # a `seq` of C values where a Python object goes: a list of its items
    let st = t.typeOfExpr(n)
    if isCSeq(st):
      return (t.seqHelper(st, "list") & "(" & t.expr(n)[0] & ")", atomPrec)
  if n.kind == nkCall and n.len == 1 and t.dotConversion(n[0]) != nil:
    return t.expr(n[0], expected)   # `x.cdouble()`
  if expected != nil and n.kind in {nkIdent, nkAccQuoted}:
    # a proc taken as a function pointer raises no more than its type lists
    let fty = funcOf(expected)
    if fty != nil and fty.hasRaises:
      var s = t.lookup(identText(n))
      if s == nil: s = t.globals.getOrDefault(norm(identText(n)))
      if s != nil and s.kind == syProc: t.fnPtrChecks.add (n, s, fty.raises)
  t.noteGc(n)
  t.noteExpr(n)
  t.noteConvert(n, expected)
  case n.kind
  of nkNilLit: (nilFor(expected), atomPrec)
  of nkCharLit:
    # (`ord('a')`, its value where it is no character Python's source shows)
    if n.intVal in 32 .. 126:
      ("ord(" & strLit($chr(n.intVal)).replace("\"", "'") & ")", atomPrec)
    else: ($n.intVal, atomPrec)
  of nkUIntLit..nkUInt64Lit:
    # (an unsigned literal's value, which the parser keeps in an int64)
    ($cast[uint64](n.intVal), atomPrec)
  of nkIntLit..nkInt64Lit: ($n.intVal, atomPrec)
  of nkFloatLit..nkFloat128Lit:
    var s = $n.floatVal
    if '.' notin s and 'e' notin s and 'n' notin s: s.add ".0"
    (s, atomPrec)
  of nkStrLit..nkTripleStrLit: (strLit(n.strVal), atomPrec)
  of nkIdent, nkAccQuoted, nkSym: (t.nameRef(n), atomPrec)
  of nkPar:
    if n.len == 1:
      let inner = n[0]
      if inner.kind == nkInfix and identText(inner[0]) in cmpOps and
          identText(inner[0]) != "of":   # `isinstance(...)` is an atom
        return ("(" & t.ex(inner, expected) & ")", atomPrec)
      t.expr(inner, expected)
    else:
      ("(" & t.argList(n.sons) & ")", atomPrec)
  of nkStmtListExpr:
    let inner = unwrap(n)
    if n.len >= 1 and n[0].kind in {nkVarSection, nkLetSection}:
      # `(var x = value; expr)`: declares x for `expr`, which is the value.
      # Python's `:=`, at the first use of x in `expr`.
      let sec = n[0]
      if n.len != 2 or sec.len != 1 or sec[0].kind != nkIdentDefs or
          sec[0].len != 3 or sec[0][2].kind == nkEmpty:
        t.fail(n, "a declaration inside an expression declares one name " &
          "with a value, then gives the expression: `(var x = value; x != nil)`")
        return ("None", atomPrec)
      let defs = sec[0]
      let typ = if defs[1].kind == nkEmpty: nil else: t.resolveType(defs[1])
      let inferred = if typ == nil: t.typeOfExpr(defs[2]) else: nil
      let value = t.exPrec(defs[2], 1, typ)
      let sym = t.declareLocal(identText(defs[0]), typ)
      if typ == nil: sym.typ = inferred
      let (savedSym, savedValue) = (t.walrusSym, t.walrusValue)
      (t.walrusSym, t.walrusValue) = (sym, value)
      result = t.expr(n[1], expected)
      if t.walrusSym == sym:
        t.fail(n[1], "the expression after `;` must use '" &
          identText(defs[0]) & "'")
      (t.walrusSym, t.walrusValue) = (savedSym, savedValue)
      return
    elif inner.kind == nkForStmt:
      if cast[pointer](n) notin t.fused:
        t.fail(n, "`(for ...)` is not Nim: write the loop that fills a " &
          "list, `var xs = PyList()` and then `for x in ys: xs.add f(x)`; " &
          "given only to `tuple`, `sum`, `min`, `max`, `sorted` or " &
          "`sep.join` in the next statement, it becomes a generator " &
          "expression there")
        return ("()", atomPrec)
      (t.comprehension(inner, "(", ")"), atomPrec)
    elif inner != n: t.expr(inner, expected)
    else:
      t.fail(n, "unsupported expression: statement list")
      ("None", atomPrec)
  of nkTupleConstr:
    # (a seq read into a tuple is copied, as Nim's is)
    let inner = if n.sons.anyIt(it.kind in {nkExprColonExpr, nkExprEqExpr}): t.argList(n.sons)
                else: n.sons.mapIt(t.copied(it, t.ex(it))).join(", ")
    ("(" & inner & (if n.len == 1: ",)" else: ")"), atomPrec)
  of nkBracket:
    if n.len == 1 and n[0].kind == nkForStmt:
      if cast[pointer](n) notin t.fused:
        t.fail(n, "`[for ...]` is not Nim: write the loop, " &
          "`var xs = PyList()` and then `for x in ys: xs.add f(x)`, " &
          "which becomes a list comprehension")
        return ("[]", atomPrec)
      return (t.comprehension(n[0], "[", "]"), atomPrec)
    # (a seq read into it is copied, as Nim's is)
    ("[" & n.sons.mapIt(t.copied(it, t.ex(it))).join(", ") & "]", atomPrec)
  of nkCurly:
    if isFlagSet(expected):
      let mask = t.flagMask(expected, n)
      return ((if mask.len > 0: mask else: "0"), atomPrec)
    if n.len == 1 and n[0].kind == nkForStmt:
      if cast[pointer](n) notin t.fused:
        t.fail(n, "`{for ...}` is not Nim: write the loop, " &
          "`var d = PyDict()` and then `for x in ys: d[k] = v` (or " &
          "`var s = PySet()` and `s.incl e`), which becomes a comprehension")
        return ("{}", atomPrec)
      return (t.comprehension(n[0], "{", "}",
        isDict = t.typeOfExpr(n) == dictType), atomPrec)
    if n.anyIt(it.kind == nkExprColonExpr):
      # a dict with `**spread` entries
      var parts: seq[string]
      for it in n:
        parts.add(if it.kind == nkExprColonExpr: t.ex(it[0]) & ": " & t.ex(it[1])
                  else: t.ex(it))
      return ("{" & parts.join(", ") & "}", atomPrec)
    ("{" & t.argList(n.sons) & "}", atomPrec)
  of nkTableConstr:
    var parts: seq[string]
    for kv in n: parts.add t.ex(kv[0]) & ": " & t.ex(kv[1])
    ("{" & parts.join(", ") & "}", atomPrec)
  of nkDotExpr:
    let field = identText(n[1])
    if norm(field) in ["high", "low"] and t.looksLikeType(n[0]):
      let limit = intLimit(t.resolveType(n[0]), norm(field) == "high")
      if limit.len > 0: return (limit, atomPrec)
    let recvT = t.typeOfExpr(n[0])
    let container = recvT != nil and recvT.kind == tkPy
    if isCSeq(recvT):
      let sc = t.seqCall(newTree(nkCall, n.info, n))
      if sc[0].len > 0: return sc
    if t.dotConversion(n) != nil:
      # `x.cdouble`, method-call syntax for the conversion `cdouble(x)`
      return t.expr(newTree(nkCall, n.info, n[1], n[0]), expected)
    case norm(field)
    of "len":
      let lti = t.typeInfoOf(recvT)
      let lm = if lti != nil: t.memberOf(lti, field) else: nil
      if container or (lm != nil and lm.outName == "__len__"):
        return ("len(" & t.ex(n[0]) & ")", atomPrec)
    of "high":
      if container: return ("len(" & t.ex(n[0]) & ") - 1", 9)
    of "isnil": return t.nilCompare(n[0], false)
    of "card":
      if isFlagSet(recvT): return t.expr(newTree(nkCall, n.info, n[1], n[0]), expected)
    of "topy": return t.expr(n[0], expected)   # boxing is implicit in Python
    of "classname", "classmodule":
      # `x.className`, `x.classModule`: the name and module of x's
      # (run-time) class, unless the class has a member of that name.
      let cti = t.typeInfoOf(recvT)
      if cti == nil or t.memberOf(cti, field) == nil:
        return (t.exPrec(n[0], atomPrec) & ".__class__." &
          (if norm(field) == "classname": "__name__" else: "__module__"),
          atomPrec)
    of "totable", "toorderedtable", "tohashset":
      let conv = if norm(field) == "tohashset": "set(" else: "dict("
      if n[0].kind in {nkTableConstr, nkCurly, nkBracket}:
        return t.expr(n[0])
      return (conv & t.ex(n[0]) & ")", atomPrec)
    else: discard
    block:
      let k = t.stdProc(field, @[n[0]])
      if k.len > 0: return t.stdCall(k, @[n[0]])
    # UFCS without parens: `x.foo` where `foo` is a module proc.
    if n[0].kind in {nkIdent, nkAccQuoted} and
        identText(n[0]) in t.moduleAliases:
      return (identText(n[0]) & "." & field, atomPrec)
    let recvType = t.typeOfExpr(n[0])
    let ti = t.typeInfoOf(recvType)
    let m = if ti != nil: t.memberOf(ti, field) else: nil
    if m != nil and m.hidden:
      t.fail(n[1], "field '" & m.outName & "' of " & m.owner &
        " is not exported by its module; declare it `" & field &
        "*` to use it here")
    # UFCS only on a receiver of known (non-Python) type: on a Python object
    # `x.f` is an attribute, whatever module procs normalize to `f`.
    if m == nil and recvType != nil and recvType.kind != tkPy:
      let (prefix, g) = t.ufcsTarget(n[1], recvType, field)
      if g != nil:
        return (prefix & g.outName & "(" & t.ex(n[0]) & ")", atomPrec)
    if m != nil and m.info != nil and m.info.isProperty and
        isClass(recvType) and cast[pointer](n) notin t.targets:
      # a property read: its getter's cdef function, as a call's
      let twin = t.twinOf(m, [])
      if twin.len > 0: return (twin & "(" & t.ex(n[0]) & ")", atomPrec)
    let name = if m != nil: m.outName else: safeName(field)
    (t.exPrec(n[0], atomPrec) & "." & name, atomPrec)
  of nkBracketExpr:
    if n.len == 1:   # dereference: p[]
      return (t.exPrec(n[0], atomPrec) & "[0]", atomPrec)
    if n.len == 2:
      let st = t.typeOfExpr(n[0])
      if isCSeq(st): return t.seqIndex(n, st)
    let idx = n[1]
    var code: string
    # As in Nim: `a[^1]` is the last item, `a[^0]` is out of bounds, and so is
    # a negative index of a sequence (in Python, `a[-1]` would count from the
    # end). A C array's `^k` is `N - k`: Cython doesn't count from its end.
    let at = stripConst(t.typeOfExpr(n[0]))
    let size = if at != nil and at.kind == tkArray: at.size else: ""
    let isSeq = at != nil and (at.kind in {tkArray, tkMemView} or
      at.kind == tkPy and (at.elem != nil or at.cName in
        ["list", "tuple", "str", "bytes", "bytearray"]))
    proc negLit(x: PNode): bool =
      x.kind in {nkIntLit..nkInt64Lit} and x.intVal < 0 or
        x.kind == nkPrefix and identText(x[0]) == "-" and
        x[1].kind in {nkIntLit..nkInt64Lit}
    for it in n.sons[1..^1]:
      let ends = if it.kind == nkInfix and identText(it[0]) in
                   ["..", "..<", "..^", "..<^"]: @[it[1], it[2]] else: @[it]
      for e in ends:
        if isSeq and negLit(e):
          t.fail(e, "a negative index is out of bounds, as in Nim; count " &
            "from the end with `^`: `a[^1]` is the last item")
        if e.kind == nkPrefix and identText(e[0]) == "^":
          if e[1].kind in {nkIntLit..nkInt64Lit} and e[1].intVal <= 0:
            t.fail(e, "`" & renderTree(e) & "` is out of bounds, as in Nim: " &
              "`^1` is the last item")
          if at != nil and at.kind == tkPtr and e == it:
            t.fail(e, "`^` counts from the end, and a pointer has none")
      if it.kind == nkInfix and identText(it[0]) in ["..^", "..<^"]:
        if it[2].kind in {nkIntLit..nkInt64Lit} and it[2].intVal <= 0:
          t.fail(it, "`^" & renderTree(it[2]) & "` is out of bounds, as " &
            "in Nim: `^1` is the last item")
        # (`p[0..^1]` of a `char *` is fine: a C string ends at its NUL)
    if n.len > 2:
      var parts: seq[string]
      for it in n.sons[1..^1]:
        if it.kind == nkInfix and identText(it[0]) in ["..", "..<", "..^", "..<^"]:
          parts.add t.sliceCode(it)
        else:
          parts.add t.ex(it)
      code = parts.join(", ")
    elif idx.kind == nkInfix and identText(idx[0]) in ["..", "..<", "..^", "..<^"]:
      code = t.sliceCode(idx, size)
    elif idx.kind == nkPrefix and identText(idx[0]) == "^":
      code = t.fromEndCode(idx[1], size)
    elif n.len == 2 and idx.kind in {nkCall, nkCommand} and
        norm(identText(idx[0])) == "slice" and idx.len in 3..4:
      var parts: seq[string]
      for a in idx.sons[1..^1]:
        parts.add(if a.kind == nkNilLit: "" else: t.ex(a))
      code = parts.join(":")
    else:
      code = n.sons[1..^1].mapIt(t.ex(it)).join(", ")
    (t.exPrec(n[0], atomPrec) & "[" & code & "]", atomPrec)
  of nkCast:
    ("cython.cast(" & t.typeExpr(n[0]) & ", " & t.ex(n[1]) & ")", atomPrec)
  of nkObjConstr:
    let ti = t.findType(identText(n[0]))
    if ti == nil:
      t.fail(n, "unknown object type: " & identText(n[0]))
      return ("None", atomPrec)
    var parts: seq[string]
    for kv in n.sons[1..^1]:
      let f = t.memberOf(ti, identText(kv[0]))
      let fname = if f != nil: f.outName else: identText(kv[0])
      let ft = if f != nil: f.typ else: nil
      parts.add fname & "=" & t.copied(kv[1], t.ex(kv[1], ft), ft)
    if ti.kind == okClass and parts.len > 0:
      t.fail(n, "field initialisers on a cdef class are unsupported; " &
        "assign the fields after construction")
    (ti.name & "(" & parts.join(", ") & ")", atomPrec)
  of nkCallStrLit:
    let lit = n[1].strVal
    case norm(identText(n[0]))
    of "b": (bytesLit(lit), atomPrec)
    of "fmt", "f": t.fstring(n, lit)
    of "r": ("r" & strLit(lit), atomPrec)
    else: t.callExpr(n)
  of nkCall, nkCommand:
    let s = t.calleeSym(n)
    if s != nil and s.info != nil and s.info.borrowed:
      # (a borrowed `PyObject *`: as an object, Cython takes a reference)
      ("cython.cast(object, " & t.callExpr(n)[0] & ")", atomPrec)
    else: t.callExpr(n)
  of nkLambda:
    let fp = n[3]
    var ps: seq[string]
    for defs in fp.sons[1..^1]:
      for nameNode in defs.sons[0..^3]:
        ps.add identText(nameNode) &
          (if defs[^1].kind != nkEmpty: "=" & t.ex(defs[^1]) else: "")
    var body = n[6]
    body = unwrap(body)
    (("lambda" & (if ps.len > 0: " " & ps.join(", ") else: "") & ": " &
      t.exPrec(body, 1)), 0)
  of nkInfix:
    let op = identText(n[0])
    if op in ["of", "or"]:
      # `x of A or x of B` is `isinstance(x, (A, B))`
      proc ofChain(n: PNode; subject: var PNode; types: var seq[PNode]): bool =
        if n.kind == nkPar and n.len == 1: return ofChain(n[0], subject, types)
        if n.kind != nkInfix: return false
        case identText(n[0])
        of "of":
          proc plain(n: PNode): bool =
            n.kind in {nkIdent, nkAccQuoted} or
              n.kind == nkDotExpr and plain(n[0])
          if not plain(n[1]): return false   # evaluated once per test
          if subject != nil and renderTree(n[1]) != renderTree(subject):
            return false
          if subject == nil: subject = n[1]
          types.add n[2]
          true
        of "or": ofChain(n[1], subject, types) and ofChain(n[2], subject, types)
        else: false
      var subject: PNode = nil
      var types: seq[PNode]
      if ofChain(n, subject, types):
        for ty in types: t.checkImpossibleOf(subject, ty)
        let ts = types.mapIt(t.ex(it))
        return ("isinstance(" & t.ex(subject) & ", " &
          (if ts.len == 1: ts[0] else: "(" & ts.join(", ") & ")") & ")", atomPrec)
      if op == "of":
        t.checkImpossibleOf(n[1], n[2])
        return ("isinstance(" & t.ex(n[1]) & ", " & t.ex(n[2]) & ")", atomPrec)
    if op in ["in", "notin", "==", "!=", "&"]:
      let sc = t.seqInfix(n)
      if sc[0].len > 0: return sc
    if op in ["==", "!=", "is", "isnot"]:
      let negate = op in ["!=", "isnot"]
      if n[2].kind == nkNilLit: return t.nilCompare(n[1], negate)
      if n[1].kind == nkNilLit: return t.nilCompare(n[2], negate)
    if op in ["==", "!=", "<", "<=", ">", ">="]:
      t.checkIntCompare(n)
      t.checkLiteralRange(n)
    if op in ["==", "!="]: t.checkImpossibleCompare(n)
    if op in ["and", "or", "xor"]:
      let bitwise = t.isBitwise(n)
      let (pyOp, prec) =
        if bitwise:
          case op
          of "and": ("&", 7)
          of "or": ("|", 5)
          else: ("^", 6)
        else:
          case op
          of "and": ("and", 2)
          of "or": ("or", 1)
          else: ("!=", 4)
      let l = t.exPrec(n[1], prec)
      # (`x of Kid and x.shown`: on the right, `x` is a `Kid`, as in an
      # `if x of Kid:` branch)
      let held = if op == "and" and not bitwise: t.narrow(n[1], n[2])
                 else: @[]
      let r = t.exPrec(n[2], prec + 1)
      t.restore(held)
      return (l & " " & pyOp & " " & r, prec)
    if op in ["in", "notin"]:
      # membership in a `set[Enum]` tests a bit
      let st = t.typeOfExpr(n[2])
      if isFlagSet(st):
        return ("(" & t.flagOperand(st, n[2], 8) & " & " & t.flagBits(st, n[1]) &
          (if op == "in": ") != 0" else: ") == 0"), 4)
    if op in ["<=", "<", ">=", ">"] and
        (isFlagSet(t.typeOfExpr(n[1])) or isFlagSet(t.typeOfExpr(n[2]))):
      # (of bit sets: a subset, no bit outside the other's; a proper one is
      # not equal too)
      let st = if isFlagSet(t.typeOfExpr(n[1])): t.typeOfExpr(n[1]) else: t.typeOfExpr(n[2])
      let (a, b) = if op in ["<=", "<"]: (n[1], n[2]) else: (n[2], n[1])
      let (x, y) = (t.flagOperand(st, a, 8), t.flagOperand(st, b, 11))
      var code = "(" & x & " & ~" & y & ") == 0"
      if op in ["<", ">"]: code = "(" & code & " and " & x & " != " & y & ")"
      return (code, if op in ["<", ">"]: atomPrec else: 4)
    if op in ["+", "-", "*"] and isFlagSet(t.typeOfExpr(n[1])):
      let st = t.typeOfExpr(n[1])
      let l = t.flagOperand(st, n[1], if op == "+": 5 else: 8)
      case op
      of "+": return (l & " | " & t.flagOperand(st, n[2], 6), 5)
      of "*": return (l & " & " & t.flagOperand(st, n[2], 8), 7)
      else: return (l & " & ~" & t.flagOperand(st, n[2], 11), 7)
    if op == ":=":
      t.fail(n, "`:=` is not Nim; write `(var " & t.ex(n[1]) &
        " = value; " & t.ex(n[1]) & ")`")
      return ("None", atomPrec)
    if op == "^":
      return (t.exPrec(n[1], 13) & " ** " & t.exPrec(n[2], 12), 12)
    if op in ["..", "..<"]:
      let hi = if op == "..": t.offsetBy(n[2], 1) else: t.ex(n[2])
      let lo = if n[1].kind in {nkIntLit..nkInt64Lit} and n[1].intVal == 0: ""
               else: t.ex(n[1]) & ", "
      return ("range(" & lo & hi & ")", atomPrec)
    if op notin binOps:
      t.fail(n, "unsupported operator: " & op)
      return ("None", atomPrec)
    let (pyOp, prec) = binOps[op]
    let lt = t.typeOfExpr(n[1])
    let rt = t.typeOfExpr(n[2])
    if op == "+" and (isText(n[1], lt) or isText(n[2], rt)):
      t.fail(n, "strings are concatenated with `&`, not `+`")
    if op == "&" and (isCChar(lt) or isCChar(rt)) and not isCSeq(lt) and
        not isCSeq(rt):
      # (a `char` joined to a string: a one-character str)
      let l = if isCChar(lt): t.strPart(n[1]) else: t.exPrec(n[1], prec, rt)
      let r = if isCChar(rt): t.strPart(n[2]) else: t.exPrec(n[2], prec + 1, lt)
      return (l & " + " & r, prec)
    if op in ["<", "<=", ">", ">="] and (isCChar(lt) or isCChar(rt)):
      # (Nim's `char` is 0 .. 255, where C's may be signed)
      return ("cython.cast(cython.uchar, " & t.ex(n[1]) & ") " & pyOp &
        " cython.cast(cython.uchar, " & t.ex(n[2]) & ")", prec)
    let nonzero = n[2].kind in {nkIntLit..nkUInt64Lit} and n[2].intVal != 0 or
      n[2].kind in {nkFloatLit..nkFloat64Lit} and n[2].floatVal != 0
    if op == "/" and not nonzero and t.cValue(n[1]) and t.cValue(n[2]):
      # Nim's: C's, of floats (an integer made one), which gives `inf` or
      # `nan` where Python's `/` raises ZeroDivisionError
      var a = t.exPrec(n[1], 0, rt)
      var b = t.exPrec(n[2], 0, lt)
      if lt != nil and lt.isInt: a = "cython.cast(cython.double, " & a & ")"
      if rt != nil and rt.isInt: b = "cython.cast(cython.double, " & b & ")"
      return ("cython.cdiv(" & a & ", " & b & ")", atomPrec)
    if op in ["div", "mod"] and t.cValue(n[1]) and t.cValue(n[2]):
      # Nim's: C's `/` and `%`, which truncate, and check nothing
      return ("cython." & (if op == "div": "cdiv(" else: "cmod(") &
        t.exPrec(n[1], 0, rt) & ", " & t.exPrec(n[2], 0, lt) & ")", atomPrec)
    # Nim's `shl`/`shr` bind like `*`; Python's shifts bind looser than `+`.
    let need = if op in ["shl", "shr"]: 10 else: prec
    var l = t.exPrec(n[1], need, rt)
    let r = t.exPrec(n[2], if op in ["shl", "shr"]: 10 else: prec + 1, lt)
    if op == "shl" and n[1].kind in nkIntLit..nkUInt64Lit and
        n[2].kind notin nkIntLit..nkUInt64Lit:
      # (a literal shifted: of its Nim type, `int` unless it says, where C's
      # literal is an `int`, of 32 bits)
      const names = [nkIntLit: "int", nkInt8Lit: "int8", nkInt16Lit: "int16",
        nkInt32Lit: "int32", nkInt64Lit: "int64", nkUIntLit: "uint",
        nkUInt8Lit: "uint8", nkUInt16Lit: "uint16", nkUInt32Lit: "uint32",
        nkUInt64Lit: "uint64"]
      let lt = primitive(names[n[1].kind])
      if lt != nil: l = "cython.cast(" & pyAnn(lt) & ", " & l & ")"
    if op in ["+", "-", "*", "shl"]:
      # (both sides of one narrow type, or a literal and one; a shift's of
      # its left side's)
      let lit1 = n[1].kind in nkIntLit..nkUInt64Lit
      let lit2 = n[2].kind in nkIntLit..nkUInt64Lit
      let (nl, nr) = (narrowInt(lt), narrowInt(rt))
      let w = if op == "shl": nl
              elif lit1: nr
              elif lit2: nl
              elif nl != nil and nr != nil and nl.cName == nr.cName: nl
              else: nil
      if w != nil:
        # (C's `int`, of a narrower type's: Nim's is its own, which wraps)
        return ("cython.cast(" & pyAnn(w) & ", " & l & " " & pyOp & " " & r & ")",
          atomPrec)
    (l & " " & pyOp & " " & r, prec)
  of nkPrefix:
    let op = identText(n[0])
    case op
    of "not":
      t.checkCond(n[1])
      if isIntLike(t.typeOfExpr(n[1])):
        let w = narrowInt(t.typeOfExpr(n[1]))
        if w != nil: ("cython.cast(" & pyAnn(w) & ", ~" & t.exPrec(n[1], 11) & ")", atomPrec)
        else: ("~" & t.exPrec(n[1], 11), 11)
      else:
        ("not " & t.exPrec(n[1], 3), 3)
    of "-", "+":
      let w = if op == "-" and n[1].kind notin nkLiterals: narrowInt(t.typeOfExpr(n[1]))
              else: nil
      if w != nil: ("cython.cast(" & pyAnn(w) & ", -" & t.exPrec(n[1], 11) & ")", atomPrec)
      else: (op & t.exPrec(n[1], 11), 11)
    of "*", "**": (op & t.exPrec(n[1], atomPrec), atomPrec)
    of "&":
      if n[1].kind in {nkStrLit..nkTripleStrLit}: t.fstring(n, n[1].strVal)
      else:
        t.fail(n, "`&` needs a string literal (format string)")
        ("None", atomPrec)
    of "$":
      let ty = t.typeOfExpr(n[1])
      if isCChar(ty): return (t.strPart(n[1]), atomPrec)
      if isCSeq(ty): return (t.seqHelper(ty, "str") & "(" & t.ex(n[1]) & ")", atomPrec)
      if isFlagSet(ty): return (t.setText(ty, t.ex(n[1])), atomPrec)
      let et = t.enumText(ty, t.ex(n[1]))
      if et.len > 0: (et, atomPrec)
      else: ("str(" & t.ex(n[1]) & ")", atomPrec)
    of "@":
      let st = t.atSeqType(n, expected)
      if st != nil:
        if n[1].kind == nkBracket:
          if n[1].len == 0: return (t.seqHelper(st, "new") & "(0)", atomPrec)
          let items = n[1].sons.mapIt(t.ex(it, st.elem))
          return (t.seqHelper(st, "of") & "((" & items.join(", ") &
            (if items.len == 1: ",))" else: "))"), atomPrec)
        return (t.seqHelper(st, "of") & "(" & t.ex(n[1]) & ")", atomPrec)
      if n[1].kind == nkBracket: t.expr(n[1])
      else: ("list(" & t.ex(n[1]) & ")", atomPrec)
    else:
      t.fail(n, "unsupported prefix operator: " & op)
      ("None", atomPrec)
  of nkIfExpr, nkIfStmt:
    # Python's conditional expression is right-associative, so an
    # if/elif/else chain needs no inner parentheses.
    if n.kind == nkIfStmt and n[^1].kind notin {nkElse, nkElseExpr}:
      t.fail(n, "an if expression needs an else branch")
      return ("None", atomPrec)
    var parts: seq[string]
    for br in n:
      if br.kind in {nkElifExpr, nkElifBranch}:
        t.checkCond(br[0])
        parts.add t.exPrec(unwrap(br[1]), 1, expected) & " if " & t.exPrec(br[0], 1)
      else:
        parts.add t.exPrec(unwrap(br[0]), 0, expected)
    (parts.join(" else "), 0)
  of nkPtrTy: (t.typeExpr(n), atomPrec)
  of nkExprEqExpr: (identText(n[0]) & "=" & t.ex(n[1]), atomPrec)
  of nkHiddenStdConv, nkHiddenSubConv, nkConv: t.expr(n[1])
  else:
    t.fail(n, "unsupported expression: " & $n.kind)
    ("None", atomPrec)

let ucs4Type = CyType(kind: tkPrim, cName: "Py_UCS4", pyName: "cython.Py_UCS4", isInt: true)
  ## a str's character, as Cython reads it

proc stdProc(t: var Translator; fname: string; args: seq[PNode]): string =
  ## The proc of Nim's library, normalized, that `fname(args)` calls: one
  ## of `stdProcs`, of a module this one imports and of no name of its own
  ## (nor a method of the first argument's class); else "".
  let k = norm(fname)
  if k notin t.stdNames or t.lookup(fname) != nil or k in t.pyValues or
      args.len == 0 or args[0].kind == nkExprEqExpr:
    return ""
  # (how many arguments it takes, with a `cmp`; an `order` may be named)
  let counts = case k
               of "sorted", "sort", "issorted": 1 .. 3
               of "lowerbound", "upperbound", "binarysearch": 2 .. 3
               of "arctan2", "hypot", "pow": 2 .. 2
               of "round": 1 .. 2
               else: 1 .. 1
  if args.len notin counts: return ""
  for i in 1 ..< args.len:
    if args[i].kind == nkExprEqExpr and not (counts.a == 1 and
        norm(identText(args[i][0])) in ["order", "cmp"]):
      return ""
  let ty = t.typeOfExpr(args[0])
  if k in mathFuncs:
    # (of C floats: C's; std/math's of anything else is no `<math.h>` one)
    let a = stripConst(ty)
    if a == nil or not a.isFloat: return ""
    if args.len == 2 and k != "round":
      let b = stripConst(t.typeOfExpr(args[1]))
      if b == nil or not (b.isFloat or b.isInt) or args[1].kind == nkExprEqExpr:
        return ""
    return k
  if k notin ["toupperascii", "tolowerascii"] and ty != nil and ty.kind != tkPy:
    return ""   # (std/algorithm's of an `openArray`, which Python has not)
  let ti = t.typeInfoOf(ty)
  if ti != nil and t.memberOf(ti, fname) != nil: return ""
  k

proc isChar(t: var Translator; n: PNode): bool =
  ## Whether `n` is a character, Nim's `char`, rather than a str: a literal,
  ## a C integer, an item of a str, or a loop variable over one.
  case n.kind
  of nkCharLit: return true
  of nkPar: return n.len == 1 and t.isChar(n[0])
  of nkIdent, nkAccQuoted:
    let s = t.lookup(identText(n))
    if s != nil and s.strChar: return true
  of nkBracketExpr:
    if n.len == 2 and isPyKind(t.typeOfExpr(n[0]), "str") and
        not (n[1].kind == nkInfix and identText(n[1][0]) in
             ["..", "..<", "..^", "..<^"]):
      return true
  else: discard
  let ty = stripConst(t.typeOfExpr(n))
  ty != nil and ty.kind in {tkPrim, tkNamed} and ty.isInt

proc stdType(t: var Translator; k: string; args: seq[PNode]): CyType =
  ## What the proc `k` of Nim's library gives of `args` (see `stdProc`).
  case k
  of "toupperascii", "tolowerascii":
    if t.isChar(args[0]): ucs4Type else: strType
  of "sorted", "reversed": listType
  of "issorted": boolType
  of "lowerbound", "upperbound", "binarysearch": intType
  else:
    if k in mathFuncs: stripConst(t.typeOfExpr(args[0])) else: nil

proc isOrder(o: PNode): bool =
  ## Whether `o`, an argument of std/algorithm's, is an `order`.
  var o = o
  if o.kind == nkExprEqExpr: return norm(identText(o[0])) == "order"
  if o.kind == nkDotExpr and o[0].kind == nkIdent and identText(o[0]) == "SortOrder":
    return true
  o.kind == nkIdent and norm(identText(o)) in [norm("Ascending"), norm("Descending")]

proc cmpArg(args: seq[PNode]; at: int): PNode =
  ## The `cmp` of std/algorithm's call, from its argument `at`; else nil.
  for i in at ..< args.len:
    if args[i].kind == nkExprEqExpr:
      if norm(identText(args[i][0])) == "cmp": return args[i][1]
    elif not isOrder(args[i]): return args[i]
  nil

proc descending(t: var Translator; args: seq[PNode]): bool =
  ## Whether the `order` of std/algorithm's call is `Descending`: written
  ## out, as `Ascending` or `Descending` (the default `Ascending`).
  var o: PNode = nil
  for i in 1 ..< args.len:
    if isOrder(args[i]): o = args[i]
  if o == nil: return false
  if o.kind == nkExprEqExpr: o = o[1]
  if o.kind == nkDotExpr and identText(o[0]) == "SortOrder": o = o[1]
  if norm(identText(o)) == norm("Descending"): true
  elif norm(identText(o)) == norm("Ascending"): false
  else:
    t.fail(o, "an `order` of std/algorithm other than `Ascending` or " &
      "`Descending`, written out, is not done yet")
    false

proc stdHelper(t: var Translator; name, code: string) =
  ## The module-level function `name` of the translation, once.
  if name notin t.helpers: t.helpers[name] = code

proc cmpHelper(t: var Translator; ann, key: string): string =
  ## The function of Nim's `cmp` of two `ann`s, once.
  result = "_ntc_cmp" & key
  t.stdHelper(result, "@cython.cfunc\n" &
    (if ann == "object": "@cython.exceptval(-2)\n"
     else: "@cython.inline\n@cython.exceptval(check=False)\n") &
    "def " & result & "(a: " & ann & ", b: " & ann & ") -> cython.int:\n" &
    "    if a == b:\n        return 0\n" &
    "    return -1 if a < b else 1")

proc nimCmp(t: var Translator; a, b: PNode): string =
  ## Nim's `cmp(a, b)`: 0 where `a == b`, else -1 where `a < b`, else 1 (a
  ## NaN's 1). Of C numbers, C's; else Python's operators.
  let (ta, tb) = (stripConst(t.typeOfExpr(a)), stripConst(t.typeOfExpr(b)))
  var ann, key: string
  if isIntLike(ta) and isIntLike(tb):
    ann = if pyAnn(ta) == pyAnn(tb): pyAnn(ta) else: "cython.longlong"
    key = "_" & ann.multiReplace(("cython.", ""), (".", "_"))
  elif ta != nil and tb != nil and (ta.isFloat or isIntLike(ta)) and
      (tb.isFloat or isIntLike(tb)) and ta.kind in {tkPrim, tkNamed} and
      tb.kind in {tkPrim, tkNamed}:
    (ann, key) = ("cython.double", "_double")
  else:
    (ann, key) = ("object", "")
  t.cmpHelper(ann, key) & "(" & t.ex(a) & ", " & t.ex(b) & ")"

proc systemCmp(t: var Translator; c: PNode): bool =
  ## Whether `c` names Nim's own `cmp`, not one of the module's.
  c.kind in {nkIdent, nkAccQuoted} and norm(identText(c)) == "cmp" and
    t.lookup("cmp") == nil and t.globals.getOrDefault("cmp") == nil

proc cmpFunc(t: var Translator; c: PNode): string =
  ## A `cmp` of std/algorithm's, as a Python function: a lambda's own, and
  ## a proc of the module (a C function to Cython) called by one.
  if t.systemCmp(c):
    return "lambda x, y: " & t.cmpHelper("object", "") & "(x, y)"
  if c.kind in {nkIdent, nkAccQuoted, nkDotExpr}:
    return "lambda x, y: " & t.exPrec(c, atomPrec) & "(x, y)"
  t.exPrec(c, atomPrec)

proc cmpKey(t: var Translator; c: PNode): string =
  ## A `cmp` of std/algorithm's as the `key` of Python's sort.
  t.stdHelper("_ntc_cmpKey", "@cython.cfunc\n" &
    "def _ntc_cmpKey(cmp: object) -> object:\n" &
    "    from functools import cmp_to_key\n" &
    "    return cmp_to_key(cmp)")
  "_ntc_cmpKey(" & t.cmpFunc(c) & ")"

proc mathCall(t: var Translator; k: string; args: seq[PNode]): (string, int) =
  ## std/math's `k` of C floats: `<math.h>`'s, cimported from `libc.math`
  ## under a name of its own (Python's `round`, `pow` stay Python's), of
  ## `float`s for a `float32`, as Nim's overloads are.
  let ty = stripConst(t.typeOfExpr(args[0]))
  let f = if ty.cName == "float": "f" else: ""
  proc fn(t: var Translator; c: string): string =
    t.floatsUsed.incl c
    "_ntc_" & c
  if k == "round" and args.len == 2:
    # (Nim's: `round(x * 10^p) / 10^p`, of T)
    let p = args[1]
    let lit = p.kind in {nkIntLit..nkInt64Lit}
    if not lit and p.kind notin {nkIdent, nkSym}:
      t.fail(p, "`round`'s places must be a literal or a variable")
    var m = if lit: $pow(10.0, float(p.intVal))
            else: t.fn("pow" & f) & "(10.0, " & t.ex(p) & ")"
    if f.len > 0: m = "cython.cast(cython.float, " & m & ")"
    return ("cython.cdiv(" & t.fn("round" & f) & "(" & t.exPrec(args[0], 10, ty) &
      " * " & m & "), " & m & ")", atomPrec)
  var parts: seq[string]
  for a in args: parts.add t.ex(a, ty)
  (t.fn(mathFuncs[k] & f) & "(" & parts.join(", ") & ")", atomPrec)

proc stdCall(t: var Translator; k: string; args: seq[PNode]): (string, int) =
  ## The call of the proc `k` of Nim's library (see `stdProc`), in Python.
  if k in mathFuncs: return t.mathCall(k, args)
  let arg = args[0]
  case k
  of "toupperascii", "tolowerascii":
    # Only the ASCII letters change, as Nim's do of a string's UTF-8 bytes:
    # a str's are a `bytes`'s, whose `upper` and `lower` are ASCII's.
    let upper = k == "toupperascii"
    if t.isChar(arg):
      let name = if upper: "_ntc_toUpperAscii" else: "_ntc_toLowerAscii"
      if name notin t.helpers:
        t.helpers[name] = "@cython.cfunc\n@cython.inline\n@cython.nogil\n" &
          "@cython.exceptval(check=False)\n" &
          "def " & name & "(c: cython.Py_UCS4) -> cython.Py_UCS4:\n" &
          "    u: cython.uint = c   # (a Py_UCS4's arithmetic is Python's)\n" &
          "    return cython.cast(cython.Py_UCS4, u ^ 32 if u - " &
          (if upper: "97" else: "65") & " < 26 else u)"
      return (name & "(" & t.ex(arg) & ")", atomPrec)
    return (t.exPrec(arg, atomPrec) & ".encode(\"utf-8\", \"surrogatepass\")." &
      (if upper: "upper" else: "lower") &
      "().decode(\"utf-8\", \"surrogatepass\")", atomPrec)
  # std/algorithm's of a Python object, as Python has them (see
  # cyalgorithm.nim, which nimc follows)
  of "sorted":
    let rev = if t.descending(args): ", reverse=True" else: ""
    let c = cmpArg(args, 1)
    if c != nil:
      return ("sorted(" & t.ex(arg) & ", key=" & t.cmpKey(c) & rev & ")", atomPrec)
    return ("sorted(" & t.ex(arg) & rev & ")", atomPrec)
  of "reversed":
    if isPyKind(t.typeOfExpr(arg), "list"):
      return (t.exPrec(arg, atomPrec) & "[::-1]", atomPrec)
    return ("list(reversed(" & t.ex(arg) & "))", atomPrec)
  of "sort":
    if copyKind(t.typeOfExpr(arg)).len > 0:
      t.checkAssignable(arg)   # (as in Nim, a parameter's `seq` is not changed)
    var rev = if t.descending(args): "reverse=True" else: ""
    let c = cmpArg(args, 1)
    if c != nil: rev = "key=" & t.cmpKey(c) & (if rev.len > 0: ", " & rev else: "")
    return (t.exPrec(arg, atomPrec) & ".sort(" & rev & ")", atomPrec)
  of "reverse":
    if copyKind(t.typeOfExpr(arg)).len > 0: t.checkAssignable(arg)
    return (t.exPrec(arg, atomPrec) & ".reverse()", atomPrec)
  of "issorted":
    let c = cmpArg(args, 1)
    if c != nil:
      t.stdHelper("_ntc_isSortedCmp", "@cython.cfunc\n" &
        "def _ntc_isSortedCmp(a: object, cmp: object, descending: cython.bint) -> cython.bint:\n" &
        "    # (cmp of each item and the next not above 0, or below of Descending)\n" &
        "    i: cython.Py_ssize_t\n" &
        "    c: cython.Py_ssize_t\n" &
        "    for i in range(1, len(a)):\n" &
        "        c = cmp(a[i - 1], a[i])\n" &
        "        if c < 0 if descending else c > 0:\n" &
        "            return False\n" &
        "    return True")
      return ("_ntc_isSortedCmp(" & t.ex(arg) & ", " & t.cmpFunc(c) & ", " &
        (if t.descending(args): "True" else: "False") & ")", atomPrec)
    t.stdHelper("_ntc_isSorted", "@cython.cfunc\n" &
      "def _ntc_isSorted(a: object, descending: cython.bint) -> cython.bint:\n" &
      "    # (each item <= the next, or >= of Descending, as std/algorithm's)\n" &
      "    i: cython.Py_ssize_t\n" &
      "    for i in range(1, len(a)):\n" &
      "        if not (a[i - 1] >= a[i] if descending else a[i - 1] <= a[i]):\n" &
      "            return False\n" &
      "    return True")
    return ("_ntc_isSorted(" & t.ex(arg) & ", " &
      (if t.descending(args): "True" else: "False") & ")", atomPrec)
  of "lowerbound", "upperbound", "binarysearch":
    let c = cmpArg(args, 2)
    if c != nil:
      t.stdHelper("_ntc_boundCmp", "@cython.cfunc\n" &
        "def _ntc_boundCmp(a: object, key: object, cmp: object, upper: cython.bint) -> cython.Py_ssize_t:\n" &
        "    # (the first index whose item's cmp with key is not below 0, or\n" &
        "    # above 0 of upper)\n" &
        "    lo: cython.Py_ssize_t = 0\n" &
        "    hi: cython.Py_ssize_t = len(a)\n" &
        "    mid: cython.Py_ssize_t\n" &
        "    c: cython.Py_ssize_t\n" &
        "    while lo < hi:\n" &
        "        mid = lo + (hi - lo) // 2\n" &
        "        c = cmp(a[mid], key)\n" &
        "        if c <= 0 if upper else c < 0:\n" &
        "            lo = mid + 1\n" &
        "        else:\n" &
        "            hi = mid\n" &
        "    return lo")
      let f = t.cmpFunc(c)
      if k == "binarysearch":
        t.stdHelper("_ntc_binarySearchCmp", "@cython.cfunc\n" &
          "def _ntc_binarySearchCmp(a: object, key: object, cmp: object) -> cython.Py_ssize_t:\n" &
          "    # (the first index whose item's cmp with key is 0, or -1)\n" &
          "    i: cython.Py_ssize_t = _ntc_boundCmp(a, key, cmp, False)\n" &
          "    return i if i < len(a) and cmp(a[i], key) == 0 else -1")
        return ("_ntc_binarySearchCmp(" & t.ex(arg) & ", " & t.ex(args[1]) & ", " & f & ")",
          atomPrec)
      return ("_ntc_boundCmp(" & t.ex(arg) & ", " & t.ex(args[1]) & ", " & f & ", " &
        (if k == "upperbound": "True" else: "False") & ")", atomPrec)
    t.stdHelper("_ntc_bound", "@cython.cfunc\n" &
      "def _ntc_bound(a: object, key: object, upper: cython.bint) -> cython.Py_ssize_t:\n" &
      "    # (the first index whose item is not < key, or not <= key of upper,\n" &
      "    # as std/algorithm's lowerBound and upperBound)\n" &
      "    lo: cython.Py_ssize_t = 0\n" &
      "    hi: cython.Py_ssize_t = len(a)\n" &
      "    mid: cython.Py_ssize_t\n" &
      "    while lo < hi:\n" &
      "        mid = lo + (hi - lo) // 2\n" &
      "        if a[mid] <= key if upper else a[mid] < key:\n" &
      "            lo = mid + 1\n" &
      "        else:\n" &
      "            hi = mid\n" &
      "    return lo")
    if k == "binarysearch":
      t.stdHelper("_ntc_binarySearch", "@cython.cfunc\n" &
        "def _ntc_binarySearch(a: object, key: object) -> cython.Py_ssize_t:\n" &
        "    # (the first index whose item == key, or -1)\n" &
        "    i: cython.Py_ssize_t = _ntc_bound(a, key, False)\n" &
        "    return i if i < len(a) and a[i] == key else -1")
      return ("_ntc_binarySearch(" & t.ex(arg) & ", " & t.ex(args[1]) & ")", atomPrec)
    return ("_ntc_bound(" & t.ex(arg) & ", " & t.ex(args[1]) & ", " &
      (if k == "upperbound": "True" else: "False") & ")", atomPrec)
  else: return ("None", atomPrec)

proc fastCall(t: var Translator; n: PNode): string =
  ## A function of Python's library that C has the same of, called with its
  ## arguments by position (`os.fspath(x)`, `get_ident()` of `from
  ## py/threading import get_ident`, `bytearray(n)` of a C count): C's
  ## call, as Python's makes it. "" for any other.
  let callee = n[0]
  var path = ""
  if callee.kind == nkDotExpr and callee[0].kind in {nkIdent, nkAccQuoted} and
      t.lookup(identText(callee[0])) == nil and
      norm(identText(callee[0])) in t.pyPaths:
    path = t.pyPaths[norm(identText(callee[0]))] & "." & identText(callee[1])
  elif callee.kind in {nkIdent, nkAccQuoted} and t.lookup(identText(callee)) == nil:
    path = t.pyPaths.getOrDefault(norm(identText(callee)))
    if path.len == 0 and identText(callee) == "bytearray": path = "builtins.bytearray"
  if path.len == 0: return ""
  let args = n.sons[1..^1]
  if args.anyIt(it.kind in {nkExprEqExpr, nkExprColonExpr, nkPrefix} and
      (it.kind != nkPrefix or identText(it[0]) in ["*", "**"])):
    return ""
  case path
  of "os.fspath":
    if args.len == 1: return "_ntc_PyOS_FSPath(" & t.ex(args[0]) & ")"
  of "os.fsencode":
    if args.len == 1:
      t.helpers["_ntc_fsencode"] = "@cython.cfunc\n" &
        "def _ntc_fsencode(x: object) -> object:\n" &
        "    p: object = _ntc_PyOS_FSPath(x)\n" &
        "    if isinstance(p, str):\n" &
        "        return _ntc_PyUnicode_EncodeFSDefault(p)\n" &
        "    return p"
      return "_ntc_fsencode(" & t.ex(args[0]) & ")"
  of "threading.get_ident":
    if args.len == 0: return "_ntc_PyThread_get_thread_ident()"
  of "weakref.ref":
    if args.len in 1 .. 2:
      return "_ntc_PyWeakref_NewRef(" & t.ex(args[0]) & ", " &
        (if args.len == 2: t.ex(args[1]) else: "None") & ")"
  of "builtins.bytearray":
    # (of a C count, which no conversion changes: n zero bytes)
    if args.len == 1:
      let ty = stripConst(t.typeOfExpr(args[0]))
      if ty != nil and ty.isInt and not isCChar(ty) and ty.kind != tkPy:
        let (signed, _, hi) = intRange(ty)
        if signed and hi in 1 .. 8:
          t.helpers["_ntc_bytearray_n"] = "@cython.cfunc\n" &
            "def _ntc_bytearray_n(n: cython.Py_ssize_t) -> bytearray:\n" &
            "    if n < 0:\n" &
            "        raise ValueError(\"negative count\")\n" &
            "    r: bytearray = _ntc_PyByteArray_FromStringAndSize(cython.NULL, n)\n" &
            "    if n > 0:\n" &
            "        _ntc_memset(_ntc_PyByteArray_AsString(r), 0, n)\n" &
            "    return r"
          return "_ntc_bytearray_n(" & t.ex(args[0]) & ")"
  else: discard
  ""

proc callExpr(t: var Translator; n: PNode): (string, int) =
  let callee = n[0]
  let args = n.sons[1..^1]
  block:
    let sc = t.seqCall(n)
    if sc[0].len > 0: return sc
  block:
    let fast = t.fastCall(n)
    if fast.len > 0: return (fast, atomPrec)
  if args.len == 2 and t.systemCmp(callee) and
      args.allIt(it.kind notin {nkExprEqExpr, nkExprColonExpr}):
    return (t.nimCmp(args[0], args[1]), atomPrec)
  # Method-call syntax `a.f(args)`.
  if callee.kind == nkDotExpr:
    let recv = callee[0]
    let fname = identText(callee[1])
    let unqualified = t.moduleCtCall(n)
    if unqualified != nil: return (t.compileTimeCall(unqualified), atomPrec)
    if recv.kind == nkIdent and identText(recv) == "builtins" and
        "builtins" notin t.moduleAliases:
      # `builtins.id(x)`: the Python builtin, where `id(x)` would mean
      # `x.id` (Nim's call syntax) because a class has an `id` member
      return (safeName(fname) & "(" & t.argList(args) & ")", atomPrec)
    if recv.kind in {nkIdent, nkAccQuoted} and
        identText(recv) in t.moduleAliases:
      # An imported module's proc: its parameter types say where `nil` is
      # `cython.NULL`.
      var params: seq[CyType]
      if identText(recv) in t.modules and args.len == 1 and
          args[0].kind != nkExprEqExpr:
        # `lib.AVCodecID(x)`: a conversion to C's enum or typedef, which is
        # a cast (to Cython the type is nothing to call).
        let ti = t.modules[identText(recv)].types.getOrDefault(norm(fname))
        if ti != nil and ti.kind in {okEnum, okAlias}:
          return ("cython.cast(" & t.typeExpr(callee) & ", " & t.ex(args[0]) &
            ")", atomPrec)
      var target: Sym = nil
      if identText(recv) in t.modules:
        let g = t.modules[identText(recv)].globals.getOrDefault(norm(fname))
        if g != nil and g.kind == syProc:
          params = g.params
          target = g
      if target != nil and target.outs.len > 0:
        # (one with `var` parameters of Python types: see `outCall`)
        let given = t.cdefOrder(target, args)
        return t.outCall(n, target, given, identText(recv) & "." & fname & "(" &
          t.argList(given, params, target) & ")")
      return (identText(recv) & "." & fname & "(" &
        t.argList(args, params, target) &
        ")", atomPrec)
    block:
      let k = t.stdProc(fname, @[recv] & args)
      if k.len > 0: return t.stdCall(k, @[recv] & args)
    case norm(fname)
    of "len":
      if args.len == 0: return ("len(" & t.ex(recv) & ")", atomPrec)
    of "add":
      if isPyKind(t.typeOfExpr(recv), "list") and args.len == 1 and
          args[0].kind != nkExprEqExpr:
        # (a `seq` of a parameter or a `let` is not changed; a `PyList`,
        # a reference, may be)
        if copyKind(t.typeOfExpr(recv)).len > 0: t.checkAssignable(recv)
        return (t.exPrec(recv, atomPrec) & ".append(" &
          t.copied(args[0], t.ex(args[0])) & ")", atomPrec)
    of "contains":
      if args.len == 1: return (t.ex(args[0]) & " in " & t.exPrec(recv, 5), 4)
    of "isnil": return t.nilCompare(recv, false)
    of "topy":
      if args.len == 0: return t.expr(recv)
    else: discard
    let recvType = t.typeOfExpr(recv)
    if copyKind(recvType).len > 0:
      # Python's methods that change a list (or a bytearray) in place: as
      # in Nim, a value held by a parameter or a `let` is not changed.
      case norm(fname)
      of "append", "extend", "insert", "pop", "remove", "clear", "sort",
          "reverse":
        t.checkAssignable(recv)
        if norm(fname) in ["append", "insert"] and args.len > 0 and
            args[^1].kind != nkExprEqExpr:
          # the item stored is the list's own: `add`'s `sink T`
          let lead = if args.len > 1: t.argList(args[0..^2]) & ", " else: ""
          return (t.exPrec(recv, atomPrec) & "." & fname & "(" & lead &
            t.copied(args[^1], t.ex(args[^1])) & ")", atomPrec)
      else: discard
    let ti = t.typeInfoOf(recvType)
    let m = if ti != nil: t.memberOf(ti, fname) else: nil
    if (m == nil or m.kind != syMethod) and recvType != nil and
        recvType.kind != tkPy:
      let (prefix, g) = t.ufcsTarget(callee[1], recvType, fname)
      if g != nil:
        # UFCS: `x.f(y)` calls the module-level proc `f(x, y)`.
        let given = t.cdefOrder(g, @[recv] & args)
        let call = prefix & g.outName & "(" & t.argList(given, g.params, g) & ")"
        if g.outs.len > 0: return t.outCall(n, g, given, call)
        return (call, atomPrec)
    let call = if isClass(recvType): t.twinCall(m, recv, args) else: ""
    if call.len > 0:
      # Nim's static dispatch: the cdef function of the proc's body
      return (call, atomPrec)
    let name = if m != nil: m.outName else: safeName(fname)
    let params = if m != nil: m.params else: @[]
    return (t.exPrec(recv, atomPrec) & "." & name & "(" &
      t.argList(args, params, m) & ")", atomPrec)

  if callee.kind notin {nkIdent, nkAccQuoted}:
    if callee.kind in {nkPtrTy, nkBracketExpr} and args.len == 1:
      return ("cython.cast(" & t.typeExpr(callee) & ", " & t.ex(args[0]) &
        ")", atomPrec)
    return (t.exPrec(callee, atomPrec) & "(" & t.argList(args) & ")", atomPrec)

  let fname = identText(callee)
  if norm(fname) in t.ctProcs: return (t.compileTimeCall(n), atomPrec)
  if fname == "static" and args.len == 1 and t.lookup(fname) == nil:
    # (`static(e)`: its value, as Nim computes it when compiling)
    return (t.compileTimeCall(args[0]), atomPrec)
  if norm(fname) == "print" and t.lookup(fname) == nil and
      "print" notin t.pyValues:
    # (Python's own builtin, which a Nim file has only when it says so)
    t.fail(callee, "`print` is not declared: write `echo`, or import " &
      "Python's with `from py/builtins import print`")
  if norm(fname) in ["sorted", "reversed"] and t.lookup(fname) == nil and
      norm(fname) notin t.pyValues and norm(fname) notin t.stdNames:
    # (std/algorithm's, which a Nim file has only when it imports it, or
    # Python's builtin, only when it says so)
    t.fail(callee, "`" & fname & "` is not declared: import std/algorithm, or " &
      "Python's with `from py/builtins import " & fname & "`")
  block:
    let k = t.stdProc(fname, args)
    if k.len > 0: return t.stdCall(k, args)
  case norm(fname)
  of "bitand", "bitor", "bitxor":
    if args.len == 2:
      let (op, prec) =
        case norm(fname)
        of "bitand": ("&", 7)
        of "bitor": ("|", 5)
        else: ("^", 6)
      return (t.exPrec(args[0], prec) & " " & op & " " & t.exPrec(args[1], prec + 1),
        prec)
  of "bitnot":
    if args.len == 1: return ("~" & t.exPrec(args[0], 11), 11)
  of "ashr":
    # (an arithmetic shift: Python's `>>` of an integer, which keeps its sign)
    if args.len == 2: return (t.exPrec(args[0], 8) & " >> " & t.exPrec(args[1], 9), 8)
  of "pyor", "pyand":
    # Python's value-returning `or`/`and` (Nim's are bitwise on integers)
    if args.len >= 2:
      let (op, prec) = if norm(fname) == "pyor": ("or", 1) else: ("and", 2)
      var parts: seq[string]
      for a in args: parts.add t.exPrec(a, prec + 1)
      return (parts.join(" " & op & " "), prec)
  of "echo":
    # Literals side by side are one literal. When a literal then supplies
    # exactly one space at every gap, `print`'s own separator stands for it.
    var parts: seq[tuple[lit: bool, text: string]]
    for a in args:
      if a.kind == nkStrLit:
        if parts.len > 0 and parts[^1].lit: parts[^1].text.add a.strVal
        else: parts.add (true, a.strVal)
      else:
        let ty = t.typeOfExpr(a)   # (a bit set or a seq: as Nim writes it)
        let et = if isFlagSet(ty) or isCSeq(ty): "" else: t.enumText(ty, t.ex(a))
        parts.add (false, if isFlagSet(ty): t.setText(ty, t.ex(a))
                          elif isCSeq(ty): t.seqHelper(ty, "str") & "(" & t.ex(a) & ")"
                          elif et.len > 0: et
                          else: t.ex(a))
    var spaced: seq[string]
    var fits = parts.len > 1
    for i, p in parts:
      if not fits: break
      let first = i == 0
      let last = i == parts.high
      if not p.lit:
        # a value: the gap after it needs the next literal's leading space
        if not last and not parts[i + 1].lit: fits = false
        else: spaced.add p.text
      elif p.text == " ":
        if first or last: fits = false
      else:
        var text = p.text
        if not first:
          if text.startsWith(' '): text = text[1 .. ^1]
          else: fits = false
        if not last:
          if text.endsWith(' '): text = text[0 .. ^2]
          else: fits = false
        if text.len == 0: fits = false
        spaced.add strLit(text)
    if fits:
      return ("print(" & spaced.join(", ") & ")", atomPrec)
    var plain: seq[string]
    for p in parts: plain.add(if p.lit: strLit(p.text) else: p.text)
    let sep = if plain.len > 1: ", sep=\"\"" else: ""
    return ("print(" & plain.join(", ") & sep & ")", atomPrec)
  of "addr", "unsafeaddr":
    return ("cython.address(" & t.ex(args[0]) & ")", atomPrec)
  of "sizeof":
    let a = if t.looksLikeType(args[0]): t.typeExpr(args[0]) else: t.ex(args[0])
    return ("cython.sizeof(" & a & ")", atomPrec)
  of "len": return ("len(" & t.ex(args[0]) & ")", atomPrec)
  of "high", "low":
    if args.len == 1 and t.looksLikeType(args[0]):
      let limit = intLimit(t.resolveType(args[0]), norm(fname) == "high")
      if limit.len == 0:
        t.fail(n, "`" & fname & "` of a type needs a C integer type")
        return ("0", atomPrec)
      return (limit, atomPrec)
    if norm(fname) == "high": return ("len(" & t.ex(args[0]) & ") - 1", 9)
  of "card":
    let ty = if args.len == 1: t.typeOfExpr(args[0]) else: nil
    if isFlagSet(ty):
      # (a bit set's members: its bits that are set)
      # (C's count, not `bin(x).count("1")`'s str)
      t.stdHelper("_ntc_card", "@cython.cfunc\n@cython.inline\n" &
        "@cython.exceptval(check=False)\n" &
        "def _ntc_card(x: cython.ulonglong) -> cython.Py_ssize_t:\n" &
        "    c: cython.Py_ssize_t = 0\n" &
        "    while x:\n" &
        "        x &= x - 1\n" &
        "        c += 1\n" &
        "    return c")
      return ("_ntc_card(" & t.flagOperand(ty, args[0], 0) & ")", atomPrec)
  of "$":
    let ty = t.typeOfExpr(args[0])
    if isCChar(ty): return (t.strPart(args[0]), atomPrec)
    if isFlagSet(ty): return (t.setText(ty, t.ex(args[0])), atomPrec)
    let et = t.enumText(ty, t.ex(args[0]))
    if et.len > 0: return (et, atomPrec)
    return ("str(" & t.ex(args[0]) & ")", atomPrec)
  of "abs":
    # (of a C integer, C's: Cython's `abs` of a `Py_ssize_t` or an `int64_t`
    # is Python's, of an object; of `INT_MIN`, as Nim's with `-d:danger`)
    if args.len == 1:
      let ty = stripConst(t.typeOfExpr(args[0]))
      if ty != nil and ty.kind in {tkPrim, tkNamed} and ty.isInt and
          not isCChar(ty) and not isFlagSet(ty) and ty.cName.len > 0 and
          ty.cName notin ["int", "long", "long long"]:   # (C's own, to Cython)
        let ann = pyAnn(ty)
        var key = ""
        for c in ann: key.add(if c in IdentChars: c else: '_')
        let name = "_ntc_abs_" & key
        if name notin t.helpers:
          t.helpers[name] = "@cython.cfunc\n@cython.inline\n" &
            "@cython.exceptval(check=False)\n" &
            "def " & name & "(x: " & ann & ") -> " & ann & ":\n" &
            "    return x if x >= 0 else -x"
        return (name & "(" & t.ex(args[0]) & ")", atomPrec)
  of "ord":
    # (Nim's: an enum's or an integer's value, not Python's `ord` of a
    # one-character str)
    if args.len == 1:
      let ty = stripConst(t.typeOfExpr(args[0]))
      let ti = t.typeInfoOf(ty)
      if ty != nil and ty.kind != tkPy and (ty.isInt or ty == boolType or
          ti != nil and ti.kind == okEnum):
        let v = if isCChar(ty): "cython.cast(cython.uchar, " & t.ex(args[0]) & ")"
                else: t.ex(args[0])   # (a char's is 0 .. 255, as Nim's)
        return ("cython.cast(cython.Py_ssize_t, " & v & ")", atomPrec)
  of "isnil": return t.nilCompare(args[0], false)
  of "newexception":
    let rest = if args.len > 1: t.argList(args[1..^1]) else: ""
    return (t.ex(args[0]) & "(" & rest & ")", atomPrec)
  of "contains": return (t.ex(args[1]) & " in " & t.exPrec(args[0], 5), 4)
  of "chr":
    # (Nim's: a `char`, which Python sees as an int, not a str)
    return ("cython.cast(cython.uchar, " & t.ex(args[0]) & ")", atomPrec)
  of "topy":
    if args.len == 1: return t.expr(args[0])
  of "inc", "dec":
    t.fail(n, fname & " is a statement, not an expression")
    return ("None", atomPrec)
  else: discard

  var s = t.lookupProc(fname, if args.len > 0: t.typeOfExpr(args[0]) else: nil)
  var prefix = ""
  if s != nil and args.len > 0 and t.misfits(s, t.typeOfExpr(args[0])):
    s = nil   # another module's `f` may take this argument (below)
  if s == nil and args.len > 0:
    let ty = t.typeOfExpr(args[0])
    let ti = t.typeInfoOf(ty)
    if ti == nil or t.memberOf(ti, fname) == nil:
      # `f(x)`: a proc of an imported module whose first parameter takes x
      (prefix, s) = t.ufcsTarget(callee, ty, fname)
  if s != nil and s.kind in {syProc, syMethod}:
    let call = if args.len > 0 and isClass(t.typeOfExpr(args[0])):
                 t.twinCall(s, args[0], args[1..^1]) else: ""
    if call.len > 0: return (call, atomPrec)
    if s.kind == syMethod and args.len > 0:
      return (t.exPrec(args[0], atomPrec) & "." & s.outName & "(" &
        t.argList(args[1..^1], s.params, s) & ")", atomPrec)
    let given = t.cdefOrder(s, args)
    let code = prefix & s.outName & "(" & t.argList(given, s.params, s) & ")"
    if s.outs.len > 0: return t.outCall(n, s, given, code)
    return (code, atomPrec)
  if s == nil and args.len > 0:
    # `f(x)` is `x.f()` when `x` is of a known class with a method `f`
    let ti = t.typeInfoOf(t.typeOfExpr(args[0]))
    let m = if ti != nil: t.memberOf(ti, fname) else: nil
    let call = t.twinCall(m, args[0], args[1..^1])
    if call.len > 0: return (call, atomPrec)
    if m != nil and m.kind == syMethod:
      return (t.exPrec(args[0], atomPrec) & "." & m.outName & "(" &
        t.argList(args[1..^1], m.params, m) & ")", atomPrec)

  if t.looksLikeType(callee):
    let ty = t.resolveType(callee)
    if ty.kind == tkClass and args.len == 1 and args[0].kind != nkExprEqExpr:
      # `B(a)`, `a` of a class `B` derives from (or one that derives from
      # `B`): Nim's conversion, the object itself, checked where it goes
      # down (nil passes); not the class's call
      let at = stripConst(t.typeOfExpr(args[0]))
      if at != nil and at.kind == tkClass:
        let (a, b) = (t.typeInfoOf(at), t.typeInfoOf(ty))
        if a != nil and b != nil and t.isSubclass(a.name, b.name):
          return t.expr(args[0])
        if a != nil and b != nil and t.isSubclass(b.name, a.name):
          let name = "_ntc_as_" & ty.pyName.replace(".", "_")
          if name notin t.helpers:
            t.helpers[name] = "@cython.cfunc\n@cython.inline\n" &
              "def " & name & "(x: object) -> " & ty.pyName & ":\n" &
              "    return None if x is None else cython.cast(" & ty.pyName &
              ", x, typecheck=True)"
          return (name & "(" & t.ex(args[0]) & ")", atomPrec)
    if args.len == 0 or ty.kind in {tkPy, tkClass}:
      # a class's `=init` says which of its parameters are `sink`
      let ti = if ty.kind == tkClass: t.typeInfoOf(ty) else: nil
      let init = if ti != nil: t.memberOf(ti, "__init__") else: nil
      return (ty.pyName & "(" & t.argList(args,
        if init != nil: init.params else: @[], init) & ")", atomPrec)
    if ty.kind in {tkPrim, tkNamed, tkPtr, tkConst} and args.len == 1:
      if not isCChar(ty) and (isIntLike(ty) or stripConst(ty).isFloat) and
          stripConst(ty).cName notin ["unsigned char", "uint8_t"] and
          isCChar(t.typeOfExpr(args[0])):
        # (Nim's `char` is 0 .. 255, where C's may be signed)
        return ("cython.cast(" & pyAnn(ty) & ", cython.cast(cython.uchar, " &
          t.ex(args[0]) & "))", atomPrec)
      return ("cython.cast(" & pyAnn(ty) & ", " & t.ex(args[0]) & ")", atomPrec)
    return (pyAnn(ty) & "(" & t.argList(args) & ")", atomPrec)

  (t.nameRef(callee) & "(" & t.argList(args) & ")", atomPrec)

# ---------------------------------------------------------------------------
# statements

proc stmt(t: var Translator; n: PNode; ind: int)
proc emitProc(t: var Translator; info: ProcInfo; ind: int)
proc forStmt(t: var Translator; n: PNode; ind: int)
proc stmtBlock(t: var Translator; n: PNode; ind: int)
proc declareLocalUntypedName(t: var Translator; name: string): string

proc emit(t: var Translator; ind: int; line: string) =
  t.lines.add repeat("    ", ind) & line

proc stmtBlock(t: var Translator; n: PNode; ind: int) =
  let before = t.lines.len
  t.pushScope()
  t.stmt(n, ind)
  t.popScope()
  if t.lines.len == before: t.emit(ind, "pass")

proc isExprNode(n: PNode): bool =
  n.kind in {nkIdent, nkAccQuoted, nkCharLit..nkTripleStrLit, nkNilLit, nkCallStrLit,
    nkPar, nkTupleConstr, nkBracket, nkCurly, nkTableConstr, nkDotExpr,
    nkBracketExpr, nkCast, nkObjConstr, nkCall, nkCommand, nkIfExpr,
    nkPrefix} or (n.kind == nkInfix and identText(n[0]) notin augOps)

proc lastStmt(n: PNode): PNode =
  result = n
  while result.kind == nkStmtList and result.len > 0:
    result = result[^1]

proc spellable(t: Translator; ty: CyType): bool =
  ## Whether every type named in `ty` can be written in this module (types
  ## inferred through imported modules may be spelled differently here).
  if ty == nil: return false
  case ty.kind
  of tkPtr, tkConst, tkArray, tkMemView: t.spellable(ty.base)
  of tkNamed, tkClass:
    let name = ty.cName
    '.' in name or norm(name) in t.types or norm(name) in t.qualified or
      libcType(name) != nil
  of tkFunc: false
  else: true

proc isPySequence(ty: CyType): bool =
  ## A Python sequence, which `pairs` enumerates.
  for name in ["list", "tuple", "str", "bytes", "bytearray"]:
    if isPyKind(ty, name): return true

proc isFieldOf(t: var Translator; obj: PNode; name: string): bool =
  ## `obj.name` is a field of `obj`'s class, not a call of a proc `name`.
  let ty = t.typeOfExpr(obj)
  let ti = if isClass(ty): t.typeInfoOf(ty) else: nil
  let m = if ti != nil: t.memberOf(ti, name) else: nil
  m != nil and m.kind == syField

proc itemOfList(t: var Translator; n: PNode): CyType =
  ## `xs[i]` of a `PyListOf[T]` of a list type: that type, said of it here
  ## only (an item is otherwise untyped), else nil.
  if n.kind != nkBracketExpr or n.len != 2: return nil
  let st = stripConst(t.typeOfExpr(n[0]))
  if isPyKind(st, "list") and st.elem != nil and
      (isPyKind(stripConst(st.elem), "list") or
       stripConst(st.elem).pyName == "bytearray"):
    return st.elem

proc pathTo(root, target: PNode; path: var seq[PNode]): bool =
  ## The nodes from `root` down to `target` (itself, not an equal one).
  path.add root
  if root == target: return true
  for i in 0 ..< root.safeLen:
    if pathTo(root[i], target, path): return true
  discard path.pop()

proc reads(n: PNode; k: string): bool =
  ## Whether `n` names the variable `k` (normalized) anywhere, not counting
  ## a field's name (`x.k`, `T(k: v)`) or a keyword argument's (`f(k = v)`).
  case n.kind
  of nkIdent, nkAccQuoted: norm(identText(n)) == k
  of nkCharLit..nkTripleStrLit, nkEmpty, nkNilLit: false
  of nkDotExpr: reads(n[0], k)
  of nkExprColonExpr, nkExprEqExpr: n.len == 2 and reads(n[1], k)
  else:
    for i in 0 ..< n.safeLen:
      if reads(n[i], k): return true
    false

proc declares(n: PNode; k: string): bool =
  ## Whether `n` declares a variable `k`: a `var`/`let` or a loop's.
  case n.kind
  of nkIdentDefs, nkVarTuple:
    for i in 0 ..< n.len - 2:
      let d = nameDef(n[i])
      if norm(d.name) == k: return true
    false
  of nkForStmt:
    for i in 0 ..< n.len - 2:
      if n[i].kind in {nkIdent, nkAccQuoted} and norm(identText(n[i])) == k:
        return true
    declares(n[^1], k)
  of nkCharLit..nkTripleStrLit, nkEmpty, nkNilLit, nkIdent, nkAccQuoted: false
  else:
    for i in 0 ..< n.safeLen:
      if declares(n[i], k): return true
    false

proc ownedSym(t: Translator; n: PNode): Sym =
  ## The variable `n` names when the proc owns its value: a local (not a
  ## loop's variable, which is an item of what it loops over) or a `sink`
  ## parameter. Else nil.
  if n.kind notin {nkIdent, nkAccQuoted} or not t.fn.active: return nil
  let k = norm(identText(n))
  for i in countdown(t.scopes.high, max(t.fn.paramDepth - 1, 0)):
    if k in t.scopes[i]:
      let s = t.scopes[i][k]
      if s.cursor: return nil   # (borrowed: what it reads is another's)
      if s.kind == syVar and s.immutable != "a loop variable" or
          s.kind == syParam and s.sink:
        return s
      return nil
  nil

proc lastRead(t: var Translator; n: PNode; s: Sym): bool =
  ## Whether `n`, a read of the variable `s` the proc owns, is its last: as
  ## in Nim, where a value is not read again it is moved, not copied. Not
  ## so in a loop that the variable outlives, nor of a variable a closure
  ## or a `defer` reads.
  let body = t.fn.body
  if body == nil: return false
  var path: seq[PNode]
  if not pathTo(body, n, path): return false
  let k = norm(identText(n))
  proc captured(n: PNode; k: string): bool =
    if n.kind in {nkLambda, nkDo, nkProcDef, nkFuncDef, nkIteratorDef,
        nkMethodDef, nkConverterDef, nkDefer}:
      return reads(n, k)
    for i in 0 ..< n.safeLen:
      if captured(n[i], k): return true
  if captured(body, k): return false
  for i in countdown(path.high - 1, 0):
    if path[i].kind in {nkWhileStmt, nkForStmt}:
      if s.kind == syParam or not declares(path[i][^1], k): return false
      break
  # `var a = a` in the body itself: what follows reads the new `a`
  if path.len == 4 and body.kind == nkStmtList and
      path[1].kind in {nkVarSection, nkLetSection} and
      path[2].kind == nkIdentDefs and path[2][^1] == n and declares(path[2], k):
    return true
  # read again after `n`, in the order of the source
  var seen = false
  proc later(x: PNode): bool =
    if x == n:
      seen = true
      return false
    case x.kind
    of nkIdent, nkAccQuoted: return seen and norm(identText(x)) == k
    of nkCharLit..nkTripleStrLit, nkEmpty, nkNilLit: return false
    of nkDotExpr: return later(x[0])
    of nkExprColonExpr, nkExprEqExpr:
      return x.len == 2 and later(x[1])
    else:
      for i in 0 ..< x.safeLen:
        if later(x[i]): return true
  not later(body)

proc fresh(t: var Translator; n: PNode): bool =
  ## Whether `n` makes a value nothing else holds, or reads only literals
  ## and variables: evaluating it cannot reach another value.
  case n.kind
  of nkCharLit..nkTripleStrLit, nkNilLit, nkIdent, nkAccQuoted: true
  of nkBracket, nkCurly, nkTableConstr, nkPar, nkTupleConstr, nkExprColonExpr:
    for it in n:
      if not t.fresh(it): return false
    true
  of nkCall:
    n.len == 1 and t.looksLikeType(n[0])   # `PyList()`
  of nkPrefix:
    identText(n[0]) == "@" and t.fresh(n[1])
  else: false

proc onlyRead(t: var Translator; name: string; decl: PNode): bool =
  ## Whether the proc's body only reads the list `name` declares (at
  ## `decl`): its `len`, a loop over it, `in` and `==` of it, an item read,
  ## `echo` and `$` of it. Not so where it is changed, given back, stored,
  ## passed on or read by a closure, which a copy keeps from what it was
  ## made of.
  let body = t.fn.body
  if body == nil: return false
  let k = norm(name)
  const looks = ["len", "high", "low", "echo", "$", "items", "pairs", "contains"]
  const ops = ["in", "notin", "==", "!=", "<", "<=", ">", ">="]
  proc readsHere(x, p, g: PNode): bool =
    ## (`x`, the name or an item of it, read where `p` holds it, in `g`)
    case p.kind
    of nkCall, nkCommand:
      p.len >= 2 and p[0] != x and p[0].kind in {nkIdent, nkAccQuoted} and
        norm(identText(p[0])) in looks.mapIt(norm(it))
    of nkPrefix: identText(p[0]) == "$"
    of nkInfix: identText(p[0]) in ops
    of nkDotExpr:
      p[0] == x and norm(identText(p[1])) in ["len", "high", "low"].mapIt(norm(it)) and
        not (g != nil and g.kind in nkCallKinds and g[0] == p and g.len > 1)
    of nkForStmt: p[^2] == x
    of nkIfStmt, nkElifBranch, nkWhileStmt: p[0] == x
    else: false
  var ok = true
  var given: seq[PNode]
  proc walk(n, parent, grand: PNode; inProc: bool) =
    if not ok: return
    case n.kind
    of nkIdent, nkAccQuoted:
      if norm(identText(n)) != k or parent == decl: return
      if inProc or parent == nil: ok = false; return
      if parent.kind == nkBracketExpr and parent[0] == n:
        # an item, read: as a value, never a place
        if grand == nil or not (grand.kind in {nkInfix, nkPrefix, nkPar} and
            (grand.kind != nkInfix or not identText(grand[0]).endsWith("=") or
             identText(grand[0]) in ops) or
            grand.kind == nkAsgn and grand[1] == parent or
            grand.kind == nkIdentDefs and grand[^1] == parent or
            readsHere(parent, grand, nil) and grand.kind != nkDotExpr):
          ok = false
        return
      if parent.kind == nkIdentDefs and parent.len == 3 and parent[^1] == n and
          parent[0].kind in {nkIdent, nkAccQuoted}:
        # (given to another that only reads it: `var zs = ys`)
        given.add parent
        return
      if not readsHere(n, parent, grand): ok = false
    of nkCharLit..nkTripleStrLit, nkEmpty, nkNilLit, nkCommentStmt: discard
    else:
      let nested = inProc or n.kind in {nkLambda, nkDo, nkProcDef, nkFuncDef,
        nkIteratorDef, nkMethodDef, nkConverterDef, nkDefer}
      for i in 0 ..< n.safeLen: walk(n[i], n, parent, nested)
  walk(body, nil, nil, false)
  for d in given:
    if ok and not t.onlyRead(identText(d[0]), d): ok = false
  ok

proc sharedList(t: var Translator; value, decl: PNode; name: string): bool =
  ## `let ys = xs` (or `var`) of a list that `xs`, a parameter or a `let`,
  ## holds and nothing changes: `ys` may share it while only read (see
  ## `onlyRead`), where Nim's copy could never be seen.
  if value.kind notin {nkIdent, nkAccQuoted} or not t.fn.active: return false
  let s = t.lookup(identText(value))
  if s == nil or not (s.kind == syParam and not s.sink or
      s.kind == syVar and s.immutable == "a `let`"):
    return false
  t.onlyRead(name, decl)

proc replacedNext(t: var Translator; value: PNode): bool =
  ## `let b = self.xs` with `self.xs = []` next: the location is given
  ## another value before anything can read it, so a copy is never seen.
  ## (Nim would copy it; `move` says so.)
  let body = t.fn.body
  if body == nil: return false
  var path: seq[PNode]
  if not pathTo(body, value, path) or path.len < 3: return false
  var stmt, list: PNode
  if path[^2].kind == nkIdentDefs and path[^2][^1] == value and
      path.len >= 4 and path[^3].kind in {nkVarSection, nkLetSection}:
    stmt = path[^3]
    list = path[^4]
  elif path[^2].kind == nkAsgn and path[^2][1] == value:
    stmt = path[^2]
    list = path[^3]
  else: return false
  if list.kind != nkStmtList: return false
  var i = 0
  while i < list.len and list[i] != stmt: inc i
  inc i
  while i < list.len and list[i].kind == nkCommentStmt: inc i
  if i >= list.len: return false
  let next = list[i]
  next.kind == nkAsgn and renderTree(next[0]) == renderTree(value) and
    t.fresh(next[1])

proc lentCall(t: var Translator; n: PNode): Sym =
  ## The proc a call (or a property's `x.p`) names when it returns `lent`.
  if n.kind in nkCallKinds and n.len > 0:
    let s = t.calleeSym(n)
    if s != nil and s.lentRet: return s
  elif n.kind == nkDotExpr and not t.isFieldOf(n[0], identText(n[1])):
    let s = t.calleeSym(newTree(nkCall, n))
    if s != nil and s.lentRet: return s
  nil

proc lentSource(n: PNode): PNode =
  ## What a `lent` call borrows from: its first argument.
  if n.kind == nkDotExpr: n[0]
  elif n[0].kind == nkDotExpr: n[0][0]
  elif n.len > 1: n[1]
  else: nil

proc copied(t: var Translator; value: PNode; rhs: string;
            dest: CyType = nil): string =
  ## `rhs`, the translation of `value`, as a value of its own. Nim's `seq`
  ## is a value, which `var b = a` and `b = a` copy, where Python would
  ## share one list: so a `list` or `bytearray` read from a variable, a
  ## field, an item or a `lent` call is copied, unless Nim would move it:
  ## the proc's own variable, read for the last time. A new one (a literal,
  ## a call's) is not copied, nor one stored as a `PyObject` (`dest`), a
  ## reference.
  if dest != nil and copyKind(dest).len == 0: return rhs
  var ty = stripConst(t.typeOfExpr(value))
  if ty == nil: ty = stripConst(t.itemOfList(value))
  if ty == nil and (var v = value; (while v.kind in {nkPar, nkStmtListExpr} and v.len == 1: v = v[0]);
      v.kind in {nkIfExpr, nkIfStmt, nkCaseStmt}):
    ty = stripConst(dest)   # (of branches: the type they are stored as)
  if ty == nil or ty.orNone: return rhs
  let kind = copyKind(ty)
  if kind.len == 0: return rhs
  var located = false
  case value.kind
  of nkIdent, nkAccQuoted:
    let s = t.lookup(identText(value))
    located = s != nil and s.kind in {syVar, syParam, syConst, syField}
    if located and t.ownedSym(value) != nil and
        t.lastRead(value, t.ownedSym(value)):
      return rhs   # moved
  of nkDotExpr:
    located = t.isFieldOf(value[0], identText(value[1])) or
      t.lentCall(value) != nil
  of nkBracketExpr:
    # (a slice is a new value already)
    located = not (value.len == 2 and value[1].kind == nkInfix and
      identText(value[1][0]) in ["..", "..<", "..^", "..<^"])
  of nkCall, nkCommand:
    located = t.lentCall(value) != nil
  of nkIfExpr, nkIfStmt, nkCaseStmt, nkPar, nkStmtListExpr:
    # (a value of branches: copied if one reads a variable's)
    proc reads(t: var Translator; n: PNode): bool =
      case n.kind
      of nkIdent, nkAccQuoted:
        let s = t.lookup(identText(n))
        s != nil and s.kind in {syVar, syParam, syConst, syField}
      of nkDotExpr, nkBracketExpr: true
      of nkPar, nkStmtListExpr, nkStmtList, nkElse, nkElifBranch, nkElifExpr,
         nkElseExpr, nkOfBranch:
        n.len > 0 and t.reads(n[^1])
      of nkIfExpr, nkIfStmt, nkCaseStmt:
        for b in n:
          if b.kind in {nkElifBranch, nkElifExpr, nkElse, nkElseExpr, nkOfBranch} and
              t.reads(b): return true
        false
      else: false
    located = value.kind != nkPar or value.len == 1
    if located: located = t.reads(value)
    if located: return kind & "(" & rhs & ")"
  else: discard
  if located and t.replacedNext(value): return rhs
  if located and isCSeq(ty): discard t.seqHelper(ty, "copy")
  if located: kind & "(" & rhs & ")" else: rhs

proc checkBorrow(t: var Translator; e: PNode) =
  ## What a `lent` proc returns is a location its caller reads, not a copy:
  ## as in Nim, one reached from the first parameter or a global, or
  ## through a reference (a class instance, a Python object, a pointer).
  let first = if t.fn.paramSyms.len > 0: t.fn.paramSyms[0] else: nil
  var n = e
  while true:
    case n.kind
    of nkPar:
      if n.len != 1: break
      n = n[0]
    of nkDotExpr:
      if t.isFieldOf(n[0], identText(n[1])):
        if not heldByValue(t.typeOfExpr(n[0])):
          return   # through a reference
        n = n[0]
      elif t.lentCall(n) != nil: n = lentSource(n)
      else:
        let ti = t.typeInfoOf(t.typeOfExpr(n[0]))
        if ti == nil: return   # an attribute of a Python object
        break
    of nkBracketExpr:
      if n.len == 2 and n[1].kind == nkInfix and
          identText(n[1][0]) in ["..", "..<", "..^"]:
        break   # a slice is a new value
      if n.len == 1: return   # `p[]`: through a pointer
      if not heldByValue(t.typeOfExpr(n[0])): return
      n = n[0]
    of nkCall, nkCommand:
      if t.lentCall(n) == nil or lentSource(n) == nil: break
      n = lentSource(n)
    of nkIdent, nkAccQuoted:
      let s = t.lookup(identText(n))
      if s == nil or s == first: return
      if s.kind == syParam:
        t.fail(e, "`" & identText(n) & "` is not the first parameter: a " &
          "`lent` result is a location reached from the first one (or " &
          "a global, or through a class instance)")
        return
      if s.kind == syVar and t.ownedSym(n) != nil or
          s.immutable == "a loop variable":
        t.fail(e, "`" & identText(n) & "` escapes its stack frame: a " &
          "`lent` result is a location the caller can still read, not a " &
          "local variable")
      return
    else: break
  t.fail(e, "`" & renderTree(e) & "` has no address: a `lent` result is " &
    "a location (a field or an item of the first parameter), not a new " &
    "value; return `T` for a copy")

proc returned(t: var Translator; value: PNode; rhs: string): string =
  ## `rhs`, the translation of a returned `value`: a `lent` proc's as it is
  ## (a location), any other's copied as `copied` does, except of the
  ## proc's own variable, which is not seen again.
  if t.fn.lentRet:
    t.checkBorrow(value)
    return rhs
  if t.ownedSym(value) != nil: return rhs
  t.copied(value, rhs, t.fn.ret)

proc varSection(t: var Translator; n: PNode; ind: int) =
  ## Typed locals are C declarations (hoisted); untyped ones are plain
  ## Python assignments -- Cython infers what it safely can. At module
  ## level a typed variable is `cython.declare`d, or declared in the .pxd
  ## when exported.
  for d in n:
    case d.kind
    of nkCommentStmt: discard
    of nkVarTuple:
      if t.pyValue(d[^1]):
        t.note(d, @["Exception"], "unpacking a Python value")
      # (a `let`'s names, of a value that is no literal, typed as Nim types
      # them: the tuple's items, where each is a type Cython can spell)
      var items: seq[CyType]
      let value = d[^1]
      if n.kind == nkLetSection and t.fn.active and value.kind notin
          {nkPar, nkTupleConstr, nkBracket} and d[^2].kind == nkEmpty:
        let vt = t.typeOfExpr(value)
        if vt != nil and vt.kind == tkPy and vt.elems.len == d.len - 2 and
            vt.elems.allIt(it != nil and it.kind != tkPy and it.kind != tkVoid and
              t.spellable(it)):
          items = vt.elems
      proc target(t: var Translator; it: PNode; ty: CyType): string =
        if it.kind in {nkVarTuple, nkTupleConstr, nkPar}:
          # (`let (a, (b, c)) = x`: a nested pattern, Python's too)
          var inner: seq[string]
          for x in it:
            if x.kind != nkEmpty: inner.add t.target(x, nil)
          return "(" & inner.join(", ") & ")"
        result = if t.fn.active: t.declareLocal(identText(it), ty).outName
                 else: t.declareModule(identText(it), nil)
        if n.kind == nkLetSection and t.fn.active:
          t.scopes[^1][norm(identText(it))].immutable = "a `let`"
      # (and a seq among them: untyped, but known to be one)
      var noted: seq[CyType]
      if t.fn.active and items.len == 0:
        if value.kind in {nkPar, nkTupleConstr} and value.len == d.len - 2:
          noted = value.sons.mapIt(t.typeOfExpr(it))
        else:
          let vt = t.typeOfExpr(value)
          if vt != nil and vt.kind == tkPy and vt.elems.len == d.len - 2: noted = vt.elems
      var names: seq[string]
      for i, it in d.sons[0..^3]:
        names.add t.target(it, if items.len > 0: items[i] else: nil)
        if i < noted.len and it.kind in {nkIdent, nkAccQuoted} and
            (let ty = stripConst(noted[i]);
             ty != nil and (isPyKind(ty, "list") and ty.valueSeq or ty.pyName == "bytearray")):
          t.scopes[^1][norm(identText(it))].typ = noted[i]
      t.emit(ind, names.join(", ") & " = " & t.ex(value))
    of nkIdentDefs, nkConstDef:
      let declared = d[^2].kind != nkEmpty
      var typ = if declared: t.resolveType(d[^2]) else: nil
      if typ != nil and typ.kind == tkVoid: typ = nil
      let value = d[^1]
      if value.kind == nkNilLit and typ != nil and not typ.orNone:
        # (never nil: a str, bytes, a list, a dict, a set, a tuple, a number,
        # a bool and one of a `Literal`'s values)
        var head = d[^2]
        while head.kind == nkBracketExpr and head.len > 0: head = head[0]
        let written = if head.kind == nkIdent: head.ident.s else: ""
        let py = typ.pyName.split('[')[0]
        let hint = "; write `OrNone[" & (if written.len > 0: written
          else: "(A, B)") & "]` for one that may be"
        if written in ["bytearray", "PyKwargs"]:
          t.fail(d, "`" & written & "` is never nil" & hint)
        elif written in ["int", "float", "float64", "bool"]:
          t.fail(d, "`" & written & "` is never nil")
        elif written == "Literal" or norm(typ.pyName) in t.literalNames:
          t.fail(d, "a `Literal` is never nil" & (if written == "Literal": ""
            else: hint))
        elif head.kind in {nkPar, nkTupleConstr} and typ.kind == tkPy:
          t.fail(d, "a tuple type is never nil" & hint)
        elif typ.kind == tkPy and py in ["str", "bytes", "bytearray", "list",
            "dict", "set", "tuple", "int", "float", "bool"]:
          t.fail(d, "`" & (if written.len > 0: written
            else: "Py" & capitalizeAscii(py)) & "` is never nil" & hint)
      var inferred = if typ == nil and value.kind != nkEmpty: t.typeOfExpr(value)
                     else: nil
      if typ == nil and inferred == nil and value.kind != nkEmpty:
        inferred = t.itemOfList(value)
      # A Nim type inferred from a non-literal value is declared (it is what
      # Nim's checker sees); literals stay Python objects, like Python code.
      let isLiteral = value.kind in {nkCharLit..nkNilLit, nkBracket, nkCurly,
        nkTableConstr, nkTupleConstr, nkPar, nkCallStrLit} or
        (value.kind == nkPrefix and value[1].kind in nkLiterals)
      # (`let` only: a `var` may be rebound to other types, Python style)
      # (a `var` whose value is a `cast[T](x)` is a `T`: the type is written)
      # (a number or a bool, literal or not, is Nim's type: `var i = 0` is
      # an `int`, a `Py_ssize_t`, as Nim types it)
      var lit = value
      while lit.kind == nkPar and lit.len == 1: lit = lit[0]
      if lit.kind == nkPrefix and identText(lit[0]) in ["-", "+"]: lit = lit[1]
      let numLit = lit.kind in {nkIntLit..nkUInt64Lit, nkFloatLit..nkFloat64Lit} or
        lit.kind == nkIdent and norm(lit.ident.s) in ["true", "false"]
      if typ == nil and inferred != nil and inferred.kind != tkVoid and
          (not isLiteral or isFlagSet(inferred) or numLit) and t.fn.active and
          t.spellable(inferred) and
          (n.kind == nkLetSection or value.kind == nkCast or isFlagSet(inferred) or
           numLit or inferred.kind != tkPy and (inferred.isInt or inferred.isFloat or
             inferred == boolType) and not isLiteral or
           stripConst(inferred).kind == tkArray and not isLiteral):
        # (and `{fA, fC}`, a bit set: Nim's, as it types it; and a C array,
        # which an untyped name would only point into)
        typ = inferred
      for nameNode in d.sons[0..^3]:
        let nd = nameDef(nameNode)
        # (a const that calls Nim's procs, `sorted([3, 1, 2])`: its value,
        # as Nim computes it; else as any other expression)
        let ct = if n.kind == nkConstSection and value.kind != nkEmpty and
                     t.ctWorthy(value): t.compileTimeCall(value, quiet = true)
                 else: ""
        let cursor = "cursor" in nd.pragmas
        let rhs = if value.kind == nkEmpty: ""
                  elif ct.len > 0: ct
                  elif cursor: t.ex(value, typ)   # (borrowed, as in Nim: never copied)
                  elif d.len == 3 and t.sharedList(value, d, nd.name): t.ex(value, typ)
                  else: t.copied(value, t.ex(value, typ), typ)
        if t.fn.active and cursor and n.kind == nkLetSection and
            value.kind in {nkIdent, nkAccQuoted} and
            (let o = t.lookup(identText(value)); o != nil and
             o.kind in {syVar, syParam} and not o.typ.isNil and
             (isCSeq(o.typ) or o.typ.kind in {tkPy, tkClass})):
          # (a `let` cursor of a variable: that variable, by another name, as
          # nothing changes the owner while a cursor reads it)
          let src = t.lookup(identText(value))
          t.scopes[^1][norm(nd.name)] = Sym(kind: syVar, outName: src.outName,
            typ: src.typ, immutable: "a `let`", cursor: true)
          continue
        if t.fn.active:
          var outName: string
          if typ == nil and isCSeq(inferred):
            # (typed, so that its length and items are reachable)
            outName = t.declareLocal(nd.name, inferred).outName
          elif typ != nil:
            outName = t.declareLocal(nd.name, typ).outName
          else:
            # untyped: remember the inferred type for translation decisions
            outName = t.declareLocal(nd.name, nil).outName
            t.scopes[^1][norm(nd.name)].typ = inferred
          if n.kind == nkLetSection:
            t.scopes[^1][norm(nd.name)].immutable = "a `let`"
          if cursor: t.scopes[^1][norm(nd.name)].cursor = true
          # `var x = x` shadowing parameter x: Python's x already holds it.
          if rhs.len > 0 and rhs != outName:
            # (in a loop, into the memory it had the time before)
            var code = rhs
            if t.fn.targets.anyIt(it.looped):
              code = t.seqInto(outName, if typ != nil: typ else: inferred, rhs)
              if code != rhs: t.fn.noneInit.incl outName
            t.emit(ind, outName & " = " & code)
          elif rhs.len == 0 and typ != nil and "noinit" notin nd.pragmas and
              (stripConst(typ).kind in {tkPrim, tkPtr, tkNamed, tkArray, tkPy,
                tkClass} or isCSeq(typ)):
            # Nim zeroes it, each time; Cython leaves a C local as it was,
            # and a Python one unbound (cast for a named type: a C enum
            # takes no `0`)
            let dv = defaultValue(typ)
            let z = t.zeroed(outName, typ)
            if z.len > 0: t.emit(ind, z)
            elif dv.len > 0:
              t.emit(ind, outName & " = " & (if stripConst(typ).kind == tkNamed:
                "cython.cast(" & pyAnn(stripConst(typ)) & ", " & dv & ")" else: dv))
        else:
          let outName = t.declareModule(nd.name, if typ != nil: typ else: inferred)
          if n.kind == nkLetSection:
            t.scopes[^1][norm(nd.name)].immutable = "a `let`"
          if typ == nil:
            if rhs.len > 0: t.emit(ind, outName & " = " & rhs)
          elif nd.exported:
            t.pxdGlobals.add (outName, typ)
            if rhs.len > 0: t.emit(ind, outName & " = " & rhs)
          else:
            t.emit(ind, outName & " = cython.declare(" & pyAnn(typ) &
              (if rhs.len > 0: ", " & rhs else: "") & ")")
    else:
      t.fail(d, "unsupported declaration: " & $d.kind)

proc zeroed(t: var Translator; name: string; typ: CyType): string =
  ## The statement that zeroes `name`, a struct or an array, as Nim starts
  ## every variable: "" of any other type.
  let s = stripConst(typ)
  if s == nil: return ""
  var struct = s.kind == tkArray
  if s.kind == tkNamed and not s.isInt and not s.isFloat:
    let ti = t.typeInfoOf(s)
    struct = ti != nil and ti.kind == okStruct
  if not struct: return ""
  t.twinImports.mgetOrPut("libc.string", initOrderedSet[string]()).incl "memset"
  "memset(cython.address(" & name & "), 0, cython.sizeof(" & name & "))"

proc loopVar(t: var Translator; n: PNode; typ: CyType): string =
  ## A loop variable: new in the loop's scope, as in Nim, and immutable.
  var s: Sym
  if t.fn.active:
    s = t.declareLocal(identText(n), typ)
  else:
    s = Sym(kind: syVar, outName: safeName(identText(n)), typ: typ)
    t.scopes[^1][norm(identText(n))] = s
  s.immutable = "a loop variable"
  s.outName

proc loopItemType(t: var Translator; ty: CyType; scalars = false): CyType =
  ## How a loop variable holding a `ty` is declared: as a class, so that its
  ## C fields are reachable (or, with `scalars`, a C integer), else untyped.
  var ty = ty
  if ty != nil and ty.kind == tkNamed:
    # declared in a module loaded during an import cycle, where the class
    # was not known yet
    let ti = t.findType(ty.pyName)
    if ti != nil and ti.kind == okClass: ty = ti.typ
  if isClass(ty) or scalars and isIntLike(ty): ty else: nil

proc iterMode(t: var Translator; iter: PNode): (string, PNode) =
  ## A loop's iterator, `xs.pairs` or `keys(d)`, as ("pairs", xs) or
  ## ("keys", d); ("", iter) for anything else.
  if iter.kind in {nkCall, nkCommand, nkDotExpr}:
    let (fn, arg) =
      if iter.kind == nkDotExpr: (identText(iter[1]), iter[0])
      elif iter.len == 2: (identText(iter[0]), iter[1])
      else: ("", nil)
    if norm(fn) in ["items", "pairs", "keys", "values", "mitems", "mpairs"] and
        not (iter.kind == nkDotExpr and t.isFieldOf(arg, fn)):
      return (norm(fn), arg)
  ("", iter)

proc comprehensionVarTypes(t: var Translator; n: PNode): seq[CyType] =
  ## The types of a comprehension's variables, as a loop's are typed (nil
  ## for untyped ones, and for `(a, b)` targets).
  let vars = n.sons[0..^3]
  result = newSeq[CyType](vars.len)
  if vars.anyIt(it.kind == nkVarTuple): return
  let iter = n[^2]
  # a range's counter: a C integer, of its bound's type (see `forStmt`)
  var bound: PNode = nil
  if iter.kind == nkInfix and identText(iter[0]) in ["..", "..<"]:
    bound = iter[2]
  elif iter.kind in {nkCall, nkCommand} and iter.len >= 3 and
      norm(identText(iter[0])) in ["countup", "countdown"]:
    bound = iter[1]
  elif iter.kind in {nkCall, nkCommand} and iter.len in 2..4 and
      iter[0].kind == nkIdent and norm(identText(iter[0])) == "range" and
      t.lookup("range") == nil:
    bound = iter[if iter.len == 2: 1 else: 2]
  if bound != nil:
    if vars.len == 1:
      let ty = t.typeOfExpr(bound)
      result[0] = if isIntLike(ty): ty else: intType
    return
  let (mode, src) = t.iterMode(n[^2])
  let srcType = t.typeOfExpr(src)
  let ti = if isClass(srcType): t.typeInfoOf(srcType) else: nil
  if vars.len == 1 and mode in ["", "items"]:
    var ty: CyType = nil
    if isCSeq(srcType):
      ty = stripConst(srcType).elem
    elif srcType != nil and srcType.kind == tkPy:
      ty = srcType.elem
    elif src.kind in nkCallKinds:
      let s = t.calleeSym(src)
      if s != nil and s.isIter: ty = s.typ
    elif ti != nil:
      let m = t.memberOf(ti, "items")
      if m != nil and m.isIter: ty = m.typ
    result[0] = t.loopItemType(ty)
  elif vars.len == 2 and mode in ["", "pairs"]:
    let own = if ti != nil: t.memberOf(ti, "pairs") else: nil
    if own != nil and own.isIter:
      let yields = if own.typ != nil: own.typ.elems else: @[]
      if yields.len == 2:
        for i in 0 .. 1: result[i] = t.loopItemType(yields[i], scalars = true)
    elif not isPyKind(srcType, "dict") and
        (mode == "pairs" or isPySequence(srcType) or isCSeq(srcType)):
      result[0] = intType
      result[1] = t.loopItemType(
        if isCSeq(srcType): stripConst(srcType).elem
        elif srcType != nil and srcType.kind == tkPy: srcType.elem else: nil)

proc comprehensionSource(t: var Translator; n: PNode): string =
  ## What a comprehension's `for` iterates, as a loop's: `pairs` (written or
  ## implied by two variables), `keys` and `values`.
  let vars = n.sons[0..^3]
  let iter = n[^2]
  # a range, as a loop has it (see `forStmt`)
  if iter.kind == nkInfix and identText(iter[0]) in ["..", "..<"]:
    let lo = t.ex(iter[1])
    let hi = if identText(iter[0]) == "..": t.offsetBy(iter[2], 1)
             else: t.ex(iter[2])
    t.noteIter(iter)
    return "range(" & (if lo == "0": hi else: lo & ", " & hi) & ")"
  if iter.kind in {nkCall, nkCommand} and iter.len in 3..4 and
      norm(identText(iter[0])) in ["countup", "countdown"]:
    let a = t.ex(iter[1])
    let step = if iter.len > 3: t.exPrec(iter[3], 11) else: "1"
    t.noteIter(iter)
    if norm(identText(iter[0])) == "countup":
      return "range(" & a & ", " & t.offsetBy(iter[2], 1) &
        (if step != "1": ", " & step else: "") & ")"
    return "range(" & a & ", " & t.offsetBy(iter[2], -1) & ", -" & step & ")"
  let (mode, src) = t.iterMode(iter)
  if mode in ["mitems", "mpairs"]:
    t.fail(iter, mode & " (mutable iteration) is unsupported")
  var code = t.exPrec(src, 1)
  let srcType = t.typeOfExpr(src)
  if isCSeq(srcType):
    # (a `seq` of C values: a list of its items, as it is then)
    code = t.seqHelper(srcType, "list") & "(" & t.ex(src) & ")"
  case mode
  of "keys": return code & ".keys()"
  of "values": return code & ".values()"
  else: discard
  if vars.len == 2 and vars.allIt(it.kind != nkVarTuple) or mode == "pairs":
    let ti = if isClass(srcType): t.typeInfoOf(srcType) else: nil
    let own = if ti != nil: t.memberOf(ti, "pairs") else: nil
    let arr = stripConst(srcType)
    if own != nil and own.isIter: code & ".pairs()"
    elif isPyKind(srcType, "dict"): code & ".items()"
    elif arr != nil and arr.kind == tkArray:
      t.fail(iter, "a comprehension over a C array is unsupported; use a loop")
      code
    elif mode == "pairs" or isPySequence(srcType) or isCSeq(srcType):
      "enumerate(" & code & ")"
    else: code
  else:
    code

proc arrayLoop(t: var Translator; n: PNode; ind: int; arrCode: string;
               arr: CyType; counter: string; item: PNode) =
  ## A loop over a C array's items, counted: Cython cannot iterate an array
  ## whose length it does not know (a parameter's).
  if stripConst(arr.base).kind == tkArray:
    t.fail(n[^2], "a loop over an array of arrays is unsupported; index it")
  let x = t.loopVar(item, arr.base)
  t.emit(ind, "for " & counter & " in range(" & arr.size & "):")
  t.emit(ind + 1, x & " = " & arrCode & "[" & counter & "]")
  t.stmtBlock(n[^1], ind + 1)
  t.popScope()

proc forStmt(t: var Translator; n: PNode; ind: int) =
  let vars = n.sons[0..^3]
  let iter = n[^2]
  t.pushScope()
  var header = ""
  var rangeArgs: seq[string]
  var counterType: CyType = nil
  if iter.kind == nkInfix and identText(iter[0]) in ["..", "..<"]:
    let lo = t.ex(iter[1])
    let hi = if identText(iter[0]) == "..": t.offsetBy(iter[2], 1)
             else: t.ex(iter[2])
    rangeArgs = if lo == "0": @[hi] else: @[lo, hi]
    counterType = t.typeOfExpr(iter[2])
  elif iter.kind in {nkCall, nkCommand} and
      norm(identText(iter[0])) in ["countup", "countdown"]:
    let up = norm(identText(iter[0])) == "countup"
    let a = t.ex(iter[1])
    let step = if iter.len > 3: t.exPrec(iter[3], 11) else: "1"
    if up:
      rangeArgs = @[a, t.offsetBy(iter[2], 1)]
      if step != "1": rangeArgs.add step
    else:
      rangeArgs = @[a, t.offsetBy(iter[2], -1), "-" & step]
    counterType = t.typeOfExpr(iter[1])
  elif iter.kind in {nkCall, nkCommand} and iter.len in 2..4 and
      iter[0].kind == nkIdent and norm(identText(iter[0])) == "range" and
      t.lookup("range") == nil:
    # Python's `range(stop)`, `range(start, stop[, step])`: typed like a
    # Nim range, by its bound
    rangeArgs = iter.sons[1..^1].mapIt(t.ex(it))
    counterType = t.typeOfExpr(iter[if iter.len == 2: 1 else: 2])
  if rangeArgs.len > 0:
    t.noteIter(iter)   # its bounds, if Python values, are converted
    if vars.len != 1:
      t.fail(n, "a range loop takes one variable")
    if not isIntLike(counterType): counterType = intType
    let v = t.loopVar(vars[0], counterType)
    if not t.fn.active: t.emit(ind, v & ": " & pyAnn(counterType))
    header = "for " & v & " in range(" & rangeArgs.join(", ") & "):"
  else:
    t.noteIter(iter)
    let (mode, src) = t.iterMode(iter)
    let seqCode = t.ex(src)
    let srcType = t.typeOfExpr(src)
    let isDict = isPyKind(srcType, "dict")
    if isCSeq(srcType) and mode in ["", "items", "pairs"] and vars.len in 1..2 and
        vars.allIt(it.kind != nkVarTuple):
      # a `seq` of C values: counted, each item read as Nim reads it,
      # checked against the length it has then
      var sq = seqCode
      if not isPath(src):
        let tmp = "_s" & $t.fn.tmpCounter
        inc t.fn.tmpCounter
        sq = if t.fn.active: t.declareLocal(tmp, srcType).outName else: tmp
        t.emit(ind, sq & " = " & seqCode)
      var counter: string
      if vars.len == 2:
        counter = t.loopVar(vars[0], intType)
      else:
        let i = "_i" & $t.fn.tmpCounter
        inc t.fn.tmpCounter
        counter = if t.fn.active: t.declareLocal(i, intType).outName else: i
      let x = t.loopVar(vars[^1], stripConst(srcType).elem)
      t.emit(ind, "for " & counter & " in range(" & sq & ".n):")
      t.emit(ind + 1, x & " = " & t.seqItemAt(srcType, sq, counter))
      t.stmtBlock(n[^1], ind + 1)
      t.popScope()
      return
    if mode in ["mitems", "mpairs"]:
      t.fail(iter, mode & " (mutable iteration) is unsupported")
    # `for i, x in xs` is Nim's `pairs`: an index and an item, or a key and
    # a value, or what a class's own `pairs` iterator yields.
    if vars.len == 2 and mode in ["", "pairs"] and
        vars.allIt(it.kind != nkVarTuple):
      let ti = if isClass(srcType): t.typeInfoOf(srcType) else: nil
      let own = if ti != nil: t.memberOf(ti, "pairs") else: nil
      let arr = stripConst(srcType)
      if own != nil and own.isIter:
        let yields = if own.typ != nil: own.typ.elems else: @[]
        var names: seq[string]
        for i, v in vars:
          names.add t.loopVar(v, t.loopItemType(
            if yields.len == 2: yields[i] else: nil, scalars = true))
        header = "for " & names.join(", ") & " in " & seqCode & ".pairs():"
      elif isDict:
        let names = vars.mapIt(t.loopVar(it, nil))
        header = "for " & names.join(", ") & " in " & seqCode & ".items():"
      elif arr != nil and arr.kind == tkArray:
        t.arrayLoop(n, ind, seqCode, arr, t.loopVar(vars[0], intType), vars[1])
        return
      elif mode == "pairs" or isPySequence(srcType):
        let i = t.loopVar(vars[0], intType)
        let x = t.loopVar(vars[1], t.loopItemType(
          if srcType != nil and srcType.kind == tkPy: srcType.elem else: nil))
        if isPyKind(srcType, "str"):
          t.lookup(identText(vars[1])).strChar = true
        header = "for " & i & ", " & x & " in enumerate(" & seqCode & "):"
      else:
        # Nothing says what `x` is: its items are unpacked, as Python does.
        let names = vars.mapIt(t.loopVar(it, nil))
        header = "for " & names.join(", ") & " in " & seqCode & ":"
      t.emit(ind, header)
      t.stmtBlock(n[^1], ind + 1)
      t.popScope()
      return
    let arr = stripConst(srcType)
    if vars.len == 1 and vars[0].kind != nkVarTuple and mode in ["", "items"] and
        arr != nil and arr.kind == tkArray:
      let i = "_i" & $t.fn.tmpCounter
      inc t.fn.tmpCounter
      let counter = if t.fn.active: t.declareLocal(i, intType).outName else: i
      t.arrayLoop(n, ind, seqCode, arr, counter, vars[0])
      return
    # `for x in src` over a `PyListOf[C]` (or set, tuple) of a class: x is a
    # C, as Nim types it, so its C fields are reachable.
    # What `for x in src` yields, as Nim types x: an item of a typed list,
    # set or tuple, what a class's `items` iterator or a called iterator
    # yields. Only a class is used, so that x's C fields are reachable.
    var itemType, noted: CyType = nil
    if vars.len == 1 and mode in ["", "items"]:
      if srcType != nil and srcType.kind == tkPy:
        itemType = srcType.elem
        # (a seq's item that is a seq: untyped, but known to be one)
        if isPyKind(stripConst(srcType), "list") and stripConst(srcType).valueSeq:
          noted = srcType.elem
      elif src.kind in nkCallKinds:
        let s = t.calleeSym(src)
        if s != nil and s.isIter: itemType = s.typ
      elif isClass(srcType):
        let ti = t.typeInfoOf(srcType)
        let m = if ti != nil: t.memberOf(ti, "items") else: nil
        if m != nil and m.isIter: itemType = m.typ
      itemType = t.loopItemType(itemType)
    # `for x in gen(): yield x` hands on what a generator yields: that is
    # `yield from gen()`, which Python does without coming back here for
    # each item. (Of a list it is no faster, so a list keeps its loop.)
    if vars.len == 1 and vars[0].kind == nkIdent and mode in ["", "items"]:
      var generator = false
      if src.kind in nkCallKinds:
        let s = t.calleeSym(src)
        generator = s != nil and s.isIter
      elif isClass(srcType):
        let ti = t.typeInfoOf(srcType)
        let m = if ti != nil: t.memberOf(ti, "items") else: nil
        generator = m != nil and m.isIter
      var body = n[^1]
      var only: PNode = nil
      if body.kind == nkStmtList:
        for st in body:
          if st.kind == nkCommentStmt: continue
          only = if only == nil: st else: body   # (more than one: none)
      else: only = body
      if generator and only != nil and only.kind == nkYieldStmt and
          only[0].kind == nkIdent and
          norm(identText(only[0])) == norm(identText(vars[0])):
        t.emit(ind, "yield from " & seqCode)
        t.popScope()
        return
    var names: seq[string]
    for v in vars:
      if v.kind == nkVarTuple:
        names.add t.tupleTarget(v, true)
      else:
        names.add t.loopVar(v, itemType)
        if itemType == nil and noted != nil and v.kind in {nkIdent, nkAccQuoted}:
          t.lookup(identText(v)).typ = noted
        if vars.len == 1 and mode in ["", "items"] and isPyKind(srcType, "str"):
          t.lookup(identText(v)).strChar = true
    let source =
      case mode
      of "keys": seqCode & ".keys()"
      of "values": seqCode & ".values()"
      else:
        if names.len == 2 and isDict: seqCode & ".items()"
        else: seqCode
    header = "for " & names.join(", ") & " in " & source & ":"
  t.emit(ind, header)
  t.stmtBlock(n[^1], ind + 1)
  t.popScope()

proc tailStmt(t: var Translator; n: PNode; ind: int)
proc castBlock(t: var Translator; n: PNode; ind: int; tail: bool)

proc branchBody(t: var Translator; n: PNode; ind: int; tail: bool) =
  if tail:
    let before = t.lines.len
    t.pushScope()
    t.tailStmt(n, ind)
    t.popScope()
    if t.lines.len == before: t.emit(ind, "pass")
  else:
    t.stmtBlock(n, ind)

proc caseStmt(t: var Translator; n: PNode; ind: int; tail = false) =
  if t.pyValue(n[0]):
    t.note(n[0], @["Exception"], "matching a Python value")
  var subject = t.ex(n[0])
  if n[0].kind notin {nkIdent, nkAccQuoted, nkDotExpr, nkIntLit..nkStrLit}:
    let tmp = "_case" & $t.fn.tmpCounter
    inc t.fn.tmpCounter
    t.emit(ind, tmp & " = " & subject)
    subject = tmp
  let subjType = t.typeOfExpr(n[0])
  # A `case` over an enum of this program (or a bool) that names every
  # member has nothing left for its last branch to test: it is the `else`.
  # A C library's enum is not trusted that far; it may hold other values.
  var exhaustive = false
  if n.sons[1..^1].allIt(it.kind == nkOfBranch):
    var members: HashSet[string]
    let ti = t.typeInfoOf(subjType)
    if stripConst(subjType) in [boolType, bintType]:
      members = toHashSet(["true", "false"])
    elif ti != nil and ti.kind == okEnum and ti.extern == nil:
      for f in ti.node[2].sons[1..^1]:
        members.incl norm(nameDef(if f.kind == nkEnumFieldDef: f[0] else: f).name)
    var named: HashSet[string]
    var plain = true
    for br in n.sons[1..^1]:
      for v in br.sons[0..^2]:
        let name = if v.kind == nkDotExpr: v[1] else: v
        if name.kind in {nkIdent, nkAccQuoted}: named.incl norm(identText(name))
        else: plain = false
    exhaustive = plain and members.len > 0 and named == members
  var first = true
  for i, br in n.sons[1..^1]:
    case br.kind
    of nkOfBranch:
      if exhaustive and i == n.len - 2:
        t.emit(ind, if first: "if True:" else: "else:")
        t.branchBody(br[^1], ind + 1, tail)
        continue
      var conds: seq[string]
      for v in br.sons[0..^2]:
        if v.kind == nkRange or (v.kind == nkInfix and identText(v[0]) == ".."):
          let (lo, hi) = if v.kind == nkRange: (v[0], v[1]) else: (v[1], v[2])
          conds.add t.ex(lo) & " <= " & subject & " <= " & t.ex(hi)
        else:
          conds.add subject & " == " & t.exPrec(v, 5, subjType)
      t.emit(ind, (if first: "if " else: "elif ") & conds.join(" or ") & ":")
      t.branchBody(br[^1], ind + 1, tail)
    of nkElifBranch:
      t.emit(ind, (if first: "if " else: "elif ") & t.ex(br[0]) & ":")
      t.branchBody(br[1], ind + 1, tail)
    of nkElse:
      if first: t.emit(ind, "if True:")
      else: t.emit(ind, "else:")
      t.branchBody(br[0], ind + 1, tail)
    else: discard
    first = false

proc isStatementCall(t: var Translator; n: PNode): bool

proc calleeSym(t: var Translator; n: PNode): Sym =
  ## The proc or method a call names, when this module can tell.
  let callee = n[0]
  if callee.kind == nkDotExpr:
    if callee[0].kind in {nkIdent, nkAccQuoted} and
        identText(callee[0]) in t.modules:
      let g = t.modules[identText(callee[0])].globals.getOrDefault(
        norm(identText(callee[1])))
      return if g != nil and g.kind == syProc: g else: nil
    let ti = t.typeInfoOf(t.typeOfExpr(callee[0]))
    let m = if ti != nil: t.memberOf(ti, identText(callee[1])) else: nil
    if m != nil and m.kind in {syProc, syMethod}: return m
    return t.ufcsProc(t.typeOfExpr(callee[0]), identText(callee[1]))[1]
  if callee.kind notin {nkIdent, nkAccQuoted}: return nil
  result = t.plainCallProc(identText(callee), n.sons[1..^1])
  let k = norm(identText(callee))
  if result == nil and t.lookup(identText(callee)) == nil and k in t.qualified:
    # `from libav as lib import f`: f is `lib.f`
    let parts = t.qualified[k].split('.')
    if parts.len == 2 and parts[0] in t.modules:
      let g = t.modules[parts[0]].globals.getOrDefault(norm(parts[1]))
      if g != nil and g.kind == syProc: result = g

proc checkDiscard(t: var Translator; n: PNode) =
  ## As in Nim, a value may not be thrown away silently: an expression used
  ## as a statement must be `discard`ed, unless it has no value or the proc
  ## is `{.discardable.}`. Only what this module can type is checked; a call
  ## into Python (an `auto` or `PyObject` callee) is not.
  if n.kind in nkCallKinds:
    if t.isStatementCall(n): return
    let s = t.calleeSym(n)
    if s != nil and s.discardable: return
  let ty = t.typeOfExpr(n)
  if ty != nil and ty.kind != tkVoid:
    t.fail(n, "this value (" & pyAnn(ty) & ") is thrown away; use it, or " &
      "write `discard` in front of it")

proc checkAssignable(t: var Translator; target: PNode) =
  ## As in Nim, a parameter is immutable: neither it nor a field or item of
  ## one held by value may be assigned. (Through a pointer, class instance
  ## or Python object, the field is not the parameter's own.)
  t.targets.incl cast[pointer](target)   # assigned: no getter's call
  var n = target
  while true:
    case n.kind
    of nkIdent, nkAccQuoted:
      let s = t.lookup(identText(n))
      let k = norm(identText(n))
      if n == target and t.fn.active and s != nil and s.kind == syVar and
          s == t.globals.getOrDefault(k) and k notin t.fn.globals and
          s.outName notin t.fn.assignedGlobals and
          not (1 .. t.scopes.high).toSeq.anyIt(k in t.scopes[it]):
        t.fn.assignedGlobals.add s.outName   # a module's variable, rebound
      if n == target and t.fn.active and s != nil and s.kind in {syVar, syParam}:
        # (a variable of the proc a closure is in: Nim's closure shares it)
        var at = -1
        for j in countdown(t.scopes.high, 0):
          if k in t.scopes[j] and t.scopes[j][k] == s:
            at = j
            break
        if at >= 1 and at < t.fn.paramDepth - 1 and s.outName notin t.fn.assignedNonlocals:
          t.fn.assignedNonlocals.add s.outName
      if s != nil and s.kind == syParam and s.typ != nil and s.typ.byRef:
        return   # a `var` parameter: the caller's variable
      if s != nil and s.kind == syParam and s.typ != nil and s.typ.outVar:
        return   # a `var` parameter of a Python type: given back
      if s != nil and s.kind == syParam and s.sink:
        return   # a `sink` parameter: the proc's own value
      if s != nil and (s.kind == syParam or s.immutable.len > 0):
        let name = identText(n)
        let what = if s.kind == syParam: "parameter " & name
                   else: name & ", " & s.immutable & ","
        t.fail(target, what & " is immutable, as in Nim" &
          (if n == target: "" else: ", and so is this part of its value") &
          "; to change a copy, declare one first: `var " & name & " = " &
          name & "`")
      return
    of nkDotExpr, nkBracketExpr:
      if n.kind == nkBracketExpr and n.len == 1: return   # `p[]`
      if not heldByValue(t.typeOfExpr(n[0])): return
      n = n[0]
    of nkPar:
      if n.len != 1: return
      n = n[0]
    of nkTupleConstr:
      for it in n:
        if it.kind in {nkIdent, nkAccQuoted} and identText(it) != "_" and
            t.fn.active and t.lookup(identText(it)) == nil:
          # (Python's would declare it; Nim's must be declared already)
          t.fail(it, "`" & identText(it) & "` is no variable to assign: " &
            "declare it first, as Nim needs (`var " & identText(it) & ": PyObject`)")
        else: t.checkAssignable(it)
      return
    else: return

proc callStmt(t: var Translator; n: PNode; ind: int) =
  t.noteGc(n)
  t.noteExpr(n)
  block:
    let sc = t.seqCall(n)
    if sc[0].len > 0:
      t.emit(ind, sc[0])
      return
  let callee = n[0]
  let fname = if callee.kind == nkDotExpr: identText(callee[1])
              else: identText(callee)
  let args =
    if callee.kind == nkDotExpr: @[callee[0]] & n.sons[1..^1]
    else: n.sons[1..^1]
  if callee.kind != nkDotExpr:
    case norm(fname)
    of "with":
      if n.len != 3:
        t.fail(n, "with takes one context manager and a block")
        return
      let ctx = n[1]
      if ctx.kind == nkInfix and identText(ctx[0]) == "as":
        let name = t.declareLocalUntypedName(identText(ctx[2]))
        t.emit(ind, "with " & t.ex(ctx[1]) & " as " & name & ":")
      else:
        t.emit(ind, "with " & t.ex(ctx) & ":")
      t.stmtBlock(n[2], ind + 1)
      return
    of "global":
      var names: seq[string]
      for a in n.sons[1..^1]:
        names.add identText(a)
        t.fn.globals.incl norm(identText(a))
      t.emit(ind, "global " & names.join(", "))
      return
    of "del":
      for it in n.sons[1..^1]:
        # `del xs[i]` changes `xs`; `del x` only unbinds a name
        if it.kind == nkBracketExpr: t.checkAssignable(it)
      t.emit(ind, "del " & n.sons[1..^1].mapIt(t.ex(it)).join(", "))
      return
    of "yieldfrom":
      t.emit(ind, "yield from " & t.ex(n[1]))
      return
    of "assert":
      let msg = if n.len > 2: ", " & t.ex(n[2]) else: ""
      t.emit(ind, "assert " & t.ex(n[1]) & msg)
      return
    else: discard
  case norm(fname)
  of "releasegil", "acquiregil":
    if callee.kind == nkDotExpr or n.len != 2 or n[1].kind != nkStmtList:
      t.fail(n, fname & " takes a block: `" & fname & ":`")
      return
    t.emit(ind, if norm(fname) == "releasegil": "with cython.nogil:"
                else: "with cython.gil:")
    # a template: its body is in the scope of the statement itself
    let before = t.lines.len
    t.stmt(n[1], ind + 1)
    if t.lines.len == before: t.emit(ind + 1, "pass")
  of "inc", "dec":
    t.checkAssignable(args[0])
    let op = if norm(fname) == "inc": " += " else: " -= "
    let amount = if args.len > 1: t.ex(args[1]) else: "1"
    t.emit(ind, t.ex(args[0]) & op & amount)
  of "incl", "excl":
    let st = if args.len == 2: t.typeOfExpr(args[0]) else: nil
    if isFlagSet(st):
      # `flags.incl x` / `flags.excl x` on a `set[Enum]` set or clear bits
      t.checkAssignable(args[0])
      t.emit(ind, t.ex(args[0]) &
        (if norm(fname) == "incl": " |= " & t.flagBits(st, args[1])
         else: " &= ~" & t.flagBits(st, args[1])))
    elif isPyKind(st, "set"):
      # Nim's names for a set's `add` and `discard` (which, as `excl`,
      # ignores what isn't there)
      t.emit(ind, t.exPrec(args[0], atomPrec) &
        (if norm(fname) == "incl": ".add(" else: ".discard(") &
        t.ex(args[1], st.elem) & ")")
    else:
      t.emit(ind, t.ex(n))
  of "add":
    if args.len == 2 and t.typeOfExpr(args[0]) == strType:
      t.checkAssignable(args[0])   # a Nim string is a value
      t.emit(ind, t.ex(args[0]) & " += " & t.strPart(args[1]))
    elif args.len == 2 and isPyKind(t.typeOfExpr(args[0]), "list"):
      # Nim's `add` takes a `sink` item, and changes the list
      if copyKind(t.typeOfExpr(args[0])).len > 0: t.checkAssignable(args[0])
      t.emit(ind, t.exPrec(args[0], atomPrec) & ".append(" &
        t.copied(args[1], t.ex(args[1])) & ")")
    else:
      t.emit(ind, t.ex(n))
  of "assert":
    # (Python's, which `-O` turns off, as Nim's `--assertions:off` does)
    let msg = if args.len > 1: ", " & t.ex(args[1]) else: ""
    t.emit(ind, "assert " & t.ex(args[0]) & msg)
  of "doassert":
    # (always on, as Nim's is: no `assert`, which `-O` would take away)
    t.emit(ind, "if not " & t.exPrec(args[0], atomPrec) & ":")
    t.emit(ind + 1, "raise AssertionError" &
      (if args.len > 1: "(" & t.ex(args[1]) & ")" else: ""))
  else:
    t.checkDiscard(n)
    let code = t.ex(n)
    # (not of a call that stored into its `var` arguments already)
    if code.len > 0 and code notin t.fn.outTemps: t.emit(ind, code)

proc declareLocalUntypedName(t: var Translator; name: string): string =
  if t.fn.active: return t.declareLocal(name, nil).outName
  let s = Sym(kind: syVar, outName: safeName(name))
  t.scopes[^1][norm(name)] = s
  s.outName

proc gcFacts(t: var Translator; cond: PNode; holds: bool;
             facts: var seq[PNode]) =
  ## The expressions known not to be None (nil) where `cond` is `holds`;
  ## for `checkGc`, which lets `=destroy` read a field once it is tested.
  ## Testing an expression's truth (None is false) is not a use of it.
  case cond.kind
  of nkPar:
    if cond.len == 1: t.gcFacts(cond[0], holds, facts)
  of nkPrefix:
    if identText(cond[0]) == "not": t.gcFacts(cond[1], not holds, facts)
    elif identText(cond[0]) == "isNil" and not holds: facts.add cond[1]
  of nkInfix:
    let op = identText(cond[0])
    if op == "and" and holds or op == "or" and not holds:
      t.gcFacts(cond[1], holds, facts)
      t.gcFacts(cond[2], holds, facts)
    elif op in ["==", "is", "!=", "isnot"] and
        (op in ["!=", "isnot"]) == holds:
      if cond[2].kind == nkNilLit: facts.add cond[1]
      elif cond[1].kind == nkNilLit: facts.add cond[2]
  of nkCall, nkCommand:
    if cond.len == 2 and identText(cond[0]) == "isNil" and not holds:
      facts.add cond[1]
  of nkDotExpr:
    if identText(cond[1]) == "isNil":
      if not holds: facts.add cond[0]
    elif t.pyValue(cond):
      t.fn.gcOk.add cond   # a truth test
      if holds: facts.add cond
  else: discard

proc narrow(t: var Translator; cond, body: PNode): Narrowed =
  ## `if x of Kid:` (or `x of Kid and ...`): in the branch `x`, a variable
  ## of a class above `Kid`, is a `Kid`: its fields are read and its procs
  ## found as of one, and it is written `cython.cast(Kid, x)`, which costs
  ## nothing. (Not where the branch assigns to `x`.) What `x` was is given
  ## back, for `restore`.
  proc conjuncts(n: PNode; into: var seq[PNode]) =
    if n.kind == nkPar and n.len == 1: conjuncts(n[0], into)
    elif n.kind == nkInfix and identText(n[0]) == "and":
      conjuncts(n[1], into)
      conjuncts(n[2], into)
    else: into.add n
  proc assigns(n: PNode; name: string): bool =
    if n.kind in {nkAsgn, nkFastAsgn} and n[0].kind == nkIdent and
        norm(n[0].ident.s) == name:
      return true
    if n.kind in {nkVarSection, nkLetSection, nkForStmt}:
      for def in n:
        if def.kind in {nkIdentDefs, nkVarTuple, nkIdent}:
          let names = if def.kind == nkIdent: @[def] else: def.sons
          for d in names:
            if d.kind == nkIdent and norm(d.ident.s) == name: return true
    for child in n:
      if assigns(child, name): return true
  var tests: seq[PNode]
  conjuncts(cond, tests)
  for c in tests:
    if c.kind != nkInfix or identText(c[0]) != "of" or
        c[1].kind != nkIdent or c[2].kind != nkIdent:
      continue
    let k = norm(c[1].ident.s)
    let old = t.lookup(c[1].ident.s)
    if old == nil or old.kind notin {syVar, syParam} or not isClass(old.typ) or
        (old.typ != nil and old.typ.byRef) or old == t.walrusSym:
      continue
    let kn = norm(c[2].ident.s)
    let target = if kn in t.types: t.types[kn]
                 else: t.foreignTypes.getOrDefault(kn)
    if target == nil or target.kind != okClass or target.typ == nil: continue
    # (a class below the variable's own)
    let own = t.typeInfoOf(old.typ)
    if own == nil or norm(own.name) == norm(target.name): continue
    var up = target
    var below = false
    while up != nil:
      if norm(up.name) == norm(own.name):
        below = true
        break
      up =
        if up.base.len == 0: nil
        elif up.base in t.types: t.types[up.base]
        else: t.foreignTypes.getOrDefault(up.base)
    if not below or assigns(body, k): continue
    let now = Sym(kind: old.kind, typ: target.typ, immutable: old.immutable,
      outName: "cython.cast(" & t.ex(c[2]) & ", " & old.outName & ")")
    result.add (k, (if k in t.scopes[^1]: t.scopes[^1][k] else: nil))
    t.scopes[^1][k] = now

proc restore(t: var Translator; held: Narrowed) =
  for i in countdown(held.high, 0):
    if held[i][1] == nil: t.scopes[^1].del held[i][0]
    else: t.scopes[^1][held[i][0]] = held[i][1]

proc ifStmt(t: var Translator; n: PNode; ind: int; tail: bool) =
  var prev: seq[PNode]
  proc guarded(t: var Translator; conds: seq[PNode]; last: PNode;
               depth: int) =
    var facts: seq[PNode]
    for c in conds: t.gcFacts(c, false, facts)
    if last != nil: t.gcFacts(last, true, facts)
    for f in facts: t.fn.gcGuards.add (renderTree(f, {renderNoComments}), depth)
  for i, br in n:
    if br.kind in {nkElifBranch, nkElifExpr}:
      t.checkCond(br[0])
      t.guarded(prev, br[0], t.scopes.len + 1)   # in the branch
      t.emit(ind, (if i == 0: "if " else: "elif ") & t.ex(br[0]) & ":")
      let held = t.narrow(br[0], br[1])
      t.branchBody(br[1], ind + 1, tail)
      t.restore(held)
      prev.add br[0]
    else:
      t.guarded(prev, nil, t.scopes.len + 1)
      t.emit(ind, "else:")
      t.branchBody(br[0], ind + 1, tail)
  if n.len == 1 and n[0].kind == nkElifBranch and lastStmt(n[0][1]).kind in
      {nkReturnStmt, nkRaiseStmt, nkBreakStmt, nkContinueStmt}:
    t.guarded(prev, nil, t.scopes.len)   # `if p.f == nil: return`

proc leaves(n: PNode; label: string; inner = false): bool =
  ## Whether a `break` in `n`, a block's body, leaves that block: one that
  ## names its `label`, or a bare one that no loop or block inside takes.
  case n.kind
  of nkBreakStmt:
    if n[0].kind == nkEmpty: not inner
    else: label.len > 0 and norm(identText(n[0])) == label
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkLambda, nkDo,
      nkTemplateDef, nkMacroDef:
    false
  of nkBlockStmt, nkBlockExpr:
    # (an inner block of the same name takes its breaks)
    if n[0].kind != nkEmpty and label.len > 0 and
        norm(identText(n[0])) == label:
      false
    else: leaves(n[1], label, true)
  else:
    let loop = n.kind in {nkWhileStmt, nkForStmt}
    for child in n:
      if leaves(child, label, inner or loop): return true
    false

proc flagName(t: var Translator; stem: string): string =
  ## A C flag of the proc, for leaving a block from inside a loop.
  var i = 0
  result = stem
  while result in t.fn.used:
    inc i
    result = stem & $i
  t.fn.used.incl result
  if t.fn.active: t.fn.decls.add Hoisted(name: result, typ: bintType)

proc emitAfter(t: var Translator; target: Target; ind: int) =
  for line in target.after: t.emit(ind, line)

proc loopStmt(t: var Translator; n: PNode; ind: int) =
  ## A `while` or `for`, as a target of `break` and `continue`.
  let target = Target(looped: true)
  t.fn.targets.add target
  if n.kind == nkWhileStmt:
    t.checkCond(n[0])
    t.emit(ind, "while " & t.ex(n[0]) & ":")
    t.stmtBlock(n[1], ind + 1)
  else:
    t.forStmt(n, ind)
  discard t.fn.targets.pop
  t.emitAfter(target, ind)

proc blockStmt(t: var Translator; n: PNode; ind: int; tail: bool) =
  ## `block:` and `block name:`. A block that no `break` leaves is its
  ## statements, in a scope of their own. One that a `break` leaves is
  ## `while True:` with a `break` at its end, so that Python's `break` is
  ## Nim's; from inside a loop of the block, a flag carries it out.
  let label = if n[0].kind == nkEmpty: "" else: norm(identText(n[0]))
  let target = Target(isBlock: true, label: label,
                      looped: leaves(n[1], label))
  t.fn.targets.add target
  let start = t.lines.len
  var inner = ind
  if target.looped:
    t.emit(ind, "while True:")
    inner = ind + 1
  let before = t.lines.len
  t.pushScope()
  if tail: t.tailStmt(n[1], inner) else: t.stmt(n[1], inner)
  t.popScope()
  discard t.fn.targets.pop
  if target.looped:
    let last = if t.lines.len > before: t.lines[^1].strip else: ""
    var ends = false
    for word in ["return", "raise", "break", "continue"]:
      if last == word or last.startsWith(word & " "): ends = true
    # (a last line further in is a branch's, not the block's)
    if not ends or t.lines[^1].len - last.len != inner * 4:
      t.emit(inner, "break")
    # (each time the block is entered, its flags are down)
    var inits: seq[string]
    for flag in [target.flag, target.skipFlag]:
      if flag.len > 0: inits.add repeat("    ", ind) & flag & " = False"
    for i, line in inits: t.lines.insert(line, start + i)
    t.emitAfter(target, ind)

proc breakStmt(t: var Translator; n: PNode; ind: int) =
  var at = -1
  if n[0].kind == nkEmpty:
    at = t.fn.targets.high   # the nearest loop or block
    if at >= 0 and not t.fn.targets[at].looped:
      # (a block that `leaves` did not see this in: none)
      at = -1
      for i in countdown(t.fn.targets.high, 0):
        if t.fn.targets[i].looped:
          at = i
          break
  else:
    let label = norm(identText(n[0]))
    for i in countdown(t.fn.targets.high, 0):
      if t.fn.targets[i].isBlock and t.fn.targets[i].label == label:
        at = i
        break
    if at < 0:
      t.fail(n, "no block named " & identText(n[0]) & " is around this break")
      return
  if at < 0:
    t.emit(ind, "break")
    return
  let target = t.fn.targets[at]
  var between: seq[Target]
  for i in at + 1 .. t.fn.targets.high:
    if t.fn.targets[i].looped: between.add t.fn.targets[i]
  if between.len == 0:
    t.emit(ind, "break")
    return
  if target.flag.len == 0:
    target.flag = t.flagName(
      if target.label.len > 0: "left_" & safeName(target.label) else: "left")
  t.emit(ind, target.flag & " = True")
  t.emit(ind, "break")
  let line = "if " & target.flag & ": break"
  for b in between:
    if line notin b.after: b.after.add line

proc continueStmt(t: var Translator; n: PNode; ind: int) =
  ## `continue`, which is the loop's: from a block written as a loop, a
  ## flag carries it out to the loop.
  var passed: seq[Target]
  for i in countdown(t.fn.targets.high, 0):
    if not t.fn.targets[i].isBlock: break
    if t.fn.targets[i].looped: passed.add t.fn.targets[i]
  if passed.len == 0:
    t.emit(ind, "continue")
    return
  let outer = passed[^1]
  if outer.skipFlag.len == 0: outer.skipFlag = t.flagName("skipped")
  t.emit(ind, outer.skipFlag & " = True")
  t.emit(ind, "break")
  for i, b in passed:
    let line = "if " & outer.skipFlag &
      (if i == passed.high: ": continue" else: ": break")
    if line notin b.after: b.after.add line

proc plainStmt(t: var Translator; n: PNode; ind: int)

proc blockValue(t: var Translator; n: PNode; ind: int): bool =
  ## `let v = block: ...`, `v = block: ...` and `return block: ...`: the
  ## block's statements, then the statement with the block's last
  ## expression for its value. What the block declares ends with it; what
  ## the statement declares does not.
  var at = -1   # the son of `n` that holds the value
  var holder = n
  case n.kind
  of nkVarSection, nkLetSection:
    if n.len == 1 and n[0].kind == nkIdentDefs:
      holder = n[0]
      at = holder.len - 1
  of nkAsgn: at = 1
  of nkReturnStmt, nkDiscardStmt: at = 0
  else: discard
  if at < 0 or holder[at].kind notin {nkBlockStmt, nkBlockExpr}: return false
  let blk = holder[at]
  let label = if blk[0].kind == nkEmpty: "" else: norm(identText(blk[0]))
  if leaves(blk[1], label):
    t.fail(blk, "a block that is a value can't be left by `break`")
    return true
  let body =
    if blk[1].kind in {nkStmtList, nkStmtListExpr}: blk[1].sons else: @[blk[1]]
  if body.len == 0:
    t.fail(blk, "a block that is a value needs an expression at its end")
    return true
  t.pushScope()
  for i in 0 ..< body.len - 1: t.stmt(body[i], ind)
  let rewritten = copyTree(n)
  (if holder == n: rewritten else: rewritten[0])[at] = body[^1]
  t.stmt(rewritten, ind)
  # (the names that the statement declares are the block's owner's)
  var kept: seq[(string, Sym)]
  if n.kind in {nkVarSection, nkLetSection}:
    for i in 0 ..< holder.len - 2:
      var name = holder[i]
      while name.kind in {nkPragmaExpr, nkPostfix} and name.len > 0:
        name = if name.kind == nkPostfix: name[1] else: name[0]
      if name.kind == nkIdent:
        let k = norm(name.ident.s)
        if k in t.scopes[^1]:
          kept.add (k, t.scopes[^1][k])
          t.scopes[^1].del k
  t.popScope()
  for (k, sym) in kept: t.scopes[^1][k] = sym
  true

proc stmt(t: var Translator; n: PNode; ind: int) =
  # (the values that may be a call of a proc with a `var` parameter of a
  # Python type, which stores into the caller's variable first: the whole
  # value of the statement)
  let savedOk = t.fn.outOk
  let savedInd = t.fn.stmtInd
  t.fn.stmtInd = ind
  t.fn.outOk = @[]
  case n.kind
  of nkAsgn: t.fn.outOk.add n[1]
  of nkReturnStmt, nkDiscardStmt:
    if n[0].kind == nkAsgn: t.fn.outOk.add n[0][1]
    elif n[0].kind != nkEmpty: t.fn.outOk.add n[0]
  of nkVarSection, nkLetSection:
    for d in n:
      if d.kind in {nkIdentDefs, nkVarTuple}: t.fn.outOk.add d[^1]
  of nkCall, nkCommand: t.fn.outOk.add n
  else: discard
  defer:
    t.fn.outOk = savedOk
    t.fn.stmtInd = savedInd
  case n.kind
  of nkVarSection, nkLetSection, nkAsgn, nkReturnStmt, nkDiscardStmt:
    if not t.blockValue(n, ind): t.plainStmt(n, ind)
  else: t.plainStmt(n, ind)

proc plainStmt(t: var Translator; n: PNode; ind: int) =
  case n.kind
  of nkStmtList, nkStmtListExpr: t.stmtSeq(n.sons, ind, tail = false)
  of nkEmpty: discard
  of nkCommentStmt:
    for line in n.comment.splitLines:
      t.emit(ind, ("# " & line).strip(leading = false))
  of nkVarSection, nkLetSection, nkConstSection: t.varSection(n, ind)
  of nkStaticStmt: t.staticStmt(n)
  of nkAsgn:
    t.checkAssignable(n[0])
    let lt = t.typeOfExpr(n[0])
    let setter = t.setterOf(n[0])
    if setter != nil:
      t.noteSym(n, setter, "property setter " & setter.outName)
      t.fn.skip.add n[0]   # the getter is not called
    if n[0].kind in {nkPar, nkTupleConstr} and t.pyValue(n[1]):
      t.note(n, @["Exception"], "unpacking a Python value")
    t.fn.gcOk.add n[0]   # assigned, not read
    if setter != nil and setter.info != nil and
        isClass(t.typeOfExpr(n[0][0])):
      # Nim's static dispatch: the setter's cdef function
      let twin = t.twinOf(setter, [n[1]])
      if twin.len > 0:
        t.emit(ind, twin & "(" & t.ex(n[0][0]) & ", " &
          t.argList([n[1]], setter.params, setter) & ")")
        return
    proc calls(t: var Translator; n: PNode): bool =
      ## (whether `n` calls a proc: a conversion is none)
      if n.kind in {nkCall, nkCommand, nkCallStrLit} and n.len > 0 and
          not t.namesType(n[0]):
        return true
      for i in 0 ..< n.safeLen:
        if t.calls(n[i]): return true
    var target = n[0]
    if target.kind == nkBracketExpr and target.len == 2 and
        not (target[1].kind == nkInfix and identText(target[1][0]) in ["..", "..<", "..^", "..<^"]) and
        t.fn.active and t.calls(target[1]) and t.calls(n[1]):
      # (`a[f()] = g()`: the index first, as Nim's order is; Python's
      # assignment computes its value first)
      let it = t.typeOfExpr(target[1])
      let tmp = "_ix" & $t.fn.tmpCounter
      inc t.fn.tmpCounter
      let held = t.declareLocal(tmp, if it != nil and t.spellable(it): it else: nil).outName
      t.emit(ind, held & " = " & t.ex(target[1]))
      target = copyTree(target)
      target[1] = newIdentNode(PIdent(s: tmp), target[1].info)
    let lhs = t.ex(target)
    let rhs = n[1]
    if rhs.kind in nkCallKinds and rhs.len == 3 and rhs[0].kind == nkIdent and
        norm(identText(rhs[0])) in ["bitand", "bitor", "bitxor"] and
        t.ex(rhs[1]) == lhs:
      # `x = bitor(x, y)` is Python's `x |= y`
      let op = case norm(identText(rhs[0]))
        of "bitand": "&="
        of "bitor": "|="
        else: "^="
      t.emit(ind, lhs & " " & op & " " & t.ex(rhs[2]))
    elif rhs.kind == nkInfix and identText(rhs[0]) in ["and", "or", "xor"] and
        t.isBitwise(rhs) and t.ex(rhs[1]) == lhs:
      # `x = x or y` on integers is Python's `x |= y`
      let op = case identText(rhs[0])
        of "and": "&="
        of "or": "|="
        else: "^="
      t.emit(ind, lhs & " " & op & " " & t.ex(rhs[2]))
    elif t.fn.lentRet and n[0].kind == nkIdent and norm(identText(n[0])) == "result":
      t.checkBorrow(rhs)   # what a `lent` proc returns: a location
      t.emit(ind, lhs & " = " & t.ex(rhs, lt))
    elif isCSeq(lt) and n[0].kind in {nkIdent, nkAccQuoted} and
        (let s = t.lookup(identText(n[0])); s != nil and s.kind == syParam and
         s.typ != nil and s.typ.byRef):
      # a `var seq` parameter: the caller's seq takes the value's items
      t.emit(ind, t.seqHelper(lt, "assign") & "(" & lhs & ", " & t.ex(rhs, lt) & ")")
    elif n[0].kind in {nkIdent, nkAccQuoted} and
        (let s = t.lookup(identText(n[0])); s != nil and s.cursor):
      t.emit(ind, lhs & " = " & t.ex(rhs, lt))   # (a cursor borrows: no copy)
    else:
      var code = t.copied(rhs, t.ex(rhs, lt), lt)
      if n[0].kind in {nkIdent, nkAccQuoted} and
          (let s = t.lookup(identText(n[0])); s != nil and s.kind == syVar and
           t.ownedSym(n[0]) != nil):
        code = t.seqInto(lhs, lt, code)   # (into its own memory)
      t.emit(ind, lhs & " = " & code)
  of nkInfix:
    let op = identText(n[0])
    if op in augOps:
      t.checkAssignable(n[1])
      let setter = t.setterOf(n[1])
      if setter != nil:
        t.noteSym(n, setter, "property setter " & setter.outName)
      if t.pyValue(n[1]) or t.pyValue(n[2]):
        t.note(n, @["Exception"], "`" & op & "` on a Python value")
      if op == "+=" and (isText(n[1], t.typeOfExpr(n[1])) or
          isText(n[2], t.typeOfExpr(n[2]))):
        t.fail(n, "strings are appended with `&=`, not `+=`")
      if op == "&=" and isCSeq(t.typeOfExpr(n[1])):
        let st = t.typeOfExpr(n[1])
        if isCSeq(t.typeOfExpr(n[2])):
          t.emit(ind, t.seqHelper(st, "extend") & "(" & t.ex(n[1]) & ", " & t.ex(n[2]) & ")")
        else:
          t.emit(ind, t.seqHelper(st, "add") & "(" & t.ex(n[1]) & ", " &
            t.ex(n[2], stripConst(st).elem) & ")")
        return
      if op == "/=" and t.cValue(n[1]) and t.cValue(n[2]):
        # (C's `/`, as `/` is: `inf` or `nan`, not ZeroDivisionError)
        var r = t.exPrec(n[2], 0, t.typeOfExpr(n[1]))
        let rt = t.typeOfExpr(n[2])
        if rt != nil and rt.isInt: r = "cython.cast(cython.double, " & r & ")"
        t.emit(ind, t.ex(n[1]) & " = cython.cdiv(" & t.ex(n[1]) & ", " & r & ")")
        return
      t.emit(ind, t.ex(n[1]) & " " & augOps[op] & " " &
        (if op == "&=": t.strPart(n[2]) else: t.ex(n[2])))
    else:
      t.checkDiscard(n)
      t.emit(ind, t.ex(n))
  of nkCall, nkCommand: t.callStmt(n, ind)
  of nkDiscardStmt:
    if n[0].kind == nkEmpty: t.emit(ind, "pass")
    else:
      let code = t.ex(n[0])
      if code.len > 0 and code notin t.fn.outTemps: t.emit(ind, code)
  of nkIfStmt: t.ifStmt(n, ind, tail = false)
  of nkWhileStmt, nkForStmt: t.loopStmt(n, ind)
  of nkCaseStmt: t.caseStmt(n, ind)
  of nkBlockStmt: t.blockStmt(n, ind, tail = false)
  of nkBreakStmt: t.breakStmt(n, ind)
  of nkContinueStmt: t.continueStmt(n, ind)
  of nkReturnStmt:
    if n[0].kind == nkEmpty:
      t.emit(ind, t.returning(if t.fn.usesResult: "result" else: ""))
    elif n[0].kind == nkAsgn:   # `return x` in a proc with result
      t.emit(ind, t.returning(t.returned(n[0][1], t.ex(n[0][1], t.fn.ret))))
    else:
      t.emit(ind, t.returning(t.returned(n[0], t.ex(n[0], t.fn.ret))))
  of nkRaiseStmt:
    if n[0].kind == nkEmpty:
      # re-raises what the enclosing `except` handles
      let handled = if t.fn.handling.len > 0: t.fn.handling[^1] else: @["*"]
      t.note(n, (if "*" in handled: @["BaseException"] else: handled),
        "a raise")
      t.emit(ind, "raise")
    else:
      var e = n[0]
      if e.kind == nkInfix and identText(e[0]) == "from": e = e[1]
      var name = "Exception"
      if e.kind in nkCallKinds and e[0].kind in {nkIdent, nkAccQuoted,
          nkDotExpr}:
        let s = t.calleeSym(e)
        if norm(identText(e[0])) == "newexception" and e.len > 1:
          name = t.excName(e[1])
          t.fn.skip.add e   # building the exception is not counted
        elif s != nil and s.kind in {syProc, syMethod}:
          # an exception built by a proc: its class
          name = if isClass(s.typ): stripConst(s.typ).pyName else: "Exception"
        else:
          name = t.excName(e[0])
          t.fn.skip.add e
      elif e.kind in {nkIdent, nkAccQuoted, nkDotExpr}:
        let ty = t.typeOfExpr(e)
        name =
          if t.namesType(e): t.excName(e)
          elif isClass(ty): stripConst(ty).pyName
          else: "Exception"
      t.note(n, @[name], "a raise")
      if n[0].kind == nkInfix and identText(n[0][0]) == "from":
        t.emit(ind, "raise " & t.ex(n[0][1]) & " from " & t.ex(n[0][2]))
      else: t.emit(ind, "raise " & t.ex(n[0]))
  of nkYieldStmt:
    if n[0].kind == nkEmpty: t.emit(ind, "yield")
    else: t.emit(ind, "yield " & t.ex(n[0]))
  of nkTryStmt:
    # what the `except` branches handle, for the body's effects
    var caught: seq[string]
    var branches: seq[seq[string]]
    for br in n.sons[1..^1]:
      if br.kind != nkExceptBranch: continue
      var names: seq[string]
      if br.len == 1: names.add "*"
      for e in br.sons[0..^2]:
        let what = if e.kind == nkInfix and identText(e[0]) == "as": e[1]
                   else: e
        # `except (A, B):`; anything but names catches nothing known
        for c in (if what.kind in {nkPar, nkTupleConstr}: what.sons
                  else: @[what]):
          if c.kind in {nkIdent, nkAccQuoted, nkDotExpr}:
            names.add t.excName(c)
      caught.add names
      branches.add names
    t.emit(ind, "try:")
    t.fn.catching.add caught
    t.stmtBlock(n[0], ind + 1)
    discard t.fn.catching.pop
    var bi = 0
    for br in n.sons[1..^1]:
      if br.kind == nkExceptBranch:
        t.fn.handling.add branches[bi]
        inc bi
        if br.len == 1:
          t.emit(ind, "except:")
        else:
          var asName = ""
          var excs: seq[string]
          for e in br.sons[0..^2]:
            if e.kind == nkInfix and identText(e[0]) == "as":
              excs.add t.ex(e[1])
              asName = t.declareLocalUntypedName(identText(e[2]))
            else:
              excs.add t.ex(e)
          let what = if excs.len == 1: excs[0] else: "(" & excs.join(", ") & ")"
          t.emit(ind, "except " & what &
            (if asName.len > 0: " as " & asName else: "") & ":")
        t.stmtBlock(br[^1], ind + 1)
        discard t.fn.handling.pop
      elif br.kind == nkFinally:
        t.emit(ind, "finally:")
        t.stmtBlock(br[0], ind + 1)
  of nkPragma: discard
  of nkPragmaBlock: t.castBlock(n, ind, tail = false)
  of nkProcDef, nkFuncDef, nkIteratorDef:
    # a nested function (closure); always a plain Python def
    t.lastProc = nil
    t.collectProc(n, initTable[string, PNode](), nested = true)
    let info = t.lastProc
    if info != nil:
      info.flavor = pfDef
      info.noexcept = false   # a Python function reports its errors
      info.decorators = info.decorators.filterIt(it notin
        ["@cython.cfunc", "@cython.exceptval(check=False)"])
      let s = info.sym
      t.scopes[^1][norm(info.name)] = s
      let savedFn = t.fn
      let savedScopes = t.scopes
      t.emitProc(info, ind)
      t.fn = savedFn
      t.scopes = savedScopes
      t.scopes[^1][norm(info.name)] = s
  of nkMethodDef:
    t.fail(n, "nested methods are unsupported")
  of nkTypeSection:
    t.fail(n, "local type sections are unsupported")
  of nkImportStmt, nkFromStmt:
    # a local (Python) import stays where it is
    let before = t.pyImports.len
    t.collectImport(n)
    for line in t.pyImports[before..^1]: t.emit(ind, line)
    t.pyImports.setLen(before)
  else:
    if n.kind in {nkNilLit, nkCharLit..nkFloat128Lit, nkCallStrLit} and t.fn.active:
      # e.g. the last expression of an `auto` proc, which is not returned
      t.fail(n, "this value is discarded; `return` it, or give the proc " &
        "a return type other than `auto` so its last expression is returned")
    elif isExprNode(n):
      t.checkDiscard(n)
      let code = t.ex(n)
      # (not of a call that stored into its `var` arguments already)
      if code.len > 0 and code notin t.fn.outTemps: t.emit(ind, code)
    else: t.fail(n, "unsupported statement: " & $n.kind)

proc isStatementCall(t: var Translator; n: PNode): bool =
  ## Whether a call in tail position is a plain statement (void call).
  if n.kind notin {nkCall, nkCommand}: return false
  if n[^1].kind == nkStmtList: return true   # `releaseGil:`, `with x:` ...
  let callee = n[0]
  if callee.kind == nkDotExpr:
    # A method of the receiver's class decides, whatever its name: `g.add(x)`
    # on a class with an `add` that returns something is a value.
    let ti = t.typeInfoOf(t.typeOfExpr(callee[0]))
    let m = if ti != nil: t.memberOf(ti, identText(callee[1])) else: nil
    if m != nil and m.kind in {syProc, syMethod}: return m.typ == nil
    let (_, g) = t.ufcsProc(t.typeOfExpr(callee[0]), identText(callee[1]))
    if g != nil: return g.typ == nil
  let name = if callee.kind == nkDotExpr: identText(callee[1])
             else: identText(callee)
  if norm(name) in ["echo", "inc", "dec", "add", "assert", "doassert", "incl",
                    "excl"]:
    return true
  let s =
    if callee.kind == nkDotExpr: t.lookup(name)
    else: t.plainCallProc(name, n.sons[1..^1])
  s != nil and s.kind in {syProc, syMethod} and s.typ == nil

proc castBlock(t: var Translator; n: PNode; ind: int; tail: bool) =
  ## `{.cast(raises: [...]).}: body`, Nim's way to vouch for what `body`
  ## raises: its effects are taken to be the listed ones.
  let pr = n[0]
  if pr.len == 1 and pr[0].kind == nkCast and pr[0].len == 2 and
      pr[0][1].kind == nkExprColonExpr and
      norm(identText(pr[0][1][0])) == "raises" and
      pr[0][1][1].kind == nkBracket:
    let listed = pr[0][1][1].sons.mapIt(t.excName(it))
    if listed.len > 0: t.note(n, listed, "the {.cast(raises).} block")
    inc t.fn.muted
    if tail: t.tailStmt(n[1], ind) else: t.stmt(n[1], ind)
    dec t.fn.muted
  else:
    t.fail(n, "the only pragma block supported is {.cast(raises: [...]).}:")

proc returning(t: Translator; value: string): string =
  ## `return value`, with the new values of the proc's `var` parameters of
  ## Python types, which its callers store.
  if t.fn.outs.len == 0:
    return if value.len > 0: "return " & value else: "return"
  let all = (if value.len > 0: @[value] else: @[]) & t.fn.outs
  "return " & (if all.len == 1: all[0] else: "(" & all.join(", ") & ")")

proc outsRet(t: var Translator; info: ProcInfo): string =
  ## What a proc with `var` parameters of Python types returns, to Cython:
  ## a tuple of its result and their values, or the one value.
  if info.ret == nil and info.outs.len == 1:
    pyAnn(info.params[info.outs[0]].typ)
  else: "tuple"

proc tailStmt(t: var Translator; n: PNode; ind: int) =
  ## A statement in tail position of a proc with a return value: Nim uses
  ## the value of a trailing expression (also through if/case/block).
  case n.kind
  of nkStmtList, nkStmtListExpr:
    if n.kind == nkStmtListExpr and n.len == 1 and
        n[0].kind in {nkIfExpr, nkIfStmt} and
        n[0].sons.allIt(it.kind in {nkElifExpr, nkElseExpr}):
      # `(if c: a else: b)` as a value: a conditional expression
      t.emit(ind, t.returning(t.ex(n, t.fn.ret)))
      return
    t.stmtSeq(n.sons, ind, tail = true)
  of nkIfStmt: t.ifStmt(n, ind, tail = true)
  of nkCaseStmt: t.caseStmt(n, ind, tail = true)
  of nkPragmaBlock: t.castBlock(n, ind, tail = true)
  of nkBlockStmt: t.blockStmt(n, ind, tail = true)
  else:
    if isExprNode(n) and not t.isStatementCall(n):
      let saved = t.fn.outOk
      t.fn.outOk = @[n]
      t.fn.stmtInd = ind
      t.emit(ind, t.returning(t.returned(n, t.ex(n, t.fn.ret))))
      t.fn.outOk = saved
    else:
      t.stmt(n, ind)

# ---------------------------------------------------------------------------
# procs

proc mentionsResult(n: PNode): bool =
  if n.kind in {nkIdent, nkAccQuoted}: return norm(identText(n)) == "result"
  if n.kind in {nkProcDef, nkFuncDef, nkMethodDef, nkLambda, nkIteratorDef}:
    return false
  if n.kind in {nkSym, nkEmpty, nkNilLit} or n.kind in nkLiterals: return false
  for c in n:
    if mentionsResult(c): return true

proc pxdSignature(t: var Translator; info: ProcInfo): string =
  var params: seq[string]
  for i, p in info.params:
    if info.isMethod and i == 0 and not info.isStatic:
      params.add "self"
      continue
    var d = if p.typ != nil: cDecl(p.typ, safeName(p.name)) else: safeName(p.name)
    if p.default.kind != nkEmpty: d.add "=*"
    params.add d
  let name = info.name & "(" & params.join(", ") & ")"
  result = $info.flavor & " " & (if info.inline: "inline " else: "") &
    (if info.autoRet: name
     elif info.outs.len > 0: t.outsRet(info) & " " & name
     elif info.ret == nil: cDecl(voidType, name)
     else: cDecl(info.ret, name))
  if info.exceptval != nil: result.add t.exceptSpec(info, true)
  elif info.noexcept: result.add " noexcept"
  if info.nogil: result.add " nogil"
  if info.withGil: result.add " with gil"

proc cnameSuffix(e: Extern): string =
  if e.cname.len > 0: " " & strLit(e.cname) else: ""

proc externProcDecl(t: var Translator; info: ProcInfo; blockNogil: bool): string =
  ## `const char *avfilter_pad_get_name(const AVFilterPad *pads, int index)`
  var params: seq[string]
  for p in info.params:
    params.add(if p.typ != nil: cDecl(p.typ, safeName(p.name))
               else: safeName(p.name))
  if info.varargs: params.add "..."
  let ret = if info.borrowed: newPtr(newNamed("PyObject"))   # (cast as called)
            elif info.ret != nil: info.ret else: voidType
  result = cDecl(ret, info.name & cnameSuffix(info.extern) & "(" &
    params.join(", ") & ")")
  if info.borrowed: result.add " except NULL"
  elif info.exceptval != nil: result.add t.exceptSpec(info, true)
  elif info.noexcept: result.add " noexcept"
  if info.nogil and not blockNogil: result.add " nogil"

proc enumItems(t: var Translator; ti: TypeInfo): seq[string] =
  for f in ti.node[2].sons[1..^1]:
    let nameNode = if f.kind == nkEnumFieldDef: f[0] else: f
    let nd = nameDef(nameNode)
    var line = nd.name
    let cn = strPragma(nd.pragmas, "importc")
    if cn.len > 0 and cn != nd.name: line.add " " & strLit(cn)
    if f.kind == nkEnumFieldDef:
      # (`a = (2, "A")` and `a = "A"`: its number, if any; its string is
      # what `$` gives, not C's)
      var v = f[1]
      if v.kind in {nkPar, nkTupleConstr} and v.len == 2 and
          v[1].kind in {nkStrLit..nkTripleStrLit}:
        v = v[0]
      if v.kind notin {nkStrLit..nkTripleStrLit}: line.add " = " & t.ex(v)
    result.add "    " & line

proc structFields(t: var Translator; ti: TypeInfo): seq[string] =
  for k, f in ti.fields: result.add "    " & cDecl(f.typ, f.outName)
  if ti.fields.len == 0: result.add "    pass"

proc externTypeDecl(t: var Translator; ti: TypeInfo): seq[string] =
  let e = ti.extern
  let head = ti.name & cnameSuffix(e)
  case ti.kind
  of okStruct:
    let kw = if e.keyword.len > 0: e.keyword else: "ctypedef struct"
    result.add kw & " " & head & ":"
    result.add t.structFields(ti)
  of okEnum:
    if ti.anonymous:
      result.add (if ti.cpdefEnum: "cpdef enum:" else: "enum:")
    else:
      let kw = if e.keyword.len > 0: e.keyword else: "ctypedef enum"
      result.add (if ti.cpdefEnum: "cpdef " & e.keyword else: kw) & " " & head & ":"
    result.add t.enumItems(ti)
  of okAlias:
    if "incompleteenum" in ti.pragmas.mapIt(pragmaKey(it)):
      # an enum declared without its values
      let kw = if e.keyword.len > 0: e.keyword else: "ctypedef enum"
      result.add kw & " " & head & ":"
      result.add "    pass"
      return
    let target = if ti.typ.base != nil: ti.typ.base else: ti.typ
    result.add "ctypedef " & cDecl(target, head)
  of okClass: discard

proc externBlocks(t: var Translator): seq[string] =
  ## Consecutive imported declarations from one header share a block; the
  ## block is `nogil` when every function in it is.
  var i = 0
  while i < t.externs.len:
    var j = i
    while j < t.externs.len and t.externs[j].header == t.externs[i].header and
        t.externs[j].verbatim == t.externs[i].verbatim:
      inc j
    let items = t.externs[i..<j]
    let procs = items.filterIt(it.kind == eiProc)
    let blockNogil = procs.len > 0 and procs.allIt(it.info.nogil)
    let header = if items[0].header.len > 0: strLit(items[0].header) else: "*"
    if result.len > 0: result.add ""
    result.add "cdef extern from " & header & (if blockNogil: " nogil:" else: ":")
    if items[0].verbatim.len > 0:
      result.add "    \"\"\""
      for line in items[0].verbatim.strip(leading = false).splitLines:
        result.add(if line.len > 0: "    " & line else: "")
      result.add "    \"\"\""
    for k, it in items:
      var decl: seq[string]
      case it.kind
      of eiType: decl = t.externTypeDecl(it.ti)
      of eiProc: decl = @[t.externProcDecl(it.info, blockNogil)]
      of eiVar:
        let e = Extern(cname: it.v.cname)
        decl = @[cDecl(it.v.typ, it.v.name & cnameSuffix(e))]
      # A blank line between multi-line declarations keeps blocks readable.
      if k > 0 and (decl.len > 1 or items[k-1].kind == eiType): result.add ""
      for line in decl: result.add "    " & line
    i = j

proc docType(ty: CyType): string =
  ## How Python code sees a value of type `ty`, for a docstring's `:type:`;
  ## "" when that says nothing (`object`) or has no Python form (pointers).
  let base = stripConst(ty)
  case base.kind
  of tkPy, tkClass:
    let ann = pyAnn(base)
    if ann == "object" or ann.startsWith("object |"): "" else: ann
  of tkPrim, tkNamed:
    if base == boolType or base == bintType: "bool"
    elif base.isFloat: "float"
    elif base.isInt: "int"
    else: ""
  else: ""

proc inPxd(t: Translator; info: ProcInfo): bool =
  ## Whether the .pxd declares `info`'s signature too.
  if info.flavor == pfDef or info.extern != nil: return false
  if info.isMethod:
    let owner = t.types.getOrDefault(info.owner)
    owner != nil and owner.exported and not owner.pyclass
  else: info.exported and not info.inline

proc annotation(t: Translator; info: ProcInfo; ty: CyType): string =
  if t.inPxd(info): declaredAnn(ty) else: pyAnn(ty)

proc strPart(t: var Translator; n: PNode): string =
  ## `n` where Nim joins it to a string: a C `char` is a one-character
  ## str, of its code 0 .. 255 (as nimc makes it); else `n` itself.
  if not isCChar(t.typeOfExpr(n)): return t.ex(n)
  if n.kind == nkCharLit: return strLit($char(n.intVal))
  let inner =
    if n.kind in {nkCall, nkCommand} and n.len == 2 and
        n[0].kind == nkIdent and norm(identText(n[0])) == "chr": t.ex(n[1])
    else: t.ex(n)
  "chr(cython.cast(cython.uchar, " & inner & "))"

proc evaluatedOnce(t: var Translator; n: PNode): PNode =
  ## The part of a default value whose result Nim makes again at each call
  ## and Python makes once, as the function is defined: a call (not a
  ## conversion), or a mutable object (an object, list, dict, set or
  ## bytearray). nil when there is none.
  case n.kind
  of nkCall, nkCommand, nkCallStrLit:
    var called = false
    if n.kind != nkCallStrLit and t.folded(n, called)[0]:
      return nil   # (a constant: `chr(250)`, `ord('a') + 1`)
    if n.len == 0 or not t.namesType(n[0]): return n
    let ty = t.resolveType(n[0])
    if ty != nil and (ty.kind == tkClass or ty.kind == tkPy and
        ty.pyName in ["list", "dict", "set", "bytearray"]):
      return n
    for i in 1 ..< n.len:
      let inner = t.evaluatedOnce(n[i])
      if inner != nil: return inner
  of nkObjConstr: return n
  of nkDotExpr:
    if t.dotConversion(n) != nil: return t.evaluatedOnce(n[0])
  else:
    for i in 0 ..< n.safeLen:
      let inner = t.evaluatedOnce(n[i])
      if inner != nil: return inner

proc pySeqDefault(t: var Translator; n: PNode; ty: CyType): string =
  ## A `seq` default of a `def` function, as the Python list its call
  ## converts: `@[]` is `[]`, `@[1, 2]` is `[1, 2]`.
  var lit = n
  if lit.kind == nkPrefix and identText(lit[0]) == "@": lit = lit[1]
  if lit.kind != nkBracket:
    t.fail(n, "a `def` proc's default `seq` must be written `@[...]`")
    return "[]"
  var items: seq[string]
  for item in lit: items.add t.ex(item, ty.elem)
  "[" & items.join(", ") & "]"

proc paramCode(t: var Translator; info: ProcInfo; p: Param; i: int): string =
  case p.kind
  of pkKwOnly: return "*"
  of pkPosOnly: return "/"
  of pkVarargs:
    return "*" & safeName(p.name) & (if p.typ != nil: ": " & pyAnn(p.typ) else: "")
  of pkKwargs: return "**" & safeName(p.name)
  of pkNormal: discard
  result = safeName(p.name)
  if info.isMethod and i == 0 and not info.isStatic: return
  if info.flavor == pfDef and isCSeq(p.typ):
    discard   # (a Python object, which the cdef function's call converts)
  elif p.typ != nil:
    if info.flavor == pfCdef and not t.inPxd(info) and
        p.typ.kind == tkClass and not p.typ.orNone:
      # A Nim `ref` may be nil. Declared in the .pxd, `C x` takes None
      # too; a bare `x: C` annotation in the .py would reject it.
      result.add ": " & pyAnn(orNoneOf(p.typ))
    else:
      result.add ": " & t.annotation(info, p.typ)
  if p.default.kind != nkEmpty:
    let once = t.evaluatedOnce(p.default)
    if once != nil:
      t.fail(once, "a default value that Python would make once, when the " &
        "function is defined, not at each call as Nim does; give the " &
        "parameter a constant default (or none) and make the value in the body")
    if info.flavor == pfDef and isCSeq(p.typ):
      result.add " = " & t.pySeqDefault(p.default, p.typ)
    else:
      result.add (if p.typ != nil: " = " else: "=") & t.ex(p.default, p.typ)

proc emitProc(t: var Translator; info: ProcInfo; ind: int) =
  let n = info.node
  var body = n[6]
  t.fn = FnState(active: true, ret: info.ret, body: body,
    lentRet: info.lentRet)
  t.pushScope()
  t.fn.paramDepth = t.scopes.len
  var params: seq[string]
  inc t.fn.muted   # default values are not the body's effects
  for i, p in info.params:
    if p.kind in {pkNormal, pkVarargs, pkKwargs}:
      let s = Sym(kind: syParam, outName: safeName(p.name), typ: p.typ,
        sink: p.sink)
      t.scopes[^1][norm(p.name)] = s
      while t.fn.paramSyms.len < i: t.fn.paramSyms.add nil
      t.fn.paramSyms.add s
      t.fn.used.incl s.outName
      t.fn.decls.add Hoisted(name: s.outName, typ: nil, origin: norm(p.name))
    params.add t.paramCode(info, p, i)
  dec t.fn.muted
  if info.ret != nil and mentionsResult(body):
    t.fn.usesResult = true
    t.fn.used.incl "result"
  for i in info.outs: t.fn.outs.add safeName(info.params[i].name)
  if info.outs.len > 0:
    # (its new values are given back by `return`, made before a `finally`
    # runs: a change there would be lost)
    let names = info.outs.mapIt(norm(info.params[it].name))
    let late = lateChange(n[6], names, false)
    if late != nil:
      t.fail(late, "a `var` parameter of a Python type changed in a " &
        "`finally` or `defer` is not done yet: its value is given back " &
        "before they run")

  # Docstring: a leading `##` comment in the body.
  var doc = ""
  var stmts: seq[PNode]
  if body.kind == nkStmtList:
    stmts = body.sons
    if stmts.len > 0 and stmts[0].kind == nkCommentStmt:
      doc = stmts[0].comment
      stmts = stmts[1..^1]
  elif body.kind != nkEmpty:
    stmts = @[body]

  let implicitReturn = info.ret != nil and not info.autoRet and
    not t.fn.usesResult and not info.isIter
  let saved = move t.lines
  t.lines = @[]
  if info.twin.len > 0:
    # Python's method: the cdef function of its body, which Nim calls
    t.fn.usesResult = false
    var args: seq[string]
    for p in info.params:
      args.add(if isCSeq(p.typ): t.seqHelper(p.typ, "of") & "(" & safeName(p.name) & ")"
               else: safeName(p.name))
    var call = info.twin & "(" & args.join(", ") & ")"
    if isCSeq(info.ret): call = t.seqHelper(info.ret, "list") & "(" & call & ")"
    t.emit(ind + 1, (if info.ret == nil and not info.autoRet: call
                     else: "return " & call))
  else:
    t.stmtSeq(stmts, ind + 1, tail = implicitReturn)
    if t.fn.usesResult and (stmts.len == 0 or lastStmt(n[6]).kind != nkReturnStmt):
      t.emit(ind + 1, t.returning("result"))
    elif t.fn.outs.len > 0 and info.ret == nil and
        (stmts.len == 0 or lastStmt(n[6]).kind != nkReturnStmt):
      t.emit(ind + 1, t.returning(""))   # (what its `var` parameters hold)
  var bodyLines = move t.lines
  t.lines = saved

  for d in info.decorators: t.emit(ind, d)
  var retAnn = ""
  if info.outs.len > 0: retAnn = " -> " & t.outsRet(info)
  elif info.ret != nil:
    # On a `def`, Cython uses a return annotation only to convert the value:
    # callers still see a Python object. A C type is kept (it is what makes
    # a `bool` proc return True/False); a Python type would add nothing but
    # a runtime type check, so it is left out. (A Python value naming the
    # type, `Discard` from a `py/` import, is no type to Cython: it checks
    # nothing, and the annotation documents the signature.)
    let r = stripConst(info.ret)
    if info.flavor != pfDef or r.kind notin {tkPy, tkClass} or
        norm(r.pyName) in t.pyValues:
      retAnn = " -> " & t.annotation(info, info.ret)
  elif info.flavor != pfDef and not info.autoRet: retAnn = " -> cython.void"
  let header = "def " & info.sym.outName & "(" & params.join(", ") & ")" &
    retAnn & ":"
  if header.len + 4 * ind <= 88:
    t.emit(ind, header)
  else:
    t.emit(ind, "def " & info.sym.outName & "(")
    for p in params: t.emit(ind + 1, p & ",")
    t.emit(ind, ")" & retAnn & ":")
  let owner = if info.isMethod: t.types.getOrDefault(info.owner) else: nil
  if doc.len > 0 and info.name in slotOnlyDocs and owner != nil and
      not owner.pyclass:
    t.slotDocs = true   # see `slotDocsPragma`
  if info.isTwin: doc = ""   # (the Python method's)
  if doc.len > 0:
    # A documented property says what it returns: `:type:`, from its return
    # type, unless the comment already has one.
    var text = doc
    if info.isProperty and not info.isSetter and info.ret != nil:
      let ty = docType(info.ret)
      let at = doc.find(":type:")
      if at < 0:
        if ty.len > 0: text = doc.strip & "\n\n:type: " & ty
      elif ty.len > 0:
        # A hand-written `:type:` may say more than the return type
        # (`Literal[...]`), but not disagree with it about `None`.
        let written = doc[at + 6 .. ^1].splitLines[0]
        if ("None" in written) != ty.endsWith(" | None"):
          t.fail(info.node, "the doc comment says `:type:" & written &
            "` but the return type is `" & ty & "`: they disagree about None")
    t.lines.add docstring(text, repeat("    ", ind + 1))
  # Peephole: the first assignment to a typed local (or `result`) carries
  # its declaration, `x: T = value`, instead of a bare declaration at the top
  # that a later line fills in. Only a statement of the body itself
  # qualifies, not one nested in a block, and only when no earlier line
  # mentions the name.
  var declType: OrderedTable[string, string]
  if t.fn.usesResult: declType["result"] = pyAnn(info.ret)
  for h in t.fn.decls:
    if h.typ != nil and stripConst(h.typ).kind != tkArray:
      declType[h.name] = pyAnn(h.typ)
  proc words(line: string): seq[string] =
    var cur = ""
    for ch in line:
      if ch in IdentChars: cur.add ch
      elif cur.len > 0:
        result.add cur
        cur = ""
    if cur.len > 0: result.add cur
  var folded, seen: HashSet[string]
  var leading = 0
  let pad = repeat("    ", ind + 1)
  for i in 0 ..< bodyLines.len:
    let line = bodyLines[i]
    block fold:
      if not line.startsWith(pad) or line.len == pad.len or
          line[pad.len] == ' ': break fold
      if i + 1 < bodyLines.len and bodyLines[i + 1].startsWith(pad & " "):
        break fold   # opens a block, or continues on the next line
      let eq = line.find(" = ", pad.len)
      if eq < 0: break fold
      let name = line[pad.len..<eq]
      let value = line[eq + 3..^1]
      if name notin declType or name in folded or name in seen or
          name in words(value): break fold
      bodyLines[i] = pad & name & ": " & declType[name] & " = " & value
      folded.incl name
      # (Not ahead of the bare declarations of what its value reads: a
      # comprehension's typed variables.)
      if leading == i and not words(value).anyIt(it in declType and
          it notin folded): inc leading
    for w in words(line): seen.incl w
  if t.fn.assignedGlobals.len > 0:
    t.emit(ind + 1, "global " & t.fn.assignedGlobals.join(", "))
  if t.fn.assignedNonlocals.len > 0:
    t.emit(ind + 1, "nonlocal " & t.fn.assignedNonlocals.join(", "))
  # the declarations that open the body stay ahead of the bare ones
  t.lines.add bodyLines[0 ..< leading]
  if leading > 0: bodyLines.delete(0 .. leading - 1)
  if t.fn.usesResult and "result" notin folded:
    let dv = defaultValue(info.ret)
    t.emit(ind + 1, "result: " & pyAnn(info.ret) &
      (if dv.len > 0: " = " & dv else: ""))
    let z = t.zeroed("result", info.ret)
    if z.len > 0: t.emit(ind + 1, z)
  for h in t.fn.decls:
    if h.typ == nil or h.name in folded: continue
    if stripConst(h.typ).kind == tkArray:
      # Cython 3.3 types an annotated local array differently from a
      # declared one (it won't pass to a `const T[n]` parameter)
      t.emit(ind + 1, h.name & " = cython.declare(" & pyAnn(h.typ) & ")")
    else:
      t.emit(ind + 1, h.name & ": " & pyAnn(h.typ) &
        (if h.name in t.fn.noneInit: " = None" else: ""))
  t.lines.add bodyLines
  if doc.len == 0 and bodyLines.len == 0 and not t.fn.usesResult and
      t.fn.decls.allIt(it.typ == nil):
    t.emit(ind + 1, "pass")
  t.popScope()
  info.effects = move t.fn.effects
  info.gcUses = move t.fn.gcUses
  info.analyzed = true
  t.analyzed.add info
  t.fn = FnState()

# ---------------------------------------------------------------------------
# types

proc alignRank(t: var Translator; ty: CyType; depth = 0): int =
  ## Where a field of type `ty` goes in a class: 0 for the widest alignment,
  ## 6 for a single byte. The ranks are ordered so that a lower one never
  ## aligns less than a higher one on any ABI: 64-bit scalars before pointers
  ## (32-bit ARM aligns them to 8), pointers before `long` (4 bytes on 64-bit
  ## Windows), and so on down.
  const
    widest = 0
    wide64 = 1
    pointer = 2
    long = 3
  if ty == nil: return pointer   # an untyped field is a Python object
  case ty.kind
  of tkConst, tkArray: t.alignRank(ty.base, depth)
  of tkPtr, tkPy, tkClass, tkFunc, tkMemView, tkVoid: pointer
  of tkPrim, tkNamed:
    if ty.kind == tkNamed and ty.base != nil:
      return t.alignRank(ty.base, depth)   # a typedef
    case ty.cName
    of "long double": widest
    of "double", "long long", "unsigned long long", "int64_t", "uint64_t",
        "intmax_t", "uintmax_t": wide64
    of "Py_ssize_t", "size_t", "ssize_t", "intptr_t", "uintptr_t",
        "ptrdiff_t", "Py_hash_t": pointer
    of "long", "unsigned long": long
    of "int", "unsigned int", "float", "bint", "int32_t", "uint32_t": 4
    of "short", "unsigned short", "int16_t", "uint16_t": 5
    of "char", "signed char", "unsigned char", "c_bool", "int8_t",
        "uint8_t": 6
    else:
      if ty.kind == tkPrim or depth > 8: return widest
      # an enum, or a struct held by value: as wide as its widest member
      let dot = ty.cName.rfind('.')
      var info: TypeInfo = nil
      if dot >= 0:
        let alias = ty.cName[0 ..< dot]
        let k = norm(ty.cName[dot + 1 .. ^1])
        if alias in t.modules and k in t.modules[alias].types:
          info = t.modules[alias].types[k]
      elif norm(ty.cName) in t.types:
        info = t.types[norm(ty.cName)]
      if info == nil: widest
      elif info.kind == okEnum:
        case info.storage
        of "": 4
        of "unsigned char", "signed char": 6
        of "unsigned short", "short": 5
        else: wide64
      elif info.kind == okAlias and info.typ != nil and info.typ != ty:
        t.alignRank(info.typ, depth + 1)
      elif info.kind == okStruct and info.fields.len > 0:
        var best = 6
        for k, f in info.fields: best = min(best, t.alignRank(f.typ, depth + 1))
        best
      else: widest   # nothing known about it: assume the worst

proc layoutOrder(t: var Translator; ti: TypeInfo): seq[string] =
  ## A class's fields (their keys) in the order they are declared to Cython:
  ## widest alignment first, which leaves no padding between them whatever
  ## the platform. Fields of one width keep their source order.
  for k in ti.fields.keys: result.add k
  var ranks = initTable[string, int]()
  for k, f in ti.fields: ranks[k] = t.alignRank(f.typ)
  result.sort(proc (a, b: string): int = cmp(ranks[a], ranks[b]))   # stable

proc classHead(t: var Translator; ti: TypeInfo): string =
  let base =
    if ti.base.len == 0: ""
    elif ti.base in t.types: t.types[ti.base].name
    else: t.foreignTypes[ti.base].name
  ti.name & (if base.len > 0: "(" & base & ")" else: "")

proc pxdType(t: var Translator; ti: TypeInfo): seq[string] =
  if ti.extern != nil or ti.foreign: return   # in its `cdef extern from` block
  let ctypedef = ti.pragmas.anyIt(pragmaKey(it) == "ctypedef")
  case ti.kind
  of okAlias:
    if ti.typ.kind == tkNamed and ti.typ.base != nil:
      result.add "ctypedef " & cDecl(ti.typ.base, ti.name)
  of okEnum:
    if ti.storage.len > 0:
      # (its values C's, the type the integer of its `{.size.}`)
      result.add "cdef enum:"
      result.add t.enumItems(ti)
      result.add "ctypedef " & ti.storage & " " & ti.name
      return
    if ti.anonymous: result.add (if ti.cpdefEnum: "cpdef enum:" else: "cdef enum:")
    else:
      result.add (if ti.cpdefEnum: "cpdef enum " elif ctypedef: "ctypedef enum "
                  else: "cdef enum ") & ti.name & ":"
    result.add t.enumItems(ti)
  of okStruct:
    result.add (if ctypedef: "ctypedef struct " else: "cdef struct ") & ti.name & ":"
    result.add t.structFields(ti)
  of okClass:
    if ti.pyclass or not ti.exported: return
    result.add "cdef class " & t.classHead(ti) & ":"
    for k in t.layoutOrder(ti):
      let f = ti.fields[k]
      var vis = ti.fieldVis[k]
      if vis.len > 0 and not isPythonConvertible(f.typ):
        t.fail(ti.node, "field '" & f.outName & "' has a C pointer/array " &
          "type and cannot be exported to Python")
        vis = ""
      result.add "    cdef " & (if vis.len > 0: vis & " " else: "") &
        (if f.typ == nil: "object " & f.outName else: cDecl(f.typ, f.outName))
      if k in ti.fieldDocs:
        result.add docstring(ti.fieldDocs[k], "    ")
    for m in ti.methods:
      if m.flavor != pfDef: result.add "    " & t.pxdSignature(m)
    if result.len == 1: result.add "    pass"

proc emitClass(t: var Translator; ti: TypeInfo) =
  if ti.final: t.emit(0, "@cython.final")
  if ti.noGcClear and not ti.pragmas.anyIt(pragmaKey(it) == "decorator"):
    t.emit(0, "@cython.no_gc_clear")   # (above `cclass`, or Cython refuses)
  for p in ti.pragmas:
    if pragmaKey(p) == "decorator" and p.kind == nkExprColonExpr:
      t.emit(0, "@" & t.ex(p[1]))
  t.emit(0, "@cython.cclass")
  t.emit(0, "class " & t.classHead(ti) & ":")
  let before = t.lines.len
  if ti.doc.len > 0: t.lines.add docstring(ti.doc, "    ")
  if not ti.exported:
    # not in the .pxd: attributes are declared in the class body
    for k in t.layoutOrder(ti):
      let f = ti.fields[k]
      let vis = ti.fieldVis[k]
      if vis.len > 0:
        t.emit(1, f.outName & " = cython.declare(" &
          (if f.typ == nil: "object" else: pyAnn(f.typ)) &
          ", visibility=" & strLit(vis) & ")")
      else:
        t.emit(1, f.outName & ": " & (if f.typ == nil: "object" else: pyAnn(f.typ)))
  for i, m in ti.methods:
    if i > 0 or t.lines.len > before: t.lines.add ""
    t.emitProc(m, 1)
  if t.lines.len == before: t.emit(1, "pass")

proc emitPyClass(t: var Translator; ti: TypeInfo) =
  for p in ti.pragmas:
    if pragmaKey(p) == "decorator" and p.kind == nkExprColonExpr:
      t.emit(0, "@" & t.ex(p[1]))
  let bases = ti.pyBases.mapIt(t.ex(it))
  t.emit(0, "class " & ti.name & (if bases.len > 0: "(" & bases.join(", ") & ")"
                                  else: "") & ":")
  let before = t.lines.len
  if ti.doc.len > 0: t.lines.add docstring(ti.doc, "    ")
  t.pushScope()
  for defs in ti.attrs:
    let value = defs[^1]
    for nameNode in defs.sons[0..^3]:
      let nd = nameDef(nameNode)
      var line = safeName(nd.name)
      let ann = strPragma(nd.pragmas, "annotation")
      if ann.len > 0: line.add ": " & strLit(ann)
      elif defs[^2].kind != nkEmpty:
        let ty = t.resolveType(defs[^2])
        if ty != nil: line.add ": " & pyAnn(ty)
      if value.kind != nkEmpty: line.add " = " & t.ex(value)
      t.emit(1, line)
      # later attributes may refer to earlier ones
      t.scopes[^1][norm(nd.name)] = Sym(kind: syVar, outName: safeName(nd.name))
  t.popScope()
  # Like a Nim object, a plain class with only fields is constructed from
  # them: with no `__init__` of its own (or from a base or a decorator such
  # as `dataclass`), one taking every field without a default is written.
  var initParams, initBody: seq[string]
  if ti.pyBases.len == 0 and
      not ti.pragmas.anyIt(pragmaKey(it) == "decorator") and
      not ti.methods.anyIt(it.name in ["__init__", "__new__"]):
    for defs in ti.attrs:
      if defs[^1].kind != nkEmpty or defs[^2].kind == nkEmpty: continue
      let ty = t.resolveType(defs[^2])
      for nameNode in defs.sons[0..^3]:
        let nd = nameDef(nameNode)
        if strPragma(nd.pragmas, "annotation").len > 0: continue
        let name = safeName(nd.name)
        initParams.add name & (if ty != nil: ": " & pyAnn(ty) else: "")
        initBody.add "self." & name & " = " & name
  if initParams.len > 0:
    if t.lines.len > before: t.lines.add ""
    let header = "def __init__(self, " & initParams.join(", ") & "):"
    if header.len + 4 <= 88:
      t.emit(1, header)
    else:
      t.emit(1, "def __init__(")
      t.emit(2, "self,")
      for p in initParams: t.emit(2, p & ",")
      t.emit(1, "):")
    for line in initBody: t.emit(2, line)
  for m in ti.methods:
    if t.lines.len > before: t.lines.add ""
    t.emitProc(m, 1)
  if t.lines.len == before: t.emit(1, "pass")

# ---------------------------------------------------------------------------
# module

proc blank(t: var Translator; count = 2) =
  if t.lines.len == 0: return
  var trailing = 0
  for i in countdown(t.lines.high, 0):
    if t.lines[i].len == 0: inc trailing else: break
  for _ in trailing..<count: t.lines.add ""

proc forwardDecls(decls: seq[(TypeInfo, seq[string])]): seq[string] =
  ## `cdef struct X` / `cdef class X` for types used before their definition.
  for i, (ti, _) in decls:
    if ti.kind notin {okStruct, okClass}: continue
    var usedBefore = false
    for j in 0..<i:
      for line in decls[j][1]:
        for word in line.split({' ', '(', ')', '*', ',', '[', ']', ':'}):
          if word == ti.name: usedBefore = true
    if usedBefore:
      let ctypedef = ti.pragmas.anyIt(pragmaKey(it) == "ctypedef")
      if ti.kind == okClass: result.add "cdef class " & ti.name
      elif not ctypedef: result.add "cdef struct " & ti.name

proc checkHookNames(t: var Translator; n: PNode) =
  ## `=x` is Python's `__x__` for its special names (`pyHooks`); any other
  ## is an error, which would otherwise be written as it is, no Python.
  if n.kind == nkAccQuoted:
    let joined = n.sons.mapIt(identText(it)).join("")
    if joined.len > 1 and joined[0] == '=' and joined[1] in Letters:
      let x = joined[1..^1]
      if x in pyHooks or x in classHooks: return
      if norm(x).toLowerAscii in nimHooks:
        let py = case norm(x).toLowerAscii
          of "copy": "__copy__"
          of "deepcopy": "__deepcopy__"
          else: ""
        t.fail(n, "`" & joined & "` is Nim's own hook, which has no runtime " &
          "here" & (if py.len > 0: "; for Python's `" & py & "`, name the " &
            "proc otherwise and give it `{.exportc: \"" & py & "\".}`"
          else: ""))
        return
      var near = ""
      for h in pyHooks:
        if norm(h).toLowerAscii == norm(x).toLowerAscii: near = h
      t.fail(n, "`" & joined & "` is not one of Python's special names" &
        (if near.len > 0: "; write `=" & near & "`, as Python spells it"
         else: "; for a name of your own, give the proc " &
           "`{.exportc: \"__" & x & "__\".}`"))
    return
  for i in 0 ..< n.safeLen: t.checkHookNames(n[i])

# ---------------------------------------------------------------------------
# loops that build a list, set or dict: comprehensions

proc countMentions(n: PNode; name: string): int =
  ## How often `n` reads the variable `name` (not a field: `self.name`).
  if n.kind in {nkIdent, nkAccQuoted}:
    return ord(norm(identText(n)) == name)
  if n.kind == nkDotExpr: return countMentions(n[0], name)
  if n.kind == nkExprEqExpr: return countMentions(n[1], name)   # `f(name = x)`
  for c in n: result += countMentions(c, name)

proc mentions(n: PNode; name: string): bool = countMentions(n, name) > 0

proc emptyBuild(n: PNode): BuildKind =
  ## What `n` makes empty: `PyList()` or `[]`, `PySet()`, `PyDict()` or
  ## `{:}`; else bkNone.
  if n.kind in nkCallKinds and n.len == 1 and n[0].kind == nkIdent:
    let k = norm(n[0].ident.s)
    if k == norm("PyList"): return bkList
    if k == norm("PySet"): return bkSet
    if k == norm("PyDict"): return bkDict
  if n.kind == nkBracket and n.len == 0: return bkList
  if n.kind == nkTableConstr and n.len == 0: return bkDict
  bkNone

proc addedTo(n: PNode; name: string; methods: openArray[string]): PNode =
  ## `e` of `name.m e`, `name.m(e)` or `m(name, e)`, `m` one of `methods`;
  ## else nil.
  if n.kind notin nkCallKinds: return nil
  if n.len == 2 and n[0].kind == nkDotExpr and n[0][0].kind == nkIdent and
      norm(n[0][0].ident.s) == name and n[0][1].kind == nkIdent and
      norm(n[0][1].ident.s) in methods:
    return n[1]
  if n.len == 3 and n[0].kind == nkIdent and norm(n[0].ident.s) in methods and
      n[1].kind == nkIdent and norm(n[1].ident.s) == name:
    return n[2]
  nil

proc element(n: PNode; name: string; kind: BuildKind): PNode =
  ## What one pass of the loop puts in the list, set or dict `name`, as a
  ## comprehension's element (a dict's as `{k: v}`); else nil.
  case kind
  of bkList: result = addedTo(n, name, ["add", "append"])
  of bkSet: result = addedTo(n, name, ["add", "incl"])
  of bkDict:
    if n.kind == nkAsgn and n[0].kind == nkBracketExpr and n[0].len == 2 and
        n[0][0].kind == nkIdent and norm(n[0][0].ident.s) == name:
      result = newTreeI(nkTableConstr, n.info,
        newTreeI(nkExprColonExpr, n.info, n[0][1], n[1]))
  of bkNone: discard
  if result != nil and mentions(result, name): result = nil

proc comprehensionBody(n: PNode; name: string; kind: BuildKind): PNode =
  ## A loop's body as a comprehension's (`[for x in xs: (if c: e)]`), when
  ## all it does is fill `name`; else nil.
  let b = unwrap(n)
  if b.kind == nkForStmt:
    if b.sons[0..^2].anyIt(mentions(it, name)): return nil
    let inner = comprehensionBody(b[^1], name, kind)
    if inner == nil: return nil
    result = copyNode(b)
    for c in b.sons[0..^2]: result.add c
    result.add inner
  elif b.kind in {nkStmtList, nkStmtListExpr} and b.len == 2 and
      b[0].kind == nkLetSection and b[0].len == 1 and
      b[0][0].kind == nkIdentDefs and b[0][0].len == 3 and
      b[1].kind == nkIfStmt and b[1].len == 1 and
      b[1][0].kind == nkElifBranch and not mentions(b[0], name):
    # `let x = v` then `if c(x): ...`: `if (let x = v; c(x)): ...`, Python's
    # `if c(x := v)`
    let cond = newTreeI(nkStmtListExpr, b[1][0][0].info, b[0], b[1][0][0])
    result = comprehensionBody(newTreeI(nkIfStmt, b[1].info,
      newTreeI(nkElifBranch, b[1][0].info, cond, b[1][0][1])), name, kind)
  elif b.kind == nkIfStmt and b.len == 1 and b[0].kind == nkElifBranch:
    if mentions(b[0][0], name): return nil
    let inner = comprehensionBody(b[0][1], name, kind)
    if inner == nil: return nil
    result = newTreeI(nkIfStmt, b.info, newTreeI(nkElifBranch, b[0].info,
      b[0][0], inner))
  else:
    result = element(b, name, kind)

proc fuseLoops(t: var Translator; n: PNode; inTry = false) =
  ## `var xs = PyList()` and a loop that only adds to it is Python's
  ## `xs = [f(x) for x in ys]`, which Python and Cython make faster; so for
  ## a set and a dict. (After an assignment, not a declaration, only outside
  ## a `try`: where an exception is caught, what the loop had made so far
  ## may be seen.)
  if n.kind in {nkSym, nkEmpty, nkNilLit} or n.kind in nkLiterals: return
  if n.kind in {nkStmtList, nkStmtListExpr}:
    for i in 0 ..< n.len - 1:
      let a = n[i]
      let loop = n[i + 1]
      var name = ""
      var kind = bkNone
      if a.kind in {nkVarSection, nkLetSection} and a.len == 1 and
          a[0].kind == nkIdentDefs and a[0].len == 3 and
          a[0][0].kind == nkIdent:
        kind = emptyBuild(a[0][2])
        # (a `let` list can't be added to: Nim says so, of the loop)
        if a.kind == nkLetSection and kind == bkList: kind = bkNone
        name = norm(a[0][0].ident.s)
      elif a.kind == nkAsgn and a[0].kind == nkIdent and not inTry:
        kind = emptyBuild(a[1])
        name = norm(a[0].ident.s)
      if kind == bkNone or loop.kind != nkForStmt: continue
      let body = comprehensionBody(loop, name, kind)
      if body == nil: continue
      let made = newTreeI((if kind == bkList: nkBracket else: nkCurly),
        loop.info, body)
      t.fused.incl cast[pointer](made)
      t.fusable[cast[pointer](a)] = Fusable(name: name, kind: kind,
        declared: a.kind != nkAsgn,
        stmt: if a.kind == nkAsgn: newTreeI(nkAsgn, a.info, a[0], made)
              else: newTreeI(a.kind, a.info, newTreeI(nkIdentDefs,
                a[0].info, a[0][0], a[0][1], made)))
  for i in 0 ..< n.safeLen:
    t.fuseLoops(n[i], inTry or (n.kind == nkTryStmt and i == 0))

const consumers = ["tuple", "PyTuple", "sum", "min", "max", "sorted"]
  ## what reads each item of a list it is given, and keeps none of it: of
  ## a generator expression, the same

proc consumer(n: PNode; name: string): PNode =
  ## The call in `n` that `name` is the one argument of, if it is one of
  ## the `consumers` or a `sep.join`.
  if n.kind in {nkProcDef, nkFuncDef, nkLambda, nkDo}: return nil
  if n.kind in nkCallKinds and n.len == 2 and n[1].kind == nkIdent and
      norm(n[1].ident.s) == name and
      ((n[0].kind == nkIdent and norm(n[0].ident.s) in consumers.mapIt(norm(it))) or
       (n[0].kind == nkDotExpr and n[0][1].kind == nkIdent and
        norm(n[0][1].ident.s) == "join")):
    return n
  for c in n:
    let r = consumer(c, name)
    if r != nil: return r

proc fusedWith(t: var Translator; n: seq[PNode]; i: int; generators = true): (PNode, int) =
  ## `n[i]` and the loop after it as one statement, when they make a
  ## comprehension, and how many statements that is; else nil. A list read
  ## once, in the statement after, by one of the `consumers`, is a
  ## generator expression there instead (not at module level, where
  ## Python code may read the list, a global).
  let f = t.fusable.getOrDefault(cast[pointer](n[i]))
  if f.stmt == nil or i + 1 >= n.len: return (nil, 0)
  var loop = n[i + 1]
  while loop.kind == nkForStmt:
    # what a comprehension can iterate, as a loop does
    let (mode, src) = t.iterMode(loop[^2])
    let ty = stripConst(t.typeOfExpr(src))
    if mode in ["mitems", "mpairs"] or (ty != nil and ty.kind == tkArray):
      return (nil, 0)
    var body = unwrap(loop[^1])
    while body.kind == nkIfStmt: body = unwrap(body[0][1])
    loop = body
  if generators and f.kind == bkList and f.declared and i + 2 < n.len and
      countMentions(n[i + 2], f.name) == 1 and
      not n[i + 3 .. ^1].anyIt(mentions(it, f.name)):
    let used = copyTree(n[i + 2])
    let call = consumer(used, f.name)
    if call != nil:
      let made = f.stmt[^1][^1]   # the list comprehension
      let gen = newTreeI(nkStmtListExpr, made.info, made[0])
      t.fused.incl cast[pointer](gen)
      call[1] = gen
      return (used, 3)
  (f.stmt, 2)

proc stmtSeq(t: var Translator; n: seq[PNode]; ind: int; tail: bool) =
  ## Statements, the last one in tail position if `tail`; a list, set or
  ## dict and the loop that fills it as one, a comprehension.
  var i = 0
  while i < n.len:
    var (s, count) = t.fusedWith(n, i)
    if s == nil: (s, count) = (n[i], 1)
    let last = i + count - 1
    if tail and last == n.len - 1: t.tailStmt(s, ind) else: t.stmt(s, ind)
    i = last + 1

proc checkStaticOverrides(t: var Translator) =
  ## Nim dispatches a proc by the type its caller declares: a subclass's
  ## proc of the name of a base class's would never be reached through the
  ## base. (Checked once every class, an imported base's too, is known.)
  for info in t.procs:
    let owner = if info.isMethod: t.types.getOrDefault(info.owner) else: nil
    if owner == nil or info.twin.len == 0 or owner.base.len == 0 or
        info.isSetter:
      continue   # (a setter's getter says it)
    let base = if owner.base in t.types: t.types[owner.base]
               else: t.foreignTypes.getOrDefault(owner.base)
    if base == nil: continue
    let m = t.memberOf(base, info.name)
    if m != nil and m.kind == syMethod and m.info != nil and
        (m.info.twin.len > 0 or m.info.isTwin or
         (m.info.flavor == pfDef and not m.info.isProperty and
          not m.info.isIter)):
      if info.isProperty:
        # (Cython has no cdef properties: one can't be a `method`)
        t.fail(info.node, "property " & info.name & " of class " &
          owner.name & " has the name of a property of a base class, " &
          base.name & ", which Nim's reads through the base would run " &
          "instead; have " & base.name & "'s call a `method` that " &
          owner.name & " overrides, or rename one")
      else:
        t.fail(info.node, "proc " & info.name & " of class " & owner.name &
          " has the name of a proc of a base class, " & base.name &
          ", which Nim's calls through the base would run instead; " &
          "declare both with `method` to override it, or rename one")

proc hoistDefaults(t: var Translator; stmts: seq[PNode]):
    tuple[before: Table[pointer, seq[PNode]], moved: HashSet[pointer]] =
  ## Python creates a class where its type is declared, and evaluates its
  ## methods' defaults then: a module value one names, declared after the
  ## type (as Nim allows, before the proc), is moved up to before the
  ## class. One whose initializer needs what comes after the type can't be,
  ## and is an error.
  var declaredAt: Table[string, int]   # module value -> index of its section
  for j, n in stmts:
    if n.kind in {nkConstSection, nkVarSection, nkLetSection} and
        n notin t.externNodes:
      for d in n:
        if d.kind in {nkIdentDefs, nkConstDef, nkVarTuple}:
          for nameNode in d.sons[0..^3]:
            if nameNode.kind != nkEmpty:
              declaredAt[norm(nameDef(nameNode).name)] = j
  if declaredAt.len == 0: return
  var later: HashSet[string]   # what a module declares after index i
  for i, n in stmts:
    if n.kind != nkTypeSection: continue
    var uses: seq[(string, ProcInfo)]
    for td in n:
      if td.kind != nkTypeDef: continue
      let ti = t.findType(nameDef(td[0]).name)
      if ti == nil or ti.kind != okClass or ti.foreign: continue
      for m in ti.methods:
        for p in m.params:
          if p.default == nil: continue
          var acc: HashSet[string]
          identsIn(p.default, acc)
          for k in acc:
            if declaredAt.getOrDefault(k, -1) > i: uses.add (k, m)
    uses.sort(proc (a, b: (string, ProcInfo)): int =
      cmp(declaredAt[a[0]], declaredAt[b[0]]))   # (in the module's order)
    for (k, m) in uses:
      let j = declaredAt[k]
      let v = stmts[j]
      if cast[pointer](v) in result.moved: continue
      # its initializer may use only what is there before the type
      var needs: HashSet[string]
      for d in v:
        if d.kind in {nkIdentDefs, nkConstDef, nkVarTuple}:
          identsIn(d[^1], needs)
          identsIn(d[^2], needs)
      var blocker = ""
      for need in needs:
        let at = declaredAt.getOrDefault(need, -1)
        if at > i and at != j: blocker = need
        let ty = t.types.getOrDefault(need)
        if ty != nil and not ty.foreign: blocker = need
        let g = t.globals.getOrDefault(need)
        if g != nil and g.kind == syProc: blocker = need
      if blocker.len > 0:
        t.fail(v, "`" & k & "`, a default of " & m.owner & "." & m.name &
          ", is declared after the type " & m.owner & ", where Python " &
          "creates the class and evaluates its methods' defaults; it uses " &
          "`" & blocker & "`, so it can't be moved there: declare it before " &
          "the type, or make the default a literal")
        continue
      result.moved.incl cast[pointer](v)
      result.before.mgetOrPut(cast[pointer](n), @[]).add v

proc translate*(module: PNode; filename = "input.nim"; dir = "";
                searchPaths: seq[string] = @[];
                defines: seq[string] = @[]): TranslateResult =
  ## Translates a parsed Nim module. Raises `TranslateError` listing every
  ## unsupported construct found, with source positions. `dir` and
  ## `searchPaths` locate cimported `.nim` modules, whose declarations are
  ## used for typing.
  # Modules of an import cycle are collected again for each file translated:
  # how they see each other depends on where the translation enters the
  # cycle, and the output must not depend on the files translated before.
  for file in toSeq(ifaceCache.keys):
    if ifaceCache[file].loading or ifaceCache[file].entryBound:
      ifaceCache.del file
  var t = Translator(filename: filename, dir: dir, searchPaths: searchPaths,
    defines: defines)
  t.pushScope()
  t.fuseLoops(module)
  t.checkHookNames(module)
  t.collect(module)
  t.checkStaticOverrides()

  var pxd: seq[string]
  for inc in t.includes: pxd.add "include " & strLit(inc & ".pxd")
  let externs = t.externBlocks()
  if externs.len > 0:
    if pxd.len > 0: pxd.add ""
    pxd.add externs
  var typeDecls: seq[(TypeInfo, seq[string])]
  for ti in t.typeOrder:
    let decl = t.pxdType(ti)
    if decl.len > 0: typeDecls.add (ti, decl)
  let fwd = forwardDecls(typeDecls)
  if fwd.len > 0:
    if pxd.len > 0: pxd.add ""
    pxd.add fwd
  for (_, decl) in typeDecls:
    if pxd.len > 0: pxd.add ""
    pxd.add decl
  let seqAt = pxd.len   # (the classes of `seq`s, declared once all are known)
  var exportedProcs: seq[string]
  for p in t.procs:
    if not p.isMethod and p.exported and p.flavor != pfDef and
        not p.inline and p.extern == nil:
      exportedProcs.add t.pxdSignature(p)
  if exportedProcs.len > 0:
    if pxd.len > 0: pxd.add ""
    pxd.add exportedProcs

  var stmts = module.sons
  var moduleDoc = ""
  if stmts.len > 0 and stmts[0].kind == nkCommentStmt:
    moduleDoc = stmts[0].comment
    stmts = stmts[1..^1]

  let hoisted = t.hoistDefaults(stmts)
  var at = 0
  while at < stmts.len:
    var n = stmts[at]
    if cast[pointer](n) in hoisted.moved:
      inc at
      continue
    # a global list, set or dict filled by the loop after it: a comprehension
    let (fused, count) = t.fusedWith(stmts, at, generators = false)
    if fused != nil:
      n = fused
      at += count - 1
    inc at
    case n.kind
    of nkImportStmt, nkFromStmt, nkIncludeStmt, nkExportStmt: discard
    of nkTypeSection:
      for v in hoisted.before.getOrDefault(cast[pointer](n)):
        if t.lines.len > 0 and t.lines[^1].startsWith(" "): t.blank()
        t.stmt(v, 0)
      for td in n:
        if td.kind != nkTypeDef: continue
        let ti = t.findType(nameDef(td[0]).name)
        if ti != nil and ti.kind == okClass and not ti.foreign:
          t.blank()
          if ti.pyclass: t.emitPyClass(ti) else: t.emitClass(ti)
        elif ti != nil and ti.union.len > 0 and not ti.foreign:
          if t.lines.len > 0 and t.lines[^1].startsWith(" "): t.blank()
          if td.comment.len > 0:
            for line in td.comment.splitLines: t.emit(0, ("# " & line).strip)
          t.emit(0, ti.name & ": TypeAlias = " & ti.union.mapIt(pyAnn(it)).join(" | "))
          if not t.pyImports.anyIt("TypeAlias" in it):
            t.pyImports.add "from typing import TypeAlias"
    of nkProcDef, nkFuncDef, nkIteratorDef:
      for p in t.procs:
        if p.node == n and p.extern == nil and not p.isMethod:
          t.blank()
          t.emitProc(p, 0)
    of nkMethodDef, nkTemplateDef, nkMacroDef, nkConverterDef:
      discard
    of nkCommentStmt:
      t.blank(1)
      t.stmt(n, 0)
    of nkPragma: discard
    of nkVarSection, nkLetSection:
      if n notin t.externNodes:
        if t.lines.len > 0 and t.lines[^1].startsWith(" "): t.blank()
        t.stmt(n, 0)
    else:
      if t.lines.len > 0 and t.lines[^1].startsWith(" "): t.blank()
      t.stmt(n, 0)

  if t.pxdGlobals.len > 0:
    if pxd.len > 0: pxd.add ""
    for (name, typ) in t.pxdGlobals: pxd.add "cdef " & cDecl(typ, name)
  if t.slotDocs:
    if pxd.len > 0: pxd.add ""
    pxd.add slotDocsPragma(absolutePath(t.dir / t.filename))
  # The .pxd cimports what its declarations use and what is `export`ed
  # (cimport cycles between .pxd files are fragile); the .py sees those and
  # cimports the rest. Their order is the order of the Nim imports: it
  # decides the order in which the module imports others at init, which
  # circular imports between modules can depend on.
  # Nim's `bool` is C99's: `c_bool`, from Cython's `libc.stdbool`. Its
  # `int8` ... `uint64` are `<stdint.h>`'s, from
  # `libc.stdint`, as are the limits `high(T)` and `low(T)` name (with
  # `libc.limits` for C's own `int`, `long` and so on). Each is
  # cimported when used, unless the module already cimports it.
  const wordSeps = {' ', '(', ')', '*', ',', '[', ']', ':', '.', '|', '=', '<',
    '>', '&', '-', '+', '~', '/', '%', '^'}   # `-INT32_MAX`, `x&MASK`, ...
  proc usesWord(lines: seq[string]; word: string): bool =
    for line in lines:
      if word in line and word in line.split(wordSeps): return true
  if t.seqItems.len > 0:
    var decls: seq[string]
    for name, item in t.seqItems:
      decls.add ""
      decls.add "cdef class " & name & ":"
      decls.add "    cdef Py_ssize_t n, cap"
      # (a seq's items are Nim's, a `char` an `unsigned char`: see `pyAnn`)
      decls.add "    cdef " & (if isCharPrim(item): "unsigned char *data"
                               else: cDecl(newPtr(item), "data"))
    if seqAt == 0: decls.delete(0)
    if seqAt == 0 and pxd.len > 0: decls.add ""
    pxd.insert(decls, seqAt)
  for module, names in t.twinImports:
    # (the .py's alone: no declaration of the .pxd calls them)
    t.cimportsPy.add "from cython.cimports." & module & " import " &
      toSeq(names).join(", ")
  var needed: seq[(string, string)]   # module, spelled names
  for (module, name, asName) in @[("libc.stdbool", "bool", "c_bool"),
                                 ("libc.stdint", "int8_t", "int8_t"),
                                 ("libc.stdint", "uint8_t", "uint8_t"),
                                 ("libc.stdint", "int16_t", "int16_t"),
                                 ("libc.stdint", "uint16_t", "uint16_t"),
                                 ("libc.stdint", "int32_t", "int32_t"),
                                 ("libc.stdint", "uint32_t", "uint32_t"),
                                 ("libc.stdint", "int64_t", "int64_t"),
                                 ("libc.stdint", "uint64_t", "uint64_t"),
                                 ("libc.stdint", "intptr_t", "intptr_t"),
                                 ("libc.stdint", "uintptr_t", "uintptr_t"),
                                 ("libc.stdint", "intmax_t", "intmax_t"),
                                 ("libc.stdint", "uintmax_t", "uintmax_t"),
                                 ("libc.math", "INFINITY", "INFINITY"),
                                 ("libc.math", "NAN", "NAN"),
                                 ] &
      toSeq(mathFuncs.values).concat(@["fmod"]).mapIt(@[("libc.math", it, "_ntc_" & it),
        ("libc.math", it & "f", "_ntc_" & it & "f")]).concat &
      stdintLimits.mapIt(("libc.stdint", it, it)) &
      limitsLimits.mapIt(("libc.limits", it, it)) &
      (if t.externs.anyIt(it.kind == eiProc and it.info.borrowed):
         @[("cpython.ref", "PyObject", "PyObject")]   # (`{.borrowed.}`'s result)
       else: @[]):
    if module == "libc.math" and name notin t.floatsUsed:
      continue   # only for `Inf`/`NaN`, not a name of this module's own
    var imported = false
    for c in t.cimportsPxd:
      let parts = c.split(" cimport ")
      if parts.len == 2 and
          parts[1].split(", ").anyIt(it.split(" as ")[^1].strip == asName):
        imported = true
    if not imported and (usesWord(pxd, asName) or usesWord(t.lines, asName)):
      let spelled = if asName == name: name else: name & " as " & asName
      if needed.len > 0 and needed[^1][0] == module:
        needed[^1][1].add ", " & spelled
      else:
        needed.add (module, spelled)
  for (module, spelled) in needed:
    # Joins the module's own cimport of that libc header, if it has one.
    let pxdLine = "from " & module & " cimport "
    let pyLine = "from cython.cimports." & module & " import "
    let atPxd = t.cimportsPxd.mapIt(it.startsWith(pxdLine)).find(true)
    let atPy = t.cimportsPy.mapIt(it.startsWith(pyLine)).find(true)
    if atPxd >= 0 and atPy >= 0:
      t.cimportsPxd[atPxd].add ", " & spelled
      t.cimportsPy[atPy].add ", " & spelled
    else:
      t.cimportsPxd.add pxdLine & spelled
      t.cimportsPy.add pyLine & spelled
  var words: HashSet[string]
  for line in pxd:
    for w in line.split(wordSeps):
      if w.len > 0: words.incl w
  var used: seq[string]
  for c in t.cimportsPxd:
    if c.startsWith("from "):
      let parts = c.split(" cimport ")
      var keep: seq[string]
      for part in parts[1].split(", "):
        if part.split(" as ")[^1].strip in words or
            part.split(" as ")[^1].strip in t.pxdExports: keep.add part
      if keep.len > 0: used.add parts[0] & " cimport " & keep.join(", ")
    elif c.split(" as ")[^1].split(".")[^1].strip in words:
      used.add c
  var top = used
  # (C's functions that `fastCall` writes, under names of the translator's)
  const capi = [
    ("PyOS_FSPath", "object _ntc_PyOS_FSPath \"PyOS_FSPath\"(object)"),
    ("PyUnicode_EncodeFSDefault", "object _ntc_PyUnicode_EncodeFSDefault " &
      "\"PyUnicode_EncodeFSDefault\"(object)"),
    ("PyThread_get_thread_ident", "unsigned long _ntc_PyThread_get_thread_ident " &
      "\"PyThread_get_thread_ident\"()"),
    ("PyWeakref_NewRef", "object _ntc_PyWeakref_NewRef \"PyWeakref_NewRef\"(object, object)"),
    ("PyByteArray_FromStringAndSize", "bytearray _ntc_PyByteArray_FromStringAndSize " &
      "\"PyByteArray_FromStringAndSize\"(const char *, Py_ssize_t)"),
    ("PyByteArray_AsString", "char *_ntc_PyByteArray_AsString " &
      "\"PyByteArray_AsString\"(object) except NULL"),
    ("memset", "void *_ntc_memset \"memset\"(void *, int, size_t)")]
  var capiDecls: seq[string]
  for (name, decl) in capi:
    if usesWord(t.lines, "_ntc_" & name) or
        toSeq(t.helpers.values).anyIt(("_ntc_" & name) in it.split(wordSeps)):
      capiDecls.add "    " & decl
  if capiDecls.len > 0:
    if top.len > 0: top.add ""
    top.add "cdef extern from \"Python.h\":"
    top.add capiDecls
  if t.cpuEndianUsed:
    # `PY_BIG_ENDIAN`: Python's own macro for the build host's byte order
    # (see `nameRef`'s `cpuEndian`)
    if top.len > 0: top.add ""
    top.add @["cdef extern from \"Python.h\":", "    int PY_BIG_ENDIAN"]
  if top.len > 0:
    pxd.insert(top & (if pxd.len > 0: @[""] else: @[]), 0)
  t.checkRaises()
  t.checkGc()
  if t.errors.len > 0:
    t.errors.sort()
    raise newException(TranslateError,
      t.errors.deduplicate.mapIt(it[2]).join("\n"))

  let header = "# Generated by nimtocy from " & filename & "; do not edit."
  if t.lines.len == 0:
    # Declarations only (e.g. a C binding module): a .pxd is the whole module.
    if pxd.len > 0:
      var doc = ""
      for line in moduleDoc.strip.splitLines:
        doc.add ("# " & line).strip(leading = false) & "\n"
      result.pxd = header & "\n" & (if doc.len > 0: "#\n" & doc else: "") &
        "\n" & pxd.join("\n") & "\n"
    return
  var py: seq[string]
  py.add header
  if moduleDoc.len > 0: py.add docstring(moduleDoc, "")
  py.add ""
  py.add "import cython"
  py.add t.pyImports
  py.add t.cimportsPy
  for code in t.helpers.values:
    py.add ""
    py.add ""
    py.add code.splitLines
  if t.lines.len > 0:
    py.add ""
    py.add ""
    py.add t.lines
  while py.len > 0 and py[^1].len == 0: discard py.pop
  result.py = py.join("\n") & "\n"
  if pxd.len > 0:
    result.pxd = header & "\n\n" & pxd.join("\n") & "\n"
