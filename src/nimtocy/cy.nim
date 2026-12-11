## Declarations that let the real Nim checker (`nim check`) understand
## NimToCy source. `nimtocy --check` imports this module implicitly; to get
## the same in an editor (nimsuggest), add `--import:"nimtocy/cy"` to the
## project's `config.nims`/`nim.cfg`, or `import nimtocy/cy` in the file
## (the translator ignores that import).
##
## Nothing here is translated: it only models, for the checker, what the
## generated Cython will do at run time. Python values are opaque refs with
## permissive operators; C types are Nim's own `cint`, `ptr T`, ...

{.experimental: "dotOperators".}
{.experimental: "callOperator".}

import std/bitops
export bitops   # bitand/bitor/bitxor/bitnot: Python's `& | ^ ~`
import std/macros
import ./cytypes
export cytypes   # PyObject, PyDict, ... and Python's exception classes

type
  PyStr* = string                     ## `str`; Nim's string ops map 1:1

  Const*[T] = T
    ## `const T` in C. The checker treats it as `T` (constness is not
    ## enforced in check mode); the translator emits `const`.

  Py_ssize_t* = int
  bint* = bool

  # C's basic integer typedefs are known without an import, as they are to
  # the translator (which cimports them from Cython's `libc` when used).
  int8_t* = int8
  int16_t* = int16
  int32_t* = int32
  int64_t* = int64
  uint8_t* = uint8
  uint16_t* = uint16
  uint32_t* = uint32
  uint64_t* = uint64
  intptr_t* = int
  uintptr_t* = uint
  intmax_t* = int64
  uintmax_t* = uint64
  size_t* = csize_t
  ssize_t* = int
  ptrdiff_t* = int

  OrNone*[T] = T                 ## `T | None`
  PyListOf*[T] = ref object of PyList  ## `list[T]`: its items are `T`s
  PySetOf*[T] = ref object of PySet    ## `set[T]`
  PyDictOf*[K, V] = PyDict       ## `dict[K, V]`
  PyTupleOf*[T] = PyTuple        ## `tuple[T, ...]`
  PyKwargs* = PyDict             ## `**kwargs`
  # `PyUnion[A, B, ...]`: the checker counts its members (a generic type
  # has a fixed number of them).
  PyUnion2*[A, B] = PyObject
  PyUnion3*[A, B, C] = PyObject
  PyUnion4*[A, B, C, D] = PyObject
  PyUnion5*[A, B, C, D, E] = PyObject
  PyUnion6*[A, B, C, D, E, F] = PyObject
  NoneType* = PyObject
  Iterator*[T] = T               ## what a generator gives: its items are `T`s
  Iterable*[T] = PyObject
  PyLiteralMaker* = object
  KwOnly* = object               ## `_: KwOnly` is the bare `*` of a signature
  PosOnly* = object              ## `_: PosOnly` is `/`
  MemoryView*[T] = ptr UncheckedArray[T]   ## `T[:]`
  MemoryViewC*[T] = ptr UncheckedArray[T]  ## `T[::1]`

const Literal* = PyLiteralMaker()
template `[]`*(m: PyLiteralMaker; values: varargs[untyped]): PyStr = ""
  ## `Literal["a", "b"]`: one of these strings. (The checker reads it, as a
  ## type, as the type of this.)

# --- NimToCy pragmas --------------------------------------------------------

template cpdef*() {.pragma.}     ## `cpdef` / `@cython.ccall`
template def*() {.pragma.}       ## plain Python `def`
template py*() {.pragma.}        ## alias of `def`
template readonly*() {.pragma.}  ## `cdef readonly` attribute
template public*() {.pragma.}    ## `cdef public` attribute
template withGil*() {.pragma.}   ## `with gil` / `@cython.with_gil`
template nogil*() {.pragma.}
  ## `nogil` function / `cdef extern from ... nogil` (Nim itself has no
  ## `nogil` pragma; it is declared here). Works with `{.push.}`.

