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

import std/bitops
export bitops   # bitand/bitor/bitxor/bitnot: Python's `& | ^ ~`

type
  PyObject* = ref object of RootObj  ## any Python object (`object`)
  PyDict* = ref object of PyObject
  PyList* = ref object of PyObject
  PyTuple* = ref object of PyObject
  PySet* = ref object of PyObject
  PyBytes* = ref object of PyObject
  PyInt* = ref object of PyObject
  PyFloat* = ref object of PyObject
  PyBool* = ref object of PyObject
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
converter toPy*(x: string): PyObject = discard
converter toPy*(x: bool): PyObject = discard
converter toPy*(x: seq[PyObject]): PyList = discard
proc toPy*[T](x: T): PyObject = discard
  ## Explicit boxing, e.g. to mix types in `@[...]`; translates to `x`.

converter toFloat*(x: PyObject): float = discard
converter toInt*(x: PyObject): int = discard
converter toCint*(x: PyObject): cint = discard
converter toBool*(x: PyObject): bool = discard

template `.`*(o: PyObject; field: untyped): PyObject = PyObject()
template `.=`*(o: PyObject; field: untyped; value: typed) = discard
template `.()`*(o: PyObject; field: untyped; args: varargs[untyped]): PyObject =
  PyObject()

proc `+`*(a: PyObject; b: auto): PyObject = discard
proc `-`*(a: PyObject; b: auto): PyObject = discard
proc `*`*(a: PyObject; b: auto): PyObject = discard
proc `/`*(a: PyObject; b: auto): PyObject = discard
proc `div`*(a: PyObject; b: auto): PyObject = discard
proc `mod`*(a: PyObject; b: auto): PyObject = discard
proc `-`*(a: PyObject): PyObject = discard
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
