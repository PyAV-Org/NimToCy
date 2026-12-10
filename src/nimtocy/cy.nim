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
  KwOnly* = object               ## `_: KwOnly` is the bare `*` of a signature
  PosOnly* = object              ## `_: PosOnly` is `/`
  MemoryView*[T] = ptr UncheckedArray[T]   ## `T[:]`
  MemoryViewC*[T] = ptr UncheckedArray[T]  ## `T[::1]`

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
  let made = newCall(bindSym"pyNew")
  if e.kind in {nnkCall, nnkCommand}:
    for part in e: made.add part
  else:
    made.add e
  let cls = made[1]
  let thrown = newCall(bindSym"pyThrown", e)
  result = quote do:
    when compiles(default(`cls`)): `made` else: `thrown`

# A Python exception has any attribute (`e.args`, `e.errno`, ...), as a
# Python object has.
template `.`*(e: ref Exception; field: untyped): PyObject = PyObject()
template `.=`*(e: ref Exception; field: untyped; value: typed) = discard
template `.()`*(e: ref Exception; field: untyped;
                args: varargs[untyped]): PyObject = PyObject()

# --- Python literals and constructors ---------------------------------------

converter toPyTuple*[T: tuple](x: T): PyTuple = discard   ## `(a, b)`
converter toPyList*(x: array[0, PyObject]): PyList = discard   ## `[]`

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

template `.`*(o: PyObject; field: untyped): PyObject = PyObject()
template `.=`*(o: PyObject; field: untyped; value: typed) = discard
template `.()`*(o: PyObject; field: untyped; args: varargs[untyped]): PyObject =
  PyObject()
template `()`*(o: PyObject; args: varargs[untyped]): PyObject = PyObject()
  ## a call of a Python object

# --- Python classes ---------------------------------------------------------

type PyClassOf*[T] = object
  ## A class as a value: Python's `C(args)`, `C.attr`, `C[key]` and `C`
  ## itself, where to Nim `C` is a type. For a `{.pyclass.}` and for what is
  ## imported from Python, the checker reads `C` where a value is expected
  ## as `CPyClass`, which it declares as a `PyClassOf[C]`.

template `()`*[T](c: PyClassOf[T]; args: varargs[untyped]): T = default(T)
# (What a class's attribute or method gives is taken for an instance, as an
# enum's member or an alternate constructor is: still any Python object.)
template `.`*[T](c: PyClassOf[T]; field: untyped): T = default(T)
template `.()`*[T](c: PyClassOf[T]; field: untyped;
                   args: varargs[untyped]): T = default(T)
proc `[]`*[T](c: PyClassOf[T]; key: auto): T = discard
converter classObject*[T](c: PyClassOf[T]): PyObject = discard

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

proc `or`*[A, B](a: A; b: B): B = discard
  ## Python's `a or b` of two unlike values: one of them. (Of two `bool`s
  ## or two integers it is Nim's.)
proc `and`*[A, B](a: A; b: B): B = discard

proc `+`*(a: PyObject; b: auto): PyObject = discard
proc `-`*(a: PyObject; b: auto): PyObject = discard
proc `*`*(a: PyObject; b: auto): PyObject = discard
proc `/`*(a: PyObject; b: auto): PyObject = discard
proc `div`*(a: PyObject; b: auto): PyObject = discard
proc `mod`*(a: PyObject; b: auto): PyObject = discard
proc `-`*(a: PyObject): PyObject = discard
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
proc `[]`*(a: PyObject; i: auto): PyObject = discard
proc `[]=`*(a: PyObject; i, v: auto) = discard
proc `[]`*(a: PyList; s: HSlice): PyList = discard
proc `[]`*(a: PyList; i: int | BackwardsIndex): PyObject = discard
iterator items*(a: PyObject): PyObject = discard
iterator range*[T: SomeInteger](stop: T): T = discard
  ## Python's `range`: a loop over it counts like a Nim range
iterator range*[T: SomeInteger](start, stop: T; step: T = 1): T = discard
iterator items*[T](a: PyListOf[T] | PySetOf[T]): T = discard
proc `[]`*[T](a: PyListOf[T]; i: int | BackwardsIndex): T = discard
iterator pairs*(a: PyObject): (PyObject, PyObject) = discard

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
proc getattr*(o: auto; name: string): PyObject = discard
proc getattr*(o: auto; name: string; default: auto): PyObject = discard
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
proc next*(it: PyObject): PyObject = discard
proc next*(it: PyObject; default: auto): PyObject = discard
proc sorted*(x: auto): PyList = discard
proc reversed*(x: auto): PyObject = discard
proc enumerate*(x: auto): PyObject = discard
proc zip*(a: auto; rest: varargs[PyObject, toPy]): PyObject = discard
proc sum*(x: PyObject): PyObject = discard
proc print*(args: varargs[PyObject, toPy]) = discard
proc `**`*[T: SomeNumber](a: T; b: SomeNumber): T = discard
proc `**`*(a: PyObject; b: auto): PyObject = discard

type CythonModule* = object
const cython* = CythonModule()
  ## `cython.critical_section(x)` and the rest of Cython's own module
template `.()`*(m: CythonModule; f: untyped; args: varargs[untyped]): PyObject =
  PyObject()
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
  PyObject()

template `=new`*[T: ref](cls, same: typedesc[T]; args: varargs[untyped]): T =
  ## ``C.`=new`(C, args)`` is `C.__new__(C, args)`: an instance of the class
  ## whose `=init` has not run.
  default(T)