template property*() {.pragma.}      ## `@property` (the setter is `name=`)
template staticmethod*() {.pragma.}  ## `@staticmethod` (`_: typedesc[C]`)
template classmethod*() {.pragma.}   ## `@classmethod` (`cls: typedesc[C]`)
template pyclass*() {.pragma.}       ## a plain Python class
template noGcClear*() {.pragma.}     ## `@cython.no_gc_clear`: see the README
template bases*(b: untyped) {.pragma.}         ## Python class bases
template annotation*(doc: string) {.pragma.}   ## class attribute annotation
template decorator*(d: untyped) {.pragma.}     ## any other `@decorator`
template exceptval*(v: untyped) {.pragma.}     ## `except v`
template exceptvalCheck*(v: untyped) {.pragma.} ## `except? v`
template cdivision*() {.pragma.}     ## `@cython.cdivision(True)`
template binding*() {.pragma.}       ## `@cython.binding(True)`
template anonymous*() {.pragma.}     ## anonymous extern enum
template incompleteEnum*() {.pragma.} ## extern enum with no listed values
template ctypedef*() {.pragma.}      ## `ctypedef struct` (not `cdef struct`)
template verbatim*(code: string) {.pragma.}  ## C code for `cdef extern from *`

# --- GIL blocks ---------------------------------------------------------------

# (Not named `nogil:`/`gil:` so they cannot clash with the `nogil` pragma.)

template releaseGil*(body: untyped) =
  ## `with cython.nogil:` -- release the GIL for `body`.
  body

template acquireGil*(body: untyped) =
  ## `with cython.gil:` -- reacquire the GIL inside a released region.
  body

# --- Python object model -------------------------------------------------

proc pyImport*(name: string): PyObject = discard
  ## Used by `--check` for `import py/<module>`.

converter toPy*(x: SomeNumber): PyObject = discard
converter toPyInt*(x: SomeInteger): PyInt = discard       ## `n: PyInt = 0`
converter toPyFloat*(x: SomeNumber): PyFloat = discard
converter toPyBool*(x: bool): PyBool = discard
converter toPy*(x: string): PyObject = discard
converter toPy*(x: bool): PyObject = discard
converter toPy*(x: seq[PyObject]): PyList = discard
proc toPy*[T](x: T): PyObject = discard
  ## Explicit boxing, e.g. to mix types in `@[...]`; translates to `x`.

# --- Python exceptions ----------------------------------------------------

# `raise ValueError("no such thing")` calls the class, as in Python, which
# a Nim type can't be. The checker reads `raise x` as `raise pyRaised x`:
# an instance of the class `x` names or calls, or the exception `x` itself.
# (`raise newException(ValueError, "...")` is Nim's own way.)
proc pyNew*[E: object](cls: typedesc[E];
                       args: varargs[PyObject, toPy]): ref E = discard
proc pyNew*[E: ref](cls: typedesc[E];
                    args: varargs[PyObject, toPy]): E = discard
proc pyThrown*[E: Exception](e: ref E): ref E = discard
proc pyThrown*(e: PyObject): ref Exception = discard

macro pyRaised*(e: untyped): untyped =
  var e = e
  var cause = newStmtList()
  if e.kind == nnkInfix and e[0].eqIdent("from"):
    # `raise x from cause`
    if e[2].kind != nnkNilLit: cause.add nnkDiscardStmt.newTree(e[2])
    e = e[1]
  let made = newCall(bindSym"pyNew")
  if e.kind in {nnkCall, nnkCommand}:
    for part in e: made.add part
  else:
    made.add e
  let cls = made[1]
  let thrown = newCall(bindSym"pyThrown", e)
  result = quote do:
    `cause`
    when compiles(default(`cls`)): `made` else: `thrown`

type PyCaughtAs*[N: static[int]] = object of CatchableError
template pyCaught*(cls: typed; n: static[int]): typedesc = PyCaughtAs[n]
  ## `except X`, of a class `X` that is no exception type of Nim's (one a
  ## module makes or imports from Python), as the checker writes it: `X` is
  ## read, and any exception is caught. (`n` tells a `try`'s branches apart.)

proc pyResult*(): PyDyn {.discardable.} = discard
  ## What a call of a Python object gives: a statement may leave it unused.
proc pyMade*[T](cls: typedesc[T]): T {.discardable.} = discard

# A Python exception has any attribute (`e.args`, `e.errno`, ...), as a
# Python object has.
template `.`*(e: ref Exception; field: untyped): PyDyn = PyDyn()
template `.=`*(e: ref Exception; field: untyped; value: typed) = discard
template `.()`*(e: ref Exception; field: untyped;
                args: varargs[untyped]): PyObject = pyResult()

# --- Python literals and constructors ---------------------------------------

converter toPyTuple*[T: tuple](x: T): PyTuple = discard   ## `(a, b)`
converter toPy*[T: tuple](x: T): PyObject = discard
converter toPyList*(x: array[0, PyObject]): PyList = discard   ## `[]`
converter toPySet*[T](x: set[T]): PySet = discard              ## `{a, b}`
converter toPy*[T](x: set[T]): PyObject = discard

proc comprehended(n: NimNode): NimNode =
  ## What a comprehension's body reads, as statements.
  if n.kind == nnkPrefix and n[0].eqIdent("@~") and n[1].kind == nnkTableConstr:
    return comprehended(n[1])   # a dict comprehension's `{key: value}`
  case n.kind
  of nnkPar, nnkStmtList, nnkStmtListExpr:
    result = newStmtList()
    for it in n: result.add comprehended(it)
  of nnkForStmt:
    result = n.copyNimTree
    result[^1] = comprehended(n[^1])
  of nnkIfStmt, nnkIfExpr:
    result = nnkIfStmt.newTree
    for branch in n:
      let b = branch.copyNimTree
      b[^1] = comprehended(branch[^1])
      result.add (if b.kind == nnkElifExpr: nnkElifBranch.newTree(b[0], b[1])
                  elif b.kind == nnkElseExpr: nnkElse.newTree(b[0]) else: b)
  of nnkTableConstr:
    result = newStmtList()
    for pair in n:
      result.add nnkDiscardStmt.newTree(pair[0])
      result.add nnkDiscardStmt.newTree(pair[1])
  of nnkLetSection, nnkVarSection:
    result = n
  else:
    result = nnkDiscardStmt.newTree(n)

proc isTable(n: NimNode): bool =
  case n.kind
  of nnkTableConstr: true
  of nnkPrefix: n[0].eqIdent("@~") and isTable(n[1])
  of nnkPar, nnkStmtList, nnkStmtListExpr, nnkForStmt, nnkElifExpr,
      nnkElifBranch, nnkElseExpr, nnkElse: n.len > 0 and isTable(n[^1])
  of nnkIfStmt, nnkIfExpr: n.len > 0 and isTable(n[0])
  else: false

macro `@~`*(lit: untyped): untyped =
  ## A Python literal. The checker writes `@~` before each `[...]`, `{...}`
  ## and comprehension: `[for x in xs: e]`, `{for k, v in d: {k: v}}`,
  ## `(for x in xs: e)`. A list of like C values stays Nim's own array, and
  ## of like Python values it is a `PyListOf` them; of unlike values it is
  ## a `PyList`. A set that is not Nim's own is a `PySet`.
  let comp = lit.len == 1 and lit[0].kind == nnkForStmt
  let made =
    if lit.kind == nnkBracket: bindSym"PyList"
    elif lit.kind == nnkTableConstr: bindSym"PyDict"
    elif lit.kind != nnkCurly: bindSym"PyObject"
    elif comp and isTable(lit[0]): bindSym"PyDict"
    else: bindSym"PySet"
  let read = newStmtList()
  if lit.kind == nnkTableConstr:
    read.add comprehended(lit)
  elif comp:
    read.add comprehended(lit[0])
  else:
    var plain = lit.len > 0
    for it in lit:
      if it.kind notin {nnkIntLit .. nnkFloat64Lit}: plain = false
      read.add nnkDiscardStmt.newTree(it)
    if plain: return lit   # (numbers take the type that is expected of them)
  let python = quote do:
    block:
      `read`
      `made`()
  if comp or lit.len == 0 or lit.kind == nnkTableConstr:
    result = python
  elif lit.kind == nnkBracket:
    let first = lit[0]
    result = quote do:
      when not compiles(`lit`): `python`
      elif typeof(`first`) is (ref | string | tuple):
        block:
          `read`
          PyListOf[typeof(`first`)]()
      else: `lit`
  else:
    let first = lit[0]
    result = quote do:
      when compiles(`lit`): `lit`
      elif compiles([`lit`]):   # (as a list's items: of one type)
        block:
          `read`
          PySetOf[typeof(`first`)]()
      else: `python`

# Python's own names for the classes make an instance. (`PyDict(x)` is a
# Nim conversion, of a Python object only: a proc named as the type would
# make `PyDict()` and `PyListOf[PyInt]` ambiguous.)
proc dict*(args: varargs[PyObject, toPy]): PyDict = discard
proc list*(args: varargs[PyObject, toPy]): PyList = discard
proc frozenset*(args: varargs[PyObject, toPy]): PyObject = discard
proc bytes*(args: varargs[PyObject, toPy]): PyBytes = discard
proc bytearray*(args: varargs[PyObject, toPy]): PyObject = discard
proc memoryview*(args: varargs[PyObject, toPy]): PyObject = discard

converter toFloat*(x: PyObject): float = discard
converter toInt*(x: PyObject): int = discard
converter toCint*(x: PyObject): cint = discard
converter toBool*(x: PyObject): bool = discard
converter toInt8*(x: PyObject): int8 = discard
converter toInt16*(x: PyObject): int16 = discard
converter toInt64*(x: PyObject): int64 = discard
converter toUint8*(x: PyObject): uint8 = discard
converter toUint16*(x: PyObject): uint16 = discard
converter toUint32*(x: PyObject): uint32 = discard
converter toUint64*(x: PyObject): uint64 = discard
converter toUint*(x: PyObject): uint = discard
converter toFloat32*(x: PyObject): float32 = discard
converter toStr*(x: PyObject): PyStr = discard

# What comes of a dynamic access is taken for the class that is expected, as
# Cython takes it (with a check when it runs). The checker declares the same
# of each class of a module.
converter dynDict*(x: PyDyn): PyDict = discard
converter dynList*(x: PyDyn): PyList = discard
converter dynTuple*(x: PyDyn): PyTuple = discard
converter dynSet*(x: PyDyn): PySet = discard
converter dynBytes*(x: PyDyn): PyBytes = discard
converter dynInt*(x: PyDyn): PyInt = discard
converter dynFloat*(x: PyDyn): PyFloat = discard
converter dynBool*(x: PyDyn): PyBool = discard
converter toDyn*(x: PyObject): PyDyn = discard
  # (Not of a class's instance: with a converter to an object, any name
  # would be an attribute of it.)
converter toChars*(x: PyObject): ptr cchar = discard

# C's `char*` and Python's `str` and `bytes`, which Cython converts.
converter charsToStr*(x: ptr cchar): PyStr = discard
converter charsToBytes*(x: ptr cchar): PyBytes = discard
converter charsToPy*(x: ptr cchar): PyObject = discard
converter charsToStr*[N](x: array[N, cchar]): PyStr = discard
converter bytesToChars*(x: PyBytes): ptr cchar = discard
converter bytesToUchars*(x: PyBytes): ptr uint8 = discard
converter strToChars*(x: string): ptr cchar = discard
converter strTruth*(x: string): bool = discard   ## `if name:`
converter ptrTruth*[T](x: ptr T): bool = discard
converter floatTruth*(x: SomeFloat): bool = discard
converter decayed*[N, T](x: array[N, T]): ptr T = discard
  ## C's array where a pointer to its first item is expected
converter ptrTruth*(x: pointer): bool = discard

proc `=@=`*[A, B](a: A; b: B): bool = discard
  ## Python's `a is b`, which the checker writes so: of any two values.
proc `!@=`*[A, B](a: A; b: B): bool = discard   ## `a is not b`
let NotImplemented*: PyObject = nil
let Ellipsis*: PyObject = nil   ## Python's `...`

template `.`*(o: PyObject; field: untyped): PyDyn = PyDyn()
template `.=`*(o: PyObject; field: untyped; value: typed) = discard
template `.()`*(o: PyObject; field: untyped; args: varargs[untyped]): PyDyn =
  pyResult()
template `()`*(o: PyObject; args: varargs[untyped]): PyDyn = pyResult()
  ## a call of a Python object
template `.()`*(s: string; field: untyped; args: varargs[untyped]): PyDyn =
  ## a `str`'s methods: `s.upper()`
  pyResult()

# --- Python classes ---------------------------------------------------------

type PyClassOf*[T] = object
  ## A class as a value: Python's `C(args)`, `C.attr`, `C[key]` and `C`
  ## itself, where to Nim `C` is a type. For a `{.pyclass.}` and for what is
  ## imported from Python, the checker reads `C` where a value is expected
  ## as `CPyClass`, which it declares as a `PyClassOf[C]`.

template `()`*[T](c: PyClassOf[T]; args: varargs[untyped]): T = pyMade(T)
# (What a class's attribute or method gives is taken for an instance, as an
# enum's member or an alternate constructor is: still any Python object.)
template `.`*[T](c: PyClassOf[T]; field: untyped): T = default(T)
template `.()`*[T](c: PyClassOf[T]; field: untyped;
                   args: varargs[untyped]): T = pyMade(T)
proc `[]`*[T](c: PyClassOf[T]; key: auto): T = discard
converter classObject*[T](c: PyClassOf[T]): PyObject = discard

proc pySubMember*(cls: string; self, field, args, value: NimNode;
                   names: openArray[string]; mode: int): NimNode =
  ## An attribute that a class does not have and one of its subclasses does:
  ## Python finds it when the object runs, so of the class itself (`cls`)
  ## it is a dynamic access, as of any Python object. The checker declares
  ## `.`, `.()` and `.=` (`mode` 0, 1, 2) of each such class, with the
  ## `names` that its subclasses add. Of any other name, and of a subclass,
  ## the access is read as it was written.
  let name = field.strVal
  let inst = self.getTypeInst
  let exact = inst.kind == nnkSym and inst.strVal == cls
  let known = name in names or (mode == 2 and name & "=" in names)
  if exact and known:
    result = newStmtList()
    if args != nil:
      for a in args:
        result.add nnkDiscardStmt.newTree(
          if a.kind == nnkExprEqExpr: a[1] else: a)
    if mode == 2: result.add nnkDiscardStmt.newTree(value)
    elif mode == 1: result.add newCall(bindSym"pyResult")
    else: result.add newCall(bindSym"PyDyn")
  else:
    let callee = ident(if mode == 2: name & "=" else: name)
    callee.copyLineInfo(field)
    result = newCall(callee, self)
    if args != nil:
      for a in args: result.add a
    if mode == 2: result.add value
    result.copyLineInfo(field)

let
  PyObjectPyClass* = PyClassOf[PyObject]()   ## `object()`
  PyDictPyClass* = PyClassOf[PyDict]()
  PyListPyClass* = PyClassOf[PyList]()
  PyTuplePyClass* = PyClassOf[PyTuple]()
  PySetPyClass* = PyClassOf[PySet]()
  PyBytesPyClass* = PyClassOf[PyBytes]()
  PyIntPyClass* = PyClassOf[PyInt]()
  PyFloatPyClass* = PyClassOf[PyFloat]()
  PyBoolPyClass* = PyClassOf[PyBool]()
  PyStrPyClass* = PyClassOf[PyStr]()

# --- C's conversions ---------------------------------------------------------
#
# (Not between the integer types, which C and Cython convert freely:
# converters for those make Nim's own `int64 < int32` ambiguous.)

converter cToBool*(x: SomeInteger): bool = discard   ## nonzero is true
converter cEnumToInt*(x: enum): cint = discard        ## an enum is an `int`

proc `[]`*[T](p: ptr T; i: SomeInteger): var T = p[]
  ## C's `p[i]`
# C's pointer arithmetic: typed as C types it, and no more checked than C
# checks it (a pointer does not say how much it points at).
proc `+`*[T](p: ptr T; n: SomeInteger): ptr T = discard
proc `-`*[T](p: ptr T; n: SomeInteger): ptr T = discard
proc `-`*[T](p, q: ptr T): int = discard
proc `+=`*[T](p: var ptr T; n: SomeInteger) = discard
proc `-=`*[T](p: var ptr T; n: SomeInteger) = discard
converter decayedAny*[N, T](x: array[N, T]): pointer = discard
proc `[]=`*[T](p: ptr T; i: SomeInteger; v: T) = discard   ## `p[i] = v`
proc `[]`*[T](p: ptr T; s: HSlice): PyBytes = discard
  ## `p[:n]`: the bytes of a C buffer

proc `or`*[A, B](a: A; b: B): B = discard
  ## Python's `a or b` of two unlike values: one of them. (Of two `bool`s
  ## or two integers it is Nim's.)
proc `and`*[A, B](a: A; b: B): B = discard

proc `+`*(a: PyObject; b: auto): PyDyn = discard
proc `-`*(a: PyObject; b: auto): PyDyn = discard
proc `*`*(a: PyObject; b: auto): PyDyn = discard
proc `/`*(a: PyObject; b: auto): PyDyn = discard
proc `div`*(a: PyObject; b: auto): PyDyn = discard
proc `mod`*(a: PyObject; b: auto): PyDyn = discard
proc `-`*(a: PyObject): PyDyn = discard
proc `+=`*(a: var PyObject; b: auto) = discard
proc `-=`*(a: var PyObject; b: auto) = discard
proc `*=`*(a: var PyObject; b: auto) = discard
proc `/=`*(a: var PyObject; b: auto) = discard
proc `==`*(a: PyObject; b: auto): bool = discard
proc `<`*(a: PyObject; b: auto): bool = discard
proc `<=`*(a: PyObject; b: auto): bool = discard
{.push warning[InvalidCmpOp]: off.}
proc `>`*(a: PyObject; b: auto): bool = discard
proc `>=`*(a: PyObject; b: auto): bool = discard
{.pop.}
proc `$`*(a: PyObject): string = discard
proc len*(a: PyObject): int = discard
proc contains*(a: PyObject; b: auto): bool = discard
proc `[]`*(a: PyObject; i: auto): PyDyn = discard
proc `[]=`*(a: PyObject; i, v: auto) = discard
proc `[]`*(a: PyObject; i, j: auto): PyDyn = discard   ## `a[i, j]`
proc `[]=`*(a: PyObject; i, j, v: auto) = discard
proc `[]`*(a: PyObject; i, j, k: auto): PyDyn = discard
proc `[]=`*(a: PyObject; i, j, k, v: auto) = discard
proc `[]`*(a: PyList; s: HSlice): PyList = discard
proc `[]`*(a: PyList; i: int | BackwardsIndex): PyDyn = discard
iterator items*(a: PyObject): PyDyn = discard
iterator range*[T: SomeInteger](stop: T): T = discard
  ## Python's `range`: a loop over it counts like a Nim range
iterator range*[T: SomeInteger](start, stop: T; step: T = 1): T = discard
proc range*(stop: SomeInteger): PyObject = discard   ## (as a value)
proc range*(start, stop: SomeInteger; step: int = 1): PyObject = discard
iterator items*[T](a: PyListOf[T] | PySetOf[T]): T = discard
proc `[]`*[T](a: PyListOf[T]; i: int | BackwardsIndex): T = discard
iterator pairs*(a: PyObject): (PyDyn, PyDyn) = discard

# Python unpacks any object: `a, (b, c) = x`, `for a, (b, c) in xs`. Where a
# module does, the checker writes `pyUnpack[S] x` and `pyEach[S] xs`, `S` the
# tuple of the names (each a `PyObject`).
iterator pyEach*[S](xs: auto): S =
  var none: S
  if false: yield none
proc pyUnpack*[S](x: PyObject): S = discard
template pyUnpack*[S](x: tuple): untyped = x   ## (a tuple is Nim's to unpack)
iterator pairs*[T](a: PyListOf[T]): (int, T) = discard
  ## `enumerate`: an index and an item
proc add*(a: PyList; x: auto) = discard
proc keys*(a: PyDict): PyList = discard
proc values*(a: PyDict): PyList = discard
proc toTable*[K, V](pairs: openArray[(K, V)]): PyDict = discard
proc toTable*(d: PyDict): PyDict = discard
iterator items*(a: ref RootObj): PyDyn = discard
  ## a class's instance may be iterated (`__iter__`), and asked `x in it`
proc contains*(a: ref RootObj; b: auto): bool = discard

macro pySpread*(call: varargs[untyped]): untyped =
  ## `f(a, *args, **kwargs)`, which the checker writes as
  ## `pySpread(f, a, *args, **kwargs)`: the arguments are read, and what
  ## the call gives is any object.
  result = newStmtList()
  for i, arg in call:
    var e = arg
    if i == 0:
      if e.kind != nnkDotExpr: continue   # (the callee's name)
      e = e[0]
    elif e.kind == nnkExprEqExpr: e = e[1]
    elif e.kind == nnkPrefix and (e[0].eqIdent("*") or e[0].eqIdent("**")):
      e = e[1]
    result.add nnkDiscardStmt.newTree(e)
  result.add newCall(bindSym"pyResult")
  ## `{k: v, ...}.toTable` is a dict literal.

proc className*[T: ref](x: T): string = discard
  ## `x.className` is `x.__class__.__name__`: the name of x's run-time class.

proc classModule*[T: ref](x: T): string = discard
  ## `x.classModule` is `x.__class__.__module__`: the module of x's class.

# --- f-strings ---------------------------------------------------------------

proc pyFormat(parts: varargs[PyObject, toPy]): string = discard

template pyNames*(names: varargs[untyped]) = discard
  ## The names inside a proc's f-strings, which the checker writes at its
  ## start: Nim puts declarations in order by the names that each has.

proc setInfo(n, at: NimNode) =
  n.copyLineInfo(at)
  for child in n: setInfo(child, at)

proc fstring(lit: NimNode): NimNode =
  ## The expressions of a Python f-string, for the checker: `{x}`,
  ## `{x!r}`, `{x:>8}` and `{x:{width}}` (`{{` is a brace).
  let s = lit.strVal
  result = newCall(bindSym"pyFormat")
  var i = 0
  while i < s.len:
    if s[i] != '{':
      inc i
    elif i + 1 < s.len and s[i + 1] == '{':
      i += 2
    else:
      var depth = 0
      var stop, close = -1   # where the expression ends; the closing brace
      var quote = '\0'
      var k = i + 1
      while k < s.len:
        let c = s[k]
        if quote != '\0':
          if c == quote: quote = '\0'
        elif c in {'\'', '"'}: quote = c
        elif c in {'(', '[', '{'}: inc depth
        elif c in {')', ']'}: dec depth
        elif c == '}':
          if depth == 0:
            close = k
            break
          dec depth
        elif depth == 0 and stop < 0 and (c == ':' or (c == '!' and
            k + 2 < s.len and s[k + 1] in {'r', 's', 'a'} and
            s[k + 2] in {'}', ':'})):
          stop = k
        inc k
      if close < 0:
        error("unmatched '{' in the format string", lit)
      let text = s[i + 1 ..< (if stop >= 0: stop else: close)]
      var e: NimNode
      try:
        e = parseExpr(text)
      except ValueError:
        error("not an expression in the format string: " & text, lit)
      setInfo(e, lit)
      result.add e
      i = close + 1

macro `&`*(format: string{lit}): string = fstring(format)
  ## `&"{name}: {value!r}"` is Python's `f"..."`.
macro fmt*(format: string{lit}): string = fstring(format)
macro f*(format: string{lit}): string = fstring(format)

# --- Python builtins --------------------------------------------------------

proc pyAnswer(): bool = discard   # (not a constant: both branches are checked)

template isinstance*(x: typed; cls: untyped): bool = pyAnswer()
  ## `cls` is a class or a tuple of classes
template issubclass*(cls, base: untyped): bool = pyAnswer()
proc getattr*(o: auto; name: string): PyDyn = discard
proc getattr*(o: auto; name: string; default: auto): PyDyn = discard
proc setattr*(o: auto; name: string; value: auto) = discard
proc hasattr*(o: auto; name: string): bool = discard
proc delattr*(o: auto; name: string) = discard
proc callable*(o: auto): bool = discard
proc str*(x: auto): string = discard
proc hash*(x: auto): int = discard
proc slice*(args: varargs[PyObject, toPy]): PyObject = discard
proc all*(x: PyObject): bool = discard
proc any*(x: PyObject): bool = discard
proc id*(x: auto): int = discard
proc iter*(x: auto): PyObject = discard
proc next*(it: PyObject): PyDyn = discard
proc next*(it: PyObject; default: auto): PyDyn = discard
proc sorted*(x: auto): PyList = discard
proc reversed*(x: auto): PyObject = discard
proc enumerate*(x: auto): PyObject = discard
proc zip*(a: auto; rest: varargs[PyObject, toPy]): PyObject = discard
proc sum*(x: PyObject): PyDyn = discard
proc print*(args: varargs[PyObject, toPy]) = discard
proc `**`*[T: SomeNumber](a: T; b: SomeNumber): T = discard
proc `**`*(a: PyObject; b: auto): PyDyn = discard

type CythonModule* = object
const cython* = CythonModule()
  ## `cython.critical_section(x)` and the rest of Cython's own module
template `.()`*(m: CythonModule; f: untyped; args: varargs[untyped]): PyObject =
  pyResult()
template `.`*(m: CythonModule; f: untyped): PyObject = PyObject()

# --- Python statements ------------------------------------------------------

proc pyEnter(ctx: auto): PyObject {.discardable.} = discard

macro with*(args: varargs[untyped]): untyped =
  ## `with ctx:` and `with ctx as name:`
  result = newStmtList()
  for i in 0 ..< args.len - 1:
    let ctx = args[i]
    if ctx.kind == nnkInfix and ctx[0].eqIdent("as"):
      result.add newVarStmt(ctx[2], newCall(bindSym"pyEnter", ctx[1]))
    else:
      result.add newCall(bindSym"pyEnter", ctx)
  result.add args[^1]

template global*(names: varargs[untyped]) = discard
  ## `global name`: the proc assigns to the module's variable
template del*(targets: varargs[untyped]) = discard
template yieldFrom*(source: untyped) = discard source
  ## `yield from source`

proc b*(s: string): PyBytes = discard
  ## `b"..."` is a bytes literal.

let `=name`*: string = ""
  ## The module's `__name__`. (`x.`=name`` on a Python object is an ordinary
  ## dynamic attribute.)

proc super*(): PyObject = discard
  ## Python's `super()`, as in ``super().`=init`(args)``.

proc pyOr*[T](a: T; rest: varargs[T]): T = discard
  ## Python's value-returning `a or b` (Nim's `or` is bitwise on integers).
proc pyAnd*[T](a: T; rest: varargs[T]): T = discard
  ## Python's value-returning `a and b`.

type PyBuiltins* = object
const builtins* = PyBuiltins()
  ## `builtins.id(x)` calls Python's builtin where `id(x)` would mean `x.id`.
template `.()`*(b: PyBuiltins; f: untyped; args: varargs[untyped]): PyObject =
  pyResult()

template `=new`*[T: ref](cls, same: typedesc[T]; args: varargs[untyped]): T =
  ## ``C.`=new`(C, args)`` is `C.__new__(C, args)`: an instance of the class
  ## whose `=init` has not run.
  default(T)

# --- What a dynamic access gives ---------------------------------------------

# The operators of a Python object, again: a `PyDyn` is otherwise taken for
# a `str` or a number before it is taken for an object.
{.push warning[InvalidCmpOp]: off.}
proc `+`*(a: PyDyn; b: auto): PyDyn = discard
proc `-`*(a: PyDyn; b: auto): PyDyn = discard
proc `*`*(a: PyDyn; b: auto): PyDyn = discard
proc `/`*(a: PyDyn; b: auto): PyDyn = discard
proc `div`*(a: PyDyn; b: auto): PyDyn = discard
proc `mod`*(a: PyDyn; b: auto): PyDyn = discard
proc `-`*(a: PyDyn): PyDyn = discard
proc `+=`*(a: var PyDyn; b: auto) = discard
proc `-=`*(a: var PyDyn; b: auto) = discard
proc `*=`*(a: var PyDyn; b: auto) = discard
proc `/=`*(a: var PyDyn; b: auto) = discard
proc `==`*(a: PyDyn; b: auto): bool = discard
proc `<`*(a: PyDyn; b: auto): bool = discard
proc `<=`*(a: PyDyn; b: auto): bool = discard
proc `>`*(a: PyDyn; b: auto): bool = discard
proc `>=`*(a: PyDyn; b: auto): bool = discard
proc `$`*(a: PyDyn): string = discard
proc len*(a: PyDyn): int = discard
proc contains*(a: PyDyn; b: auto): bool = discard
proc `[]`*(a: PyDyn; i: auto): PyDyn = discard
proc `[]=`*(a: PyDyn; i, v: auto) = discard
proc `[]`*(a: PyDyn; i, j: auto): PyDyn = discard
proc `[]=`*(a: PyDyn; i, j, v: auto) = discard
proc `**`*(a: PyDyn; b: auto): PyDyn = discard
{.pop.}
