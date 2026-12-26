## Declarations that let the real Nim checker (`nim check`) understand
## nimext source. `nimext --check` imports this module implicitly; to get
## the same in an editor (nimsuggest), add `--import:"nimext/prelude"` to the
## project's `config.nims`/`nim.cfg`, or `import nimext/prelude` in the file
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
import ./pytypes
export pytypes   # PyObject, PyDict, ... and Python's exception classes

type
  ConstPointer* = pointer
    ## `ptr Const[void]`, as the checker writes it: C's `const void *`.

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
  PyListOf*[T] = ref object of PyList
    ## `list[T]`: its items are `T`s, Python objects or classes (nimext
    ## says so: see `cType`)
  PySetOf*[T] = ref object of PySet    ## `set[T]`
  PyDictOf*[K, V] = PyDict       ## `dict[K, V]`
  PyTupleOf*[T] = ref object of PyTuple
    ## `tuple[T, ...]`: its items are `T`s, Python objects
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
macro `[]`*(m: PyLiteralMaker; values: varargs[untyped]): untyped =
  ## `Literal["a", "b"]`: one of these values. (The checker reads it, as a
  ## type, as the type of this: a `str`, a `PyInt`, or any object.)
  var strings, ints = values.len > 0
  for v in values:
    if v.kind notin {nnkStrLit .. nnkTripleStrLit}: strings = false
    if v.kind notin {nnkIntLit .. nnkUInt64Lit}: ints = false
  if strings: newCall(bindSym"PyStr")
  elif ints: newCall(bindSym"PyInt")
  else: newCall(bindSym"PyObject")

# --- nimext pragmas --------------------------------------------------------

template cpdef*() {.pragma.}     ## `cpdef` / `@cython.ccall`
template capi*(pattern: string) {.pragma.}
  ## The C that a back end (nimext) writes for a call of a proc of Python's
  ## here, with `#1`, `#2` for its arguments as Python objects and `$1`,
  ## `$2` as C values. How it reports an error follows from the result's
  ## type: NULL for an object; `< 0` for a `bool` or no result; -1 with an
  ## exception set for a number. `raises: []` for none.
template capiBuiltin*(name: string) {.pragma.}
  ## A call of one of Python's builtins, `name`, as a back end writes it:
  ## the arguments passed as objects, and the result converted to the
  ## proc's result.
template def*() {.pragma.}       ## plain Python `def`
template borrowed*() {.pragma.}
  ## A C function's object result that is not the caller's: a borrowed
  ## reference (`PyTuple_GetItem`'s). Without it, an object an imported
  ## function returns is a new one (`PyUnicode_EncodeFSDefault`'s), as
  ## Cython's `object` result is; NULL is an error either way.
template py*() {.pragma.}        ## alias of `def`
template readonly*() {.pragma.}  ## `cdef readonly` attribute
template public*() {.pragma.}    ## `cdef public` attribute
template withGil*() {.pragma.}   ## `with gil` / `@cython.with_gil`
template nogil*() {.pragma.}
  ## `nogil` function / `cdef extern from ... nogil` (Nim itself has no
  ## `nogil` pragma; it is declared here). Works with `{.push.}`.

template property*() {.pragma.}      ## `@property` (the setter is `name=`)
template classmethod*() {.pragma.}
  ## `@classmethod`: `cls: typedesc[C]` is the class it is called on. (Without
  ## it, a first parameter `typedesc[C]` makes a static method.)
template pyclass*() {.pragma.}       ## a plain Python class
template noGcClear*() {.pragma.}     ## `@cython.no_gc_clear`: see the README
template noPythonNew*() {.pragma.}
  ## A class that Python cannot make (`C()` raises TypeError), and its
  ## subclasses: its module makes one by `new(C)`
template bases*(b: untyped) {.pragma.}         ## Python class bases
template annotation*(doc: string) {.pragma.}   ## class attribute annotation
template decorator*(d: untyped) {.pragma.}     ## any other `@decorator`
template exceptval*(v: untyped) {.pragma.}     ## `except v`
template exceptvalCheck*(v: untyped) {.pragma.} ## `except? v`
template binding*() {.pragma.}       ## `@cython.binding(True)`
template anonymous*() {.pragma.}     ## anonymous extern enum
template incompleteEnum*() {.pragma.} ## extern enum with no listed values
template ctypedef*() {.pragma.}      ## `ctypedef struct` (not `cdef struct`)
template verbatim*(code: string) {.pragma.}  ## C code for `cdef extern from *`

# --- GIL blocks ---------------------------------------------------------------

# (Not named `nogil:`/`gil:` so they cannot clash with the `nogil` pragma.)

proc pySaveThread*(): pointer {.capi: "(void *)PyEval_SaveThread()", raises: [].} = discard
proc pyRestoreThread*(state: pointer) {.capi: "PyEval_RestoreThread((PyThreadState *)$1)", raises: [].} = discard
proc pyGilEnsure*(): cint {.capi: "(int)PyGILState_Ensure()", raises: [].} = discard
proc pyGilRelease*(state: cint) {.capi: "PyGILState_Release((PyGILState_STATE)$1)", raises: [].} = discard

template releaseGil*(body: untyped) =
  ## `with cython.nogil:` -- release the GIL for `body`. (No scope of its
  ## own, as Cython's has none. nimext reads the thread's state saved before
  ## `body` and restored after, and restores it however `body` ends.)
  let gilSaved = pySaveThread()
  {.push warning[UnreachableCode]: off.}   # (the restore, after a body
  body                                     # that leaves)
  pyRestoreThread(gilSaved)
  {.pop.}

template acquireGil*(body: untyped) =
  ## `with cython.gil:` -- reacquire the GIL inside a released region.
  let gilState = pyGilEnsure()
  {.push warning[UnreachableCode]: off.}   # (the restore, after a body
  body                                     # that leaves)
  pyGilRelease(gilState)
  {.pop.}

# --- Python object model -------------------------------------------------

proc pyImport*(name: string): PyObject {.capi: "__ntc_import_mod(#1)".} = discard
  ## Used by `--check` for `import py/<module>`.

converter toPy*(x: SomeNumber): PyObject = discard
converter toPyInt*(x: SomeInteger): PyInt = discard       ## `n: PyInt = 0`
converter toPyFloat*(x: SomeNumber): PyFloat = discard
converter toPyBool*(x: bool): PyBool = discard
# A `bool` is 0 or 1 where C wants an integer: `f(not writeable, flags)`.
converter boolCint*(x: bool): cint = discard
converter boolCuint*(x: bool): cuint = discard
converter boolInt*(x: bool): int = discard
converter boolInt64*(x: bool): int64 = discard
converter boolUint8*(x: bool): uint8 = discard
converter boolInt8*(x: bool): int8 = discard
converter boolInt16*(x: bool): int16 = discard
converter boolUint16*(x: bool): uint16 = discard
converter boolUint64*(x: bool): uint64 = discard
converter boolUint*(x: bool): uint = discard
# `a and b` of an integer and a `bool` is a type mismatch, as it is to Nim:
# one is bitwise and the other logical. (Said here: with a `bool` taken for
# a C integer and an integer for a condition, Nim alone would call it
# ambiguous.)
proc `and`*(a: SomeInteger; b: bool): bool {.error: "type mismatch: `and` of an integer and a `bool`; write `a != 0 and b`".}
proc `and`*(a: bool; b: SomeInteger): bool {.error: "type mismatch: `and` of a `bool` and an integer; write `a and b != 0`".}
proc `or`*(a: SomeInteger; b: bool): bool {.error: "type mismatch: `or` of an integer and a `bool`; write `a != 0 or b`".}
proc `or`*(a: bool; b: SomeInteger): bool {.error: "type mismatch: `or` of a `bool` and an integer; write `a or b != 0`".}
# (and so a comparison of the two: `flag == 1`)
proc `==`*(a: SomeInteger; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `==`*(a: bool; b: SomeInteger): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
proc `<`*(a: SomeInteger; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `<`*(a: bool; b: SomeInteger): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
proc `<=`*(a: SomeInteger; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `<=`*(a: bool; b: SomeInteger): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
# (A Python object and a `bool` compare as Python's; an enum is its integer.)
proc `==`*(a: PyObject; b: bool): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: bool; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: SomeInteger | SomeFloat; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `<`*(a: SomeInteger | SomeFloat; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LT)".} = discard
proc `<=`*(a: SomeInteger | SomeFloat; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LE)".} = discard
proc `==`*[T: enum](a: T; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `==`*[T: enum](a: bool; b: T): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
proc `==`*[T: enum; P](a: T; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer".}
proc `==`*[T: enum; P](a: ptr P; b: T): bool {.error: "type mismatch: comparison of a pointer and an integer".}
proc `<`*(a: PyObject; b: bool): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LT)".} = discard
proc `<`*(a: bool; b: PyObject): bool = discard
proc `<`*[T: enum](a: T; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `<`*[T: enum](a: bool; b: T): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
proc `<`*[T: enum; P](a: T; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer".}
proc `<`*[T: enum; P](a: ptr P; b: T): bool {.error: "type mismatch: comparison of a pointer and an integer".}
proc `<=`*(a: PyObject; b: bool): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LE)".} = discard
proc `<=`*(a: bool; b: PyObject): bool = discard
proc `<=`*[T: enum](a: T; b: bool): bool {.error: "type mismatch: comparison of an integer and a `bool`".}
proc `<=`*[T: enum](a: bool; b: T): bool {.error: "type mismatch: comparison of a `bool` and an integer".}
proc `<=`*[T: enum; P](a: T; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer".}
proc `<=`*[T: enum; P](a: ptr P; b: T): bool {.error: "type mismatch: comparison of a pointer and an integer".}
# (A pointer does not compare with an integer, as it does not to Cython.)
proc `==`*[P](a: ptr P; b: SomeInteger): bool {.error: "type mismatch: comparison of a pointer and an integer; a pointer compares with `nil`".}
proc `==`*[P](a: SomeInteger; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer; a pointer compares with `nil`".}
proc `==`*[T: enum](a: T; b: ref RootObj): bool {.error: "type mismatch: comparison of an integer and a class's instance".}
proc `<`*[P](a: ptr P; b: SomeInteger): bool {.error: "type mismatch: comparison of a pointer and an integer; a pointer compares with `nil`".}
proc `<`*[P](a: SomeInteger; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer; a pointer compares with `nil`".}
proc `<`*[T: enum](a: T; b: ref RootObj): bool {.error: "type mismatch: comparison of an integer and a class's instance".}
proc `<=`*[P](a: ptr P; b: SomeInteger): bool {.error: "type mismatch: comparison of a pointer and an integer; a pointer compares with `nil`".}
proc `<=`*[P](a: SomeInteger; b: ptr P): bool {.error: "type mismatch: comparison of an integer and a pointer; a pointer compares with `nil`".}
proc `<=`*[T: enum](a: T; b: ref RootObj): bool {.error: "type mismatch: comparison of an integer and a class's instance".}
proc `<`*(a: bool; b: ref RootObj): bool {.error: "the class has no such operator".}
proc `<`*(a: ref RootObj; b: bool): bool {.error: "the class has no such operator".}
proc `<=`*(a: bool; b: ref RootObj): bool {.error: "the class has no such operator".}
proc `<=`*(a: ref RootObj; b: bool): bool {.error: "the class has no such operator".}
# (and so `a > 1`, which is Nim's `1 < a`)
proc `<`*(a: SomeInteger | SomeFloat; b: ref RootObj): bool
  {.error: "the class has no such operator".}
proc `<=`*(a: SomeInteger | SomeFloat; b: ref RootObj): bool
  {.error: "the class has no such operator".}
# Values that are never equal, as the translator says too: a `str` and a
# number or another of Python's builtins, or an enum's value. (`!=` is
# Nim's `not (a == b)`.)
proc `==`*(a: string; b: SomeNumber): bool {.error: "type mismatch: a `str` is never equal to a number".}
proc `==`*(a: SomeNumber; b: string): bool {.error: "type mismatch: a number is never equal to a `str`".}
proc `==`*(a: string; b: bool): bool {.error: "type mismatch: a `str` is never equal to a `bool`".}
proc `==`*(a: bool; b: string): bool {.error: "type mismatch: a `bool` is never equal to a `str`".}
# (but any Python object may be a `str`)
proc `==`*(a: string; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: ptr cchar; b: PyObject): bool = discard
  ## a C string and an object: the string as Cython makes it one
proc `==`*(a: PyObject; b: ptr cchar): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: string; b: PyDyn): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: PyDyn; b: string): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*[T: PyInt | PyFloat | PyBool | PyBytes | PyList | PyDict | PySet | PyTuple](a: string; b: T): bool {.error: "type mismatch: a `str` is never equal to another of Python's builtin types".}
proc `==`*[T: PyInt | PyFloat | PyBool | PyBytes | PyList | PyDict | PySet | PyTuple](a: T; b: string): bool {.error: "type mismatch: a `str` is never equal to another of Python's builtin types".}
proc `==`*[T: enum](a: T; b: string): bool {.error: "type mismatch: an enum's value is never equal to a `str`".}
proc `==`*[T: enum](a: string; b: T): bool {.error: "type mismatch: a `str` is never equal to an enum's value".}
proc `==`*(a: PyStr; b: PyObject): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: PyObject; b: PyStr): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: PyStr; b: PyDyn): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: PyDyn; b: PyStr): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `==`*(a: PyStr; b: SomeNumber): bool {.error: "type mismatch: a `str` is never equal to a number".}
proc `==`*(a: SomeNumber; b: PyStr): bool {.error: "type mismatch: a number is never equal to a `str`".}
proc `==`*(a: PyStr; b: bool): bool {.error: "type mismatch: a `str` is never equal to a `bool`".}
proc `==`*(a: bool; b: PyStr): bool {.error: "type mismatch: a `bool` is never equal to a `str`".}
proc `==`*[T: PyInt | PyFloat | PyBool | PyBytes | PyList | PyDict | PySet | PyTuple](a: PyStr; b: T): bool {.error: "type mismatch: a `str` is never equal to another of Python's builtin types".}
proc `==`*[T: PyInt | PyFloat | PyBool | PyBytes | PyList | PyDict | PySet | PyTuple](a: T; b: PyStr): bool {.error: "type mismatch: a `str` is never equal to another of Python's builtin types".}
# (two enums of unlike types, which `cEnumToInt` would compare as integers)
proc `==`*[A: enum; B: enum and not A](a: A; b: B): bool {.error: "type mismatch: comparison of two enums of different types".}
proc `==`*[T: enum](a: T; b: PyStr): bool {.error: "type mismatch: an enum's value is never equal to a `str`".}
proc `==`*[T: enum](a: PyStr; b: T): bool {.error: "type mismatch: a `str` is never equal to an enum's value".}
# One of C's enums compared with a Python object: Python's comparison, of
# the enum's integer. (To Nim alone each side could be taken for the other.)
proc `==`*[T: enum](a: T; b: PyObject): bool = discard
proc `<`*[T: enum](a: T; b: PyObject): bool = discard
proc `<=`*[T: enum](a: T; b: PyObject): bool = discard
proc `<`*[T: enum](a: PyObject; b: T): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LT)".} = discard
proc `<=`*[T: enum](a: PyObject; b: T): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LE)".} = discard
# (so of one of C's enums, which is its integer)
proc `and`*[T: enum](a: T; b: bool): bool {.error: "type mismatch: `and` of an integer and a `bool`; write `a != 0 and b`".}
proc `and`*[T: enum](a: bool; b: T): bool {.error: "type mismatch: `and` of a `bool` and an integer; write `a and b != 0`".}
proc `or`*[T: enum](a: T; b: bool): bool {.error: "type mismatch: `or` of an integer and a `bool`; write `a != 0 or b`".}
proc `or`*[T: enum](a: bool; b: T): bool {.error: "type mismatch: `or` of a `bool` and an integer; write `a or b != 0`".}
# (so of a `bool` and a Python object, which could be taken for either)
proc `and`*(a: bool; b: PyObject): bool = discard
proc `and`*(a: PyObject; b: bool): bool = discard
proc `or`*(a: bool; b: PyObject): bool = discard
proc `or`*(a: PyObject; b: bool): bool = discard
# (and of two Python objects, one of them, as of any two unlike values)
proc `and`*(a, b: PyObject): PyObject = discard
proc `or`*(a, b: PyObject): PyObject = discard
template `[]`*[T](a: openArray[T]; i: int): T = system.`[]`(a, i)
  ## Nim's `a[i]` of an openArray, in a generic proc's body too (where the
  ## converter below would take one of Python objects to a tuple)
converter argsTuple*(x: varargs[PyObject]): PyTuple = discard
converter argsObject*(x: varargs[PyObject]): PyObject = discard
  ## `*args`, handed on as a value: Python's tuple of them
converter toPy*(x: string): PyObject = discard
converter toPy*(x: bool): PyObject = discard
converter toPy*(x: seq[PyObject]): PyList = discard
converter toPy*[I](x: array[I, PyObject]): PyList = discard
  ## (`var x: PyList = [y]`: Nim's array, where a list is expected)
converter toPyListOf*[T: ref object](x: seq[T]): PyListOf[T] = discard
converter strsOf*(x: PyListOf[PyStr]): seq[string] = discard
  ## (`["a", "b"]`, Python's list in a `def`, where Nim's strings are
  ## expected: `execProcess(cmd, args = ["-c", code])`)
converter toPyListOf*[I; T: ref object](x: array[I, T]): PyListOf[T] = discard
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

proc pyExcClass*(T: typedesc): PyObject = discard
  ## One of Python's exception classes as a value in a tuple, as the checker
  ## writes it: `(RuntimeError, RuntimeError("..."), nil)`.
proc pyExcMade*(T: typedesc; args: varargs[PyObject, toPy]): PyObject = discard
  ## One made of it, there.
proc pyFrom*[E](e: E; cause: auto): E = discard
  ## `raise e from cause` (`from None`: `cause` is nil)

macro pyRaised*(e: untyped): untyped =
  var e = e
  var cause = newEmptyNode()
  # (not `cause != nil`: the VM takes a nil literal's node for nil)
  let caused = e.kind == nnkInfix and e[0].eqIdent("from")
  if caused:
    # `raise x from cause`: kept, for a back end (see `pyFrom`)
    cause = e[2]
    e = e[1]
  var made = newCall(bindSym"pyNew")
  if e.kind in {nnkCall, nnkCommand}:
    for part in e: made.add part
  else:
    made.add e
  let cls = made[1]
  var thrown = newCall(bindSym"pyThrown", e)
  if caused:
    let c = if cause.kind == nnkNilLit: newCall(bindSym"PyObject", cause)
            else: cause
    made = newCall(bindSym"pyFrom", made, c)
    thrown = newCall(bindSym"pyFrom", thrown, c)
  result = quote do:
    when compiles(default(`cls`)): `made` else: `thrown`

type PyCaughtAs*[N: static[int]] = object of CatchableError
template pyCatchable*(cls: typedesc) = discard
template pyCatchable*(cls: PyObject) =
  pyOwn(cls, "not a class, to be caught")
var pyCaughtClasses {.compileTime.}: seq[(int, seq[NimNode])]
  ## each `pyCaught`'s classes, by its `n`, for its branch's `pyCatching`
macro pyCaught*(n: static[int]; classes: varargs[untyped]): untyped =
  ## `except X` and `except (X, Y)`, of a class that is no exception type of
  ## Nim's (one a module makes or imports from Python), as the checker
  ## writes it: the classes are read, and any exception is caught. (`n`
  ## tells a `try`'s branches apart.)
  let read = newStmtList()
  var kept: seq[NimNode]
  for cls in classes:
    read.add newCall(bindSym"pyCatchable", cls)
    kept.add cls
  pyCaughtClasses.add (n, kept)
  result = quote do: typeof((`read`; PyCaughtAs[`n`]()))

proc pyCatchClass*(cls: typedesc) = discard
proc pyCatchClass*(cls: PyObject) = discard
macro pyCatching*(n: static[int]): untyped =
  ## The start of the body of `pyCaught`'s `except` branch, as the checker
  ## writes it: a `pyCatchClass` of each of its classes, which a back end
  ## (nimext) tests the exception against.
  result = newStmtList()
  for i in countdown(pyCaughtClasses.high, 0):
    if pyCaughtClasses[i][0] == n:
      for cls in pyCaughtClasses[i][1]:
        result.add newCall(bindSym"pyCatchClass", copyNimTree(cls))
      break

proc pyResult*(): PyDyn {.discardable.} = discard
  ## What a call of a Python object gives: a statement may leave it unused.

# A dynamic operation, as the typed tree keeps it for a back end: the
# object, the name, and each argument with its type.
type PyArg* = object   ## an argument of a dynamic call
proc pyArg*[T](x: T): PyArg = discard
proc pyArg*[T](x: typedesc[T]): PyArg = discard   ## a class, as a value
proc pyKwArg*[T](name: static[string]; x: T): PyArg = discard   ## `name = x`
proc pyKwArg*[T](name: static[string]; x: typedesc[T]): PyArg = discard
proc pyStarArg*[T](x: T): PyArg = discard     ## `*x`
proc pyStarKwArg*[T](x: T): PyArg = discard   ## `**x`
proc pyBox*[T](x: T): PyObject = discard
  ## a branch of an `if` that is an argument: any object, as to Python
proc pyGetAttr*[O](o: O; name: static[string]): PyDyn = discard   ## `o.name`
proc pySetAttr*[O, V](o: O; name: static[string]; value: V) = discard
  ## `o.name = value`
proc pyCallMethod*[O](o: O; name: static[string];
                      args: varargs[PyArg]): PyDyn {.discardable.} = discard
  ## `o.name(args)`
proc pyCall*[O](o: O; args: varargs[PyArg]): PyDyn {.discardable.} = discard
  ## `o(args)`

proc pyDynName(field: NimNode): string

proc pyWritten(e: NimNode): NimNode =
  ## The value of an argument as written: `x`, `name = x`, `*x` or `**x`.
  if e.kind == nnkExprEqExpr: e[1]
  elif e.kind == nnkPrefix and (e[0].eqIdent("**") or e[0].eqIdent("*")): e[1]
  else: e

proc pyArgOf(e: NimNode): NimNode =
  ## An argument of a dynamic call, as a back end reads it (see `PyArg`).
  if e.kind == nnkExprEqExpr:
    newCall(bindSym"pyKwArg", newLit(pyDynName(e[0])), e[1])
  elif e.kind == nnkPrefix and e[0].eqIdent("**"): newCall(bindSym"pyStarKwArg", e[1])
  elif e.kind == nnkPrefix and e[0].eqIdent("*"): newCall(bindSym"pyStarArg", e[1])
  else: newCall(bindSym"pyArg", e)

proc pyDynName(field: NimNode): string =
  if field.kind == nnkAccQuoted:
    for c in field: result.add c.strVal
  else: result = field.strVal

proc pyBoxed(n: NimNode): NimNode =
  ## `if c: a else: b`, whose branches Python lets differ: each boxed.
  if n.kind in {nnkIfExpr, nnkIfStmt}:
    result = n.kind.newTree()
    for branch in n:
      let b = branch.copyNimNode
      for i in 0 ..< branch.len - 1: b.add branch[i]
      b.add pyBoxed(branch[^1])
      result.add b
  elif n.kind in {nnkStmtList, nnkStmtListExpr} and n.len > 0:
    result = n.copyNimNode
    for i in 0 ..< n.len - 1: result.add n[i]
    result.add pyBoxed(n[^1])
  elif n.kind == nnkPar and n.len == 1 and n[0].kind in {nnkIfExpr, nnkIfStmt}:
    result = pyBoxed(n[0])
  elif n.kind in {nnkIfExpr, nnkIfStmt, nnkStmtList, nnkStmtListExpr, nnkPar}:
    result = n
  else:
    result = newCall(bindSym"pyBox", n)

proc pyLit*[T](made: T; items: varargs[PyArg]): T
proc pyLitMade(made, items: NimNode): NimNode =
  ## (`pyLit(made(), items)`: a literal that is no comprehension)
  let maker = newNimNode(nnkCall)
  maker.add made
  result = newNimNode(nnkCall)
  result.add(bindSym"pyLit", maker, items)

proc pyArgValue(n: NimNode): NimNode =
  if n.kind in {nnkIfExpr, nnkIfStmt} or (n.kind == nnkPar and n.len == 1 and
      n[0].kind in {nnkIfExpr, nnkIfStmt}): pyBoxed(n)
  else: n

proc pyDynArgs(call: NimNode; args: NimNode; top = true) =
  for a in args:
    if a.kind == nnkBracket and top and args.kind == nnkArgList:
      # (`f([a, b])`: a list, one argument, as in Python)
      let items = newNimNode(nnkBracket)
      for x in a: items.add newCall(bindSym"pyArg", pyArgValue(x))
      call.add newCall(bindSym"pyArg", pyLitMade(bindSym"PyList", items))
    elif a.kind in {nnkArgList, nnkBracket, nnkHiddenStdConv}:
      pyDynArgs(call, a, false)
    elif a.kind == nnkExprEqExpr:
      call.add newCall(bindSym"pyKwArg", newLit(pyDynName(a[0])),
        pyArgValue(a[1]))
    else: call.add newCall(bindSym"pyArg", pyArgValue(a))

proc pyDynOp(kind: int; o, field, args: NimNode): NimNode =
  ## 0: `o.field = args[0]`; 1: `o.field`; 2: `o.field(args)`;
  ## 3: `o(args)` (no field).
  case kind
  of 0:
    var value = args
    while value.kind in {nnkArgList, nnkBracket} and value.len == 1:
      value = value[0]
    result = newCall(bindSym"pySetAttr", o, newLit(pyDynName(field)), value)
  of 1: result = newCall(bindSym"pyGetAttr", o, newLit(pyDynName(field)))
  of 2:
    result = newCall(bindSym"pyCallMethod", o, newLit(pyDynName(field)))
    pyDynArgs(result, args)
  else:
    result = newCall(bindSym"pyCall", o)
    pyDynArgs(result, args)

macro pyOp*(kind: static[int]; o: untyped; field: untyped;
            args: varargs[untyped]): untyped =
  ## The templates' way to `pyDynOp` (`field` is `_` for a call).
  pyDynOp(kind, o, field, args)
proc pyMade*[T](cls: typedesc[T]): T {.discardable.} = discard

# A Python exception has any attribute (`e.args`, `e.errno`, ...), as a
# Python object has.
template `.`*(e: ref Exception; field: untyped): PyDyn = pyOp(1, e, field)
template `.=`*(e: ref Exception; field: untyped; value: typed) =
  pyOp(0, e, field, value)
template `.()`*(e: ref Exception; field: untyped;
                args: varargs[untyped]): PyObject = pyOp(2, e, field, args)

# --- Python literals and constructors ---------------------------------------

converter toPyTuple*[T: tuple](x: T): PyTuple = discard   ## `(a, b)`
converter toPy*[T: tuple](x: T): PyObject = discard
converter toPyList*(x: array[0, PyObject]): PyList = discard   ## `[]`
# (Nim's own set, `set[T]`, is no Python object: nothing makes one a `PySet`
# or a `PyObject` but what asks for it)

template pyItemOf*(x: typed): typedesc =
  ## The type of a Python list's or set's items of which `x` is one: a
  ## `PyStr` of a `string`.
  when typeof(x) is string: PyStr else: typeof(x)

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

proc pyLit*[T](made: T; items: varargs[PyArg]): T = discard
  ## A literal of Python's: what `made` is (`PyList()`), with a list's or
  ## set's items, or a dict's keys and values in turn, as a back end reads
  ## them.
proc pyComprehension*[T](made: T): T = discard
  ## What a comprehension makes (its loops are read before it).

proc pyNones*(k: int): PyDyn {.capi: "__ntc_nones($1)".} = discard
  ## `[nil, ...]`, of `k` Nones: a list of nothing yet
proc newPyList*(len: Natural): PyList {.capi: "__ntc_nones($1)".} = discard
  ## A list of `len` Nones, as `newSeq` makes a seq of `len` default items
proc newPyListOf*[T: ref object](len: Natural): PyListOf[T] {.capi: "__ntc_nones($1)".} = discard
  ## A list of `len` Nones, each a `T` that is not there yet (`nil`)

macro pyListAs*(T: typedesc; lit: untyped): untyped =
  ## `return [a, b]` where a list is expected, outside a `{.def.}` proc, as
  ## the checker writes it: of a `PyList` or `PyListOf[C]`, one made of the
  ## items, each as an argument is (`nil`, a subclass's); else Nim's.
  let items = newNimNode(nnkBracket)
  for x in lit:
    if x.kind == nnkNilLit:
      items.add newCall(bindSym"pyArg", newCall(bindSym"PyObject", x))
    else: items.add newCall(bindSym"pyArg", x)
  let made = pyLitMade(T, items)
  result = quote do:
    when `T` is PyList: `made`
    else: `lit`

proc pyNimOnly*[T](t: typedesc[T]): bool {.compileTime.} =
  ## Whether a `T` holds a Nim object (a `Table` is one), of which Python
  ## has none: a literal of such is Nim's own, an array, where Python's
  ## could not be made.
  when T is object: true
  elif T is tuple:
    var x: T
    for f in fields(x):
      when pyNimOnly(typeof(f)): return true
    false
  elif T is seq | array | openArray:
    pyNimOnly(typeof(block: (var x: T; x[x.low])))
  else: false

macro `@~`*(lit: untyped): untyped =
  ## A Python literal. The checker writes `@~` before each `[...]`, `{...}`
  ## and comprehension: `[for x in xs: e]`, `{for k, v in d: {k: v}}`,
  ## and before a `{.def.}` proc's `let t = (a, b)`, a `PyTuple`. A list of like C values stays Nim's own array, and
  ## of like Python values it is a `PyListOf` them; of unlike values it is
  ## a `PyList`. A set that is not Nim's own is a `PySet`. A list or a dict
  ## of what holds a Nim object stays Nim's own too: see `pyNimOnly`.
  # (Written for Nim's VM to run few steps. A node that is made here is
  # said to be where the node whose kind was last asked is: the order of
  # those questions is part of what this makes.)
  let count = lit.len
  let comp = count == 1 and lit[0].kind == nnkForStmt
  let kind = lit.kind
  var none, plain = count > 0
  var indexed = false
  var i = 0
  while i < count:
    let k = lit[i].kind
    if k != nnkNilLit: none = false
    if k < nnkIntLit or k > nnkFloat64Lit: plain = false
    if k == nnkExprColonExpr: indexed = true
    inc i
  if kind == nnkBracket:
    # `[nil]`: a list of nothing yet, which goes where any list is expected
    if none: return newCall(bindSym"pyNones", newLit(count))
    # (`[Red: 1, Green: 2]`: Nim's array by its indices)
    if indexed: return lit
  if plain and kind != nnkTupleConstr:
    return lit   # (numbers take the type that is expected of them)
  let made =
    if lit.kind == nnkBracket: bindSym"PyList"
    elif kind == nnkTableConstr: bindSym"PyDict"
    elif kind == nnkTupleConstr: bindSym"PyTuple"
    elif comp and isTable(lit[0]): bindSym"PyDict"
    else: bindSym"PySet"
  var python: NimNode
  # (a literal's items, each with its type, for a back end: see `pyLit`)
  let items = newNimNode(nnkBracket)
  if comp:
    # (a comprehension: what it reads, and then what it makes)
    let read = newStmtList()
    read.add comprehended(lit[0])
    python = quote do:
      block:
        `read`
        pyComprehension(`made`())
  else:
    i = 0
    while i < count:
      var x = lit[i]
      var more = false
      if kind == nnkTableConstr:   # (a key, and then its value)
        more = true
        x = x[0]
      while true:
        let isNil = x.kind == nnkNilLit   # (asked before `arg` is made)
        let arg = newNimNode(nnkCall)
        if isNil:
          let obj = newNimNode(nnkCall)
          obj.add(bindSym"PyObject", x)
          arg.add(bindSym"pyArg", obj)
        else:
          arg.add(bindSym"pyArg", x)
        items.add arg
        if not more: break
        more = false
        x = lit[i][1]
      inc i
    python = pyLitMade(made, items)
  if kind == nnkTableConstr and count > 0:
    # (`{k: v}`: Python's dict; Nim's own pairs where it could be none)
    let other = copyNimTree(python)
    result = quote do:
      when compiles(typeof(`lit`)):
        when pyNimOnly(typeof(`lit`)): `lit`
        else: `python`
      else: `other`
  elif comp or count == 0 or lit.kind in {nnkTableConstr, nnkTupleConstr}:
    result = python
  elif lit.kind == nnkBracket:
    let first = lit[0]
    let listOf = pyLitMade(nnkBracketExpr.newTree(bindSym"PyListOf",
      newCall(bindSym"pyItemOf", first)), items)
    result = quote do:
      when not compiles(`lit`): `python`
      elif typeof(`first`) is (ref object | string):
        `listOf`
      elif typeof(`first`) is tuple:
        # (Python's list of tuples: a `PyListOf` holds objects; Nim's own
        # array of what Python has no object for)
        when pyNimOnly(typeof(`first`)): `lit`
        else: `python`
      else: `lit`
  else:
    let first = lit[0]
    let asList = nnkBracket.newTree()
    for it in lit: asList.add it
    let setOf = pyLitMade(nnkBracketExpr.newTree(bindSym"PySetOf",
      newCall(bindSym"pyItemOf", first)), items)
    result = quote do:
      # (Nim's own set is of a small type: flags, chars)
      when compiles(`lit`) and typeof(`first`) is
          (enum | char | bool | int8 | uint8 | int16 | uint16): `lit`
      elif compiles(`asList`):   # (as a list's items: of one type)
        `setOf`
      else: `python`

proc intItem(it: NimNode): NimNode =
  ## (`-4`, which may be parsed as `-` of `4`: the literal)
  if it.kind == nnkPrefix and it[0].eqIdent("-") and it[1].kind in {nnkIntLit .. nnkInt64Lit}:
    newLit(-it[1].intVal)
  else: it

macro pyIntsSet*(lit: untyped): untyped =
  ## `{1, 2}` of int literals as Python's set: see `pyInInts`.
  result = newCall(bindSym"pyLit", newCall(bindSym"PySet"))
  for it in lit: result.add newCall(bindSym"pyArg", intItem(it))

macro pyNimInts(x: typed; lit: untyped): untyped =
  ## (Nim's own `x in {1, 2}`)
  let items = nnkCurly.newTree()
  for it in lit: items.add intItem(it)
  infix(x, "in", items)

template pyInInts*(x: typed; lit: untyped): bool =
  ## `x in {1, 2}`, of int literals, as the checker writes it: Python's set
  ## where `x` is an object (whose ints are any, -4 or 300), Nim's own where
  ## it is a number.
  when typeof(x) is (ref | string): pyIntsSet(lit).contains(x)
  else: pyNimInts(x, lit)

template pyNotInInts*(x: typed; lit: untyped): bool = not pyInInts(x, lit)
  ## `x notin {1, 2}`: see `pyInInts`.

# Python's own names for the classes make an instance. (`PyDict(x)` is a
# Nim conversion, of a Python object only: a proc named as the type would
# make `PyDict()` and `PyListOf[PyInt]` ambiguous.)
proc dict*(args: varargs[PyObject, toPy]): PyDict {.capiBuiltin: "dict".} = discard
proc list*(args: varargs[PyObject, toPy]): PyList {.capiBuiltin: "list".} = discard
proc frozenset*(args: varargs[PyObject, toPy]): PyObject {.capiBuiltin: "frozenset".} = discard
proc bytes*(args: varargs[PyObject, toPy]): PyBytes {.capiBuiltin: "bytes".} = discard
proc bytearray*(args: varargs[PyObject, toPy]): PyByteArray {.capiBuiltin: "bytearray".} = discard
proc memoryview*(args: varargs[PyObject, toPy]): PyObject {.capiBuiltin: "memoryview".} = discard

converter toFloat*(x: PyObject): float = discard
converter toInt*(x: PyObject): int = discard
converter toCint*(x: PyObject): cint = discard
converter toBool*(x: PyObject): bool = discard
proc `not`*(x: PyObject): bool {.capi: "PyObject_Not(#1)".} = discard
  ## `not obj`: Python's, of any object. (To Nim alone the object could as
  ## well be one of C's integers, whose `not` is another.)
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

# --- Python's str -------------------------------------------------------------

# `PyStr` is Python's `str`, an object, with what Nim's `string` has (as
# Python has it: `len` counts its code points, and `s[i]` is one of them)
# and Python's methods. Nim's `string` is Nim's own, UTF-8 bytes; each
# converts to the other where it is expected (and a literal is a `str`
# made once).
converter toPyStr*(x: string): PyStr = discard
converter toNimStr*(x: PyObject): string = discard
  ## a `str` where a `string` is expected (a TypeError if it is none)
# (Of a `PyStr` itself, `S`, where another object that converts to one
# would take the call from Nim's own: `a[i]` of a bytearray, `x & "s"`.)
type PyStrItself* = concept x
  x is PyStr
proc len*[S: PyStrItself](s: S): int {.magic: "LengthStr".}
proc high*[S: PyStrItself](s: S): int = discard
proc `[]`*[S: PyStrItself](s: S; i: int): char = discard
proc `[]`*[S: PyStrItself](s: S; i: BackwardsIndex): char = discard
proc `[]`*[S: PyStrItself; U, V](s: S; x: HSlice[U, V]): PyStr = discard
proc `&`*[S: PyStrItself](a, b: S): PyStr {.magic: "ConStrStr".}
proc `&`*[S: PyStrItself](a: S; b: string): PyStr {.magic: "ConStrStr".}
proc `&`*[S: PyStrItself](a: string; b: S): PyStr {.magic: "ConStrStr".}
proc `&`*[S: PyStrItself](a: S; b: char): PyStr {.magic: "ConStrStr".}
proc `&`*[S: PyStrItself](a: char; b: S): PyStr {.magic: "ConStrStr".}
proc add*[S: PyStrItself](s: var S; c: char) {.magic: "AppendStrCh".}
proc add*[S: PyStrItself](s: var S; t: S) {.magic: "AppendStrStr".}
proc add*[S: PyStrItself](s: var S; t: string) {.magic: "AppendStrStr".}
proc `&=`*[S: PyStrItself](s: var S; t: S) {.magic: "AppendStrStr".}
proc `&=`*[S: PyStrItself](s: var S; t: string) {.magic: "AppendStrStr".}
proc `==`*(a, b: PyStr): bool {.magic: "EqStr".}
proc `==`*[S: PyStrItself](a: S; b: string): bool {.magic: "EqStr".}
proc `==`*[S: PyStrItself](a: string; b: S): bool {.magic: "EqStr".}
proc `<`*(a, b: PyStr): bool {.magic: "LtStr".}
proc `<`*[S: PyStrItself](a: S; b: string): bool {.magic: "LtStr".}
proc `<`*[S: PyStrItself](a: string; b: S): bool {.magic: "LtStr".}
proc `<=`*(a, b: PyStr): bool {.magic: "LeStr".}
proc `<=`*[S: PyStrItself](a: S; b: string): bool {.magic: "LeStr".}
proc `<=`*[S: PyStrItself](a: string; b: S): bool {.magic: "LeStr".}
proc cmp*[S: PyStrItself](a, b: S): int = discard
proc contains*[S: PyStrItself](s: S; c: char): bool = discard
proc contains*[S: PyStrItself](s, sub: S): bool = discard
proc contains*[S: PyStrItself](s: S; sub: string): bool = discard
proc `$`*[S: PyStrItself](s: S): string {.magic: "StrToStr".}
proc contains*(s: string; c: char): bool = discard
  ## `c in s` of a Nim string: of its bytes, as Nim's (not Python's `in`
  ## of its str, which a converter would make of it)
iterator items*[S: PyStrItself](s: S): char = discard
iterator pairs*[S: PyStrItself](s: S): (int, char) = discard
converter strToChars*(x: PyStr): ptr cchar = discard
converter strTruth*(x: PyStr): bool = discard   ## `if name:`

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
template pyDynOf(T: untyped; listed, held: untyped) =
  converter listed*(x: PyDyn): PyListOf[T] = discard
  converter held*(x: PyDyn): PySetOf[T] = discard
# (an unchecked value, where a list or a set of these is expected)
pyDynOf(PyStr, dynListStr, dynSetStr)
pyDynOf(PyInt, dynListInt, dynSetInt)
pyDynOf(PyFloat, dynListFloat, dynSetFloat)
pyDynOf(PyBytes, dynListBytes, dynSetBytes)
pyDynOf(PyObject, dynListObject, dynSetObject)
converter toDyn*(x: PyObject): PyDyn = discard
template pyEmptyAs*(T: typedesc; made: untyped): untyped =
  ## `let s: PySetOf[T] = PySet()`, as the checker writes it: an empty one
  ## of what is declared.
  default(T)
proc property*(fget: auto; rest: varargs[PyObject, toPy]): PyObject {.capiBuiltin: "property".} = discard
  ## `property(getter)`, called as Python's function
  # (Not of a class's instance: with a converter to an object, any name
  # would be an attribute of it.)
converter toChars*(x: PyObject): ptr cchar = discard
type PyByte* = ref object of PyDyn   ## `data[i]`, of `bytes`: a number
converter byteToChar*(x: PyByte): char = discard
proc pyNarrowedTo*[T](x: auto; cls: typedesc[T]): T = discard
  ## `x` as a `T`, which it is known to be (see `pyNarrowed`).
template pyNarrowed*(x: typed; cls: untyped): untyped =
  ## `x` inside `if isinstance(x, C):` or `if x of C:`, as the checker
  ## writes it (`let x = pyNarrowed(x, C)`): a `C`, where `C` is a type and
  ## `x` is not one already; otherwise `x` as it was.
  ## (Not to what is no class or `str`, nor from a class that `C` is not
  ## one of: `x` keeps what it has.)
  when compiles(default(cls)):
    when cls is (ref | string) and typeof(x) isnot cls and
        (typeof(x) is PyObject or cls is typeof(x)):
      pyNarrowedTo(x, cls)
    else: x
  else: x

# C's `char*` and Python's `str` and `bytes`, which Cython converts.
converter charsToStr*(x: ptr cchar): PyStr = discard
converter charsToBytes*(x: ptr cchar): PyBytes = discard
converter charsToPy*(x: ptr cchar): PyObject = discard
converter charsToStr*[N](x: array[N, cchar]): PyStr = discard
converter bytesToChars*(x: PyBytes): ptr cchar = discard
converter bytesToUchars*(x: PyBytes): ptr uint8 = discard
converter strToChars*(x: string): ptr cchar = discard
converter litBytes*(x: string{lit}): PyBytes = discard
  ## A string literal where bytes are expected: its bytes, a constant.
# An enum compared with an integer, as C compares them (not as objects:
# a callback C makes without the GIL compares this way)
template `==`*[E: enum](a: E; b: SomeInteger): bool = ord(a) == b
template `==`*[E: enum](a: SomeInteger; b: E): bool = a == ord(b)

# Widening, as C and Cython do it, where Nim's own rules stop: a number to
# a type that holds every value of it. (Nim widens a signed integer to a
# wider signed one, an unsigned to a wider unsigned, and a float32 to a
# float, itself; not an `int` or `int64` to a float, which may round.)
converter widenToInt16*(x: uint8): int16 = discard
converter widenToInt32*(x: uint8 | uint16): int32 = discard
converter widenToInt64*(x: uint8 | uint16 | uint32): int64 = discard
converter widenToInt*(x: uint8 | uint16 | uint32): int = discard
converter widenToFloat*(x: int8 | int16 | int32 | uint8 | uint16 | uint32): float = discard
converter widenToFloat32*(x: int8 | int16 | uint8 | uint16): float32 = discard
# (`addInt` of a small unsigned, as `$` of a `seq[byte]` calls it: Nim's
# own widening to `uint64`, which `widenToInt` would make ambiguous)
proc addInt*(result: var string; x: uint8 | uint16 | uint32) =
  result.addInt(uint64(x))
converter decayed*[N, T](x: array[N, T]): ptr T = discard
  ## C's array where a pointer to its first item is expected
template hash*[N, T](x: array[N, T]): untyped =
  ## `std/hashes`' `hash` of an array, its `openArray`'s: `decayed` would
  ## make it `hash(ptr T)`'s too.
  mixin hash
  hash(toOpenArray(x, low(x), high(x)))
# `p <= q` of two pointers: C's, by address. (To Nim alone each could as
# well be read for its truth, and the comparison be of two `bool`s.)
# (Nim has `<` of them, and no `<=`.)
proc `<=`*[T](a, b: ptr T): bool = discard

proc `=@=`*[A, B](a: A; b: B): bool {.capi: "(#1 == #2)", raises: [].} = discard
  ## Python's `a is b`, which the checker writes so: of any two values.
proc `!@=`*[A, B](a: A; b: B): bool {.capi: "(#1 != #2)", raises: [].} = discard   ## `a is not b`
let NotImplemented*: PyObject = nil
# C's `sizeof` is a `size_t`, a constant that goes where any integer does
# (`malloc(n * sizeof(T))`, `let n: cint = 9 * sizeof(int32)`): what is
# counted in it is a size too. The checker writes `sizeof` as `pySizeof`.
type PySize* = distinct int
converter sizeInt*(x: PySize): int = discard
converter sizeUint*(x: PySize): uint = discard
converter sizeInt8*(x: PySize): int8 = discard
converter sizeInt16*(x: PySize): int16 = discard
converter sizeInt32*(x: PySize): int32 = discard
converter sizeInt64*(x: PySize): int64 = discard
converter sizeUint8*(x: PySize): uint8 = discard
converter sizeUint16*(x: PySize): uint16 = discard
converter sizeUint32*(x: PySize): uint32 = discard
converter sizeUint64*(x: PySize): uint64 = discard
template pySizeOps(op: untyped) =
  proc op*(a: SomeInteger; b: PySize): PySize = discard
  proc op*(a: PySize; b: SomeInteger): PySize = discard
  proc op*(a, b: PySize): PySize = discard
pySizeOps(`*`)
pySizeOps(`+`)
pySizeOps(`-`)
pySizeOps(`div`)
pySizeOps(`mod`)
proc pySizeOf*(T: typedesc): PySize = discard   ## `sizeof(T)`
proc pySizeOf*[V](x: V): PySize = discard   ## `sizeof(x)`
template pySizeof*(x: untyped): PySize = pySizeOf(x)

const nimextSole* = 0   ## (see `soleMark` in the checker)
type PyEmptyList* = object
template pyEmpty*(T: typedesc): untyped =
  ## `[]` where a `T` is expected, as the checker writes it: an empty list
  ## of what the list holds (a `PyList` is not a `PyListOf[Stream]`).
  when T is PyList: default(T)
  elif T is ref: default(PyList)
  else: PyEmptyList()   # (no list is a number, a pointer or a `str`)
let Ellipsis*: PyObject = nil   ## Python's `...`

macro pyOwn*(o: typed; what: static[string]): untyped =
  ## An error if `o` is no Python object, but what converts to one.
  if o.kind in {nnkHiddenCallConv, nnkHiddenStdConv, nnkHiddenSubConv}:
    error(what & " for type " & o[^1].getTypeInst.repr, o[^1])
  result = nnkDiscardStmt.newTree(newEmptyNode())

converter instanceToPy*(x: ref RootObj): PyObject = discard
  ## A class's instance is a Python object, where one is expected.
# (Where one is expected: it is no container and no number for that, unless
# its class says so.)
proc len*(a: ref RootObj): int {.error: "the class has no len".}
proc `[]`*(a: ref RootObj; i: auto): PyDyn
  {.error: "the class has no `[]`".}
proc `[]=`*(a: ref RootObj; i, v: auto) {.error: "the class has no `[]=`".}
iterator items*(a: ref RootObj): PyDyn
  {.error: "the class has no `iterator items` nor `[]`: it is not iterated".} =
  discard
proc contains*(a: ref RootObj; b: auto): bool
  {.error: "the class has no `contains`, `iterator items` nor `[]`".}
proc `+`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `-`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `*`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `/`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `div`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `mod`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `<`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}
proc `<=`*(a: ref RootObj; b: auto): PyDyn
  {.error: "the class has no such operator".}

proc pyFieldCalled*[O](o: O; name: static[string]; args: varargs[PyArg]): PyDyn
    {.discardable.} = discard
  ## `o.name(args)`: a call of what the field `name` holds, kept for a back end

macro pyFieldCall*(o: untyped; name: static[string]; args: varargs[untyped]): untyped =
  ## What a field that holds a Python object gives when it is called, as
  ## the checker declares it per class: `o.name(args)`.
  result = newCall(bindSym"pyFieldCalled", o, newLit(name))
  proc read(n, into: NimNode) =
    if n.kind in {nnkArgList, nnkBracket}:
      for c in n: read(c, into)
    else: into.add pyArgOf(n)
  for arg in args: read(arg, result)

macro pyAttr*(o: typed; field: untyped; gives: static[int];
              args: varargs[untyped]): untyped =
  ## An attribute of a Python object: any, and of a number and a `char*`
  ## too, which Cython makes a Python object of (`n.to_bytes(4)`,
  ## `p.decode()`). Not of a class's instance, which has what its class
  ## declares: there the call is made again, plainly, for Nim to say what
  ## is wrong with it.
  result = pyDynOp(gives, o, field, args)
  if o.kind == nnkHiddenCallConv and o[^1].getType.typeKind == ntyRef:
    var inst = o[^1]   # (as it was written, not as the converter takes it)
    while inst.kind in {nnkHiddenSubConv, nnkHiddenStdConv}: inst = inst[^1]
    let missing = nnkPragma.newTree(nnkExprColonExpr.newTree(ident"error",
      newLit("undeclared field: '" & field.repr & "' for type " &
        inst.getTypeInst.repr)))
    missing.copyLineInfo(field)
    missing[0].copyLineInfo(field)
    let call = newCall(field, o[^1])
    for arg in args: call.add arg
    call.copyLineInfo(field)
    let given = result
    result =
      if gives == 0: missing
      else:
        # (Read from the class as it is declared: asking Nim for
        # `inst.field` here would come back to this macro.)
        proc holdsObject(ty: NimNode; name: string; depth = 0): bool =
          var impl = ty
          if depth > 8: return false
          if impl.kind == nnkSym: impl = impl.getTypeImpl
          if impl.kind == nnkBracketExpr and impl.len == 2: impl = impl[1]
          if impl.kind == nnkRefTy: impl = impl[0]
          if impl.kind == nnkSym: impl = impl.getTypeImpl
          if impl.kind != nnkObjectTy: return false
          for def in impl[2]:
            if def.kind != nnkIdentDefs: continue
            for k in 0 ..< def.len - 2:
              var id = def[k]
              while id.kind in {nnkPostfix, nnkPragmaExpr}:
                id = if id.kind == nnkPostfix: id[1] else: id[0]
              if id.kind in {nnkIdent, nnkSym} and id.eqIdent(name):
                return def[^2].repr in ["PyObject", "PyDyn"]
          if impl[1].kind == nnkOfInherit:
            return holdsObject(impl[1][0], name, depth + 1)
        let holds = newLit(gives == 2 and field.kind == nnkIdent and
          holdsObject(inst.getTypeInst, field.strVal))
        let held = newCall(bindSym"pyFieldCall", o, newLit(field.strVal))
        for arg in args: held.add arg
        quote do:
          # (a field that holds a Python object is called: `self.read(n)`)
          when `holds`: `held`
          elif declared(`field`): `call`
          else:
            `missing`
            `given`
    proc place(n: NimNode; depth: int) =
      # (Nim's messages are to point at the source, not at this file)
      n.copyLineInfo(o[^1])
      if depth > 0 and n != call and n != missing:
        for child in n: place(child, depth - 1)
    place(result, 3)
    call.copyLineInfo(o[^1])

template `.`*(o: PyObject; field: untyped): PyDyn = pyAttr(o, field, 1)
template `.=`*(o: PyObject; field: untyped; value: typed) =
  pyAttr(o, field, 0, value)
template `.()`*(o: PyObject; field: untyped; args: varargs[untyped]): PyDyn =
  pyAttr(o, field, 2, args)
template `()`*(o: PyObject; args: varargs[untyped]): PyDyn = pyOp(3, o, _, args)
  ## a call of a Python object
macro `()`*(o: string | SomeNumber | bool | tuple | PyStr;
            args: varargs[untyped]): untyped = newEmptyNode()
  ## What is no object to call, a `string` or a number (each converts to
  ## one) or a `str`: nothing, so that Nim calls the proc of that name, as
  ## it does where a variable hides one: `e.expr(n)` with a local `expr`.
template `.()`*(s: string; field: untyped; args: varargs[untyped]): PyDyn =
  ## a `str`'s methods: `s.upper()`
  pyOp(2, s, field, args)
template `.()`*(s: PyStr; field: untyped; args: varargs[untyped]): PyDyn =
  pyOp(2, s, field, args)
template `.()`*(s: char; field: untyped; args: varargs[untyped]): PyDyn =
  ## (and those of one of its characters, a `str` to Python: `s[0].upper()`)
  pyOp(2, s, field, args)
proc `not`*[T: enum](x: T): cint = discard   ## `flags and not FLAG`: C's `~`
proc pyView*[T](x: auto): ptr UncheckedArray[T] = discard
proc len*[T](v: ptr UncheckedArray[T]): int = discard
  ## `len(v)` of a memory view: its first dimension, as Python's
  ## `let v: MemoryView[T] = obj`, which the checker writes as
  ## `= pyView[T] obj`: the buffer of a Python object, or of a class's.
# (`view = obj` of a view declared before: a converter cannot be of any
# item, so here are C's numbers.)
template pyViewOf(T: untyped; name: untyped) =
  converter name*(x: PyObject): ptr UncheckedArray[T] = discard
pyViewOf(uint8, pyViewU8)
pyViewOf(int8, pyViewI8)
pyViewOf(char, pyViewChar)
pyViewOf(int16, pyViewI16)
pyViewOf(uint16, pyViewU16)
pyViewOf(int32, pyViewI32)
pyViewOf(uint32, pyViewU32)
pyViewOf(int64, pyViewI64)
pyViewOf(uint64, pyViewU64)
pyViewOf(float32, pyViewF32)
pyViewOf(float64, pyViewF64)
proc `[]`*[T; U, V](a: UncheckedArray[T];
                    s: HSlice[U, V]): ptr UncheckedArray[T] = discard
  ## a part of a memory view: `v[a ..< b]` (Nim reads `v` through its
  ## pointer before it looks here)
proc `[]=`*[T; U, V](a: UncheckedArray[T]; s: HSlice[U, V];
                     value: auto) = discard
converter enumPyBool*[T: enum](x: T): PyBool = discard   ## `bool(flags)`
  ## C's enum as a condition: `if flags and AV_FLAG:`

proc pyAutoNilIs*() {.error: "a parameter of `auto` takes no default of nil; write `PyObject` for any Python object".}
proc pyAutoFieldIs*() {.error: "a field is not `auto`; write `PyObject` for any Python object".}
proc pyAutoError(at: NimNode; what, shift: string): NimNode =
  ## An error where `auto` was written, and any object to what is read
  ## after it.
  let info = at.lineInfoObj
  let callee = ident(what)
  callee.setLineInfo(info.filename, info.line, info.column - shift.len)
  let call = newCall(callee)
  call.setLineInfo(info.filename, info.line, info.column - shift.len)
  newCall(ident"typeof",
    nnkStmtListExpr.newTree(call, newCall(bindSym"PyObject")))
template pyNeverNil(name, said: untyped; hint = true) =
  proc name*() {.error: "`" & said & "` is never nil" & (when hint: "; write `OrNone[" & said & "]` for one that may be" else: "").}
pyNeverNil(pyNilIsPyStr, "PyStr")
pyNeverNil(pyNilIsPyList, "PyList")
pyNeverNil(pyNilIsPyDict, "PyDict")
pyNeverNil(pyNilIsPyTuple, "PyTuple")
pyNeverNil(pyNilIsPyListOf, "PyListOf")
pyNeverNil(pyNilIsPyDictOf, "PyDictOf")
pyNeverNil(pyNilIsPyTupleOf, "PyTupleOf")
pyNeverNil(pyNilIsPyInt, "PyInt")
pyNeverNil(pyNilIsPyFloat, "PyFloat")
pyNeverNil(pyNilIsint, "int", false)
pyNeverNil(pyNilIsfloat, "float", false)
pyNeverNil(pyNilIsfloat64, "float64", false)
pyNeverNil(pyNilIsPyBytes, "PyBytes")
pyNeverNil(pyNilIsbytearray, "bytearray")
pyNeverNil(pyNilIsPySet, "PySet")
pyNeverNil(pyNilIsPySetOf, "PySetOf")
pyNeverNil(pyNilIsPyBool, "PyBool")
pyNeverNil(pyNilIsbool, "bool", false)
pyNeverNil(pyNilIsPyKwargs, "PyKwargs")
proc pyNilIsTuple*() {.error: "a tuple type is never nil; write `OrNone[(A, B)]` for one that may be".}
proc pyNilIsLiteral*() {.error: "a `Literal` is never nil".}
proc pyNilIsLiteralName*() {.error: "a `Literal` is never nil; write `OrNone[T]` of its name for one that may be".}
proc pyOrNoneObjectIs*() {.error: "`OrNone[PyObject]` is `PyObject`, which may be none already".}
macro pyOrNoneObject*(at: untyped): untyped =
  ## `OrNone[PyObject]`, which the checker writes as `pyOrNoneObject(PyObject)`.
  pyAutoError(at, "pyOrNoneObjectIs", "pyOrNoneObject(")
macro pyNilOf*(at: untyped): untyped =
  ## `var s: PyStr = nil`, which the checker writes as
  ## `var s: pyNilOf(PyStr) = nil`: an error there, and a str after it. So
  ## for a list, a dict, a tuple and a number; an `OrNone[T]` may be nil.
  var head = at
  if head.kind == nnkBracketExpr: head = head[0]
  let info = head.lineInfoObj
  let callee = ident("pyNilIs" & head.strVal)
  callee.setLineInfo(info.filename, info.line, info.column - len("pyNilOf("))
  let call = newCall(callee)
  call.setLineInfo(info.filename, info.line, info.column - len("pyNilOf("))
  newCall(ident"typeof",
    nnkStmtListExpr.newTree(call, newCall(ident"default", at)))
macro pyAutoNil*(at: untyped): untyped =
  ## `x: auto = nil`, which the checker writes as `x: pyAutoNil(auto) = nil`.
  ## Nim's `auto` is the type of the argument, and `nil` has none.
  pyAutoError(at, "pyAutoNilIs", "pyAutoNil(")
macro pyAutoField*(at: untyped): untyped =
  ## A field `x: auto`, which the checker writes as `x: pyAutoField(auto)`.
  pyAutoError(at, "pyAutoFieldIs", "pyAutoField(")

macro pyDotOf*(o: typed; field: untyped; args: varargs[untyped]): untyped =
  ## `o.field(args)` in a generic proc, which the checker writes as
  ## `pyDotOf(o, field, args)`: read when `o` is known, so a Python object's
  ## method is not taken for a proc of the same name.
  var name = field
  if name.kind in {nnkOpenSymChoice, nnkClosedSymChoice}: name = name[0]
  if name.kind == nnkSym: name = ident(name.strVal)
  name.copyLineInfo(field)
  let dot = newDotExpr(o, name)
  dot.copyLineInfo(field)
  result = newCall(dot)
  for arg in args: result.add arg
  result.copyLineInfo(field)

template pyFitInt*(T: typedesc; value: untyped): untyped =
  when T is enum: default(T) else: value
macro pyIfInt*(e: untyped): untyped =
  ## `(if c: FLAG else: 0)`, which the checker writes as
  ## `pyIfInt(if c: FLAG else: 0)`: where the first branch is C's enum, an
  ## integer of a later one is taken for it, as C takes it.
  result = e
  var cond = e
  while cond.kind in {nnkPar, nnkStmtList, nnkStmtListExpr} and cond.len == 1:
    cond = cond[0]
  if cond.kind notin {nnkIfExpr, nnkIfStmt} or cond.len < 2: return
  proc value(branch: NimNode): NimNode =
    result = branch[^1]
    while result.kind == nnkStmtList and result.len == 1: result = result[0]
  let first = value(cond[0])
  for k in 1 ..< cond.len:
    let v = value(cond[k])
    if v.kind in {nnkIntLit .. nnkUInt64Lit}:
      let fitted = newCall(bindSym"pyFitInt", newCall(ident"typeof", first), v)
      fitted.copyLineInfo(v)
      cond[k][^1] = fitted

proc pyKwargsOf*(values: varargs[PyArg]): PyKwargs = discard
  ## A call's keyword arguments gathered as its `kwargs` (each a `pyKwArg`)
macro pyKwCall*(known: untyped; call: untyped): untyped =
  ## A call with keyword arguments of a proc that takes `kwargs: PyKwargs`,
  ## as the checker writes it: the names that `known` (its parameters) does
  ## not list are gathered as its `kwargs`. Where the call is right as it
  ## is written (another proc of that name has the parameter), it stays.
  let gatheredCall = call.copyNimTree
  gatheredCall.copyLineInfo(call)
  var names: seq[string]
  for k in known: names.add k.strVal
  let gathered = newCall(bindSym"pyKwargsOf")
  var i = 1
  while i < gatheredCall.len:
    if gatheredCall[i].kind == nnkExprEqExpr and
        gatheredCall[i][0].kind == nnkIdent and
        gatheredCall[i][0].strVal notin names:
      gathered.add newCall(bindSym"pyKwArg", newLit(gatheredCall[i][0].strVal),
        gatheredCall[i][1])
      gatheredCall.del i
    else: inc i
  if gathered.len == 1: return call
  gatheredCall.add nnkExprEqExpr.newTree(ident"kwargs", gathered)
  let (a, b, c) = (call.copyNimTree, gatheredCall.copyNimTree, call)
  let d = gatheredCall
  result = quote do:
    when compiles(`a`): `c`
    elif compiles(`b`): `d`
    else: `c`

proc pyCast*[T](x: auto): T = discard
  ## `cast[C](x)` to a class, as the checker writes it: `pyCast[C](x)`.
template pyNarrowIn*(x, cls, value: untyped): untyped =
  ## The value of a branch of `(if x of C: value else: other)`, as the
  ## checker writes it: read with `x` as a `C` (see `pyNarrowed`).
  block:
    var x {.used, inject.} = pyNarrowed(x, cls)
    value
type PyNoType* = object   ## the type of a branch that has none

# The tests that `pyIfDyn` writes, as templates: one is filled in by Nim
# itself, which is far less for its VM to run than a tree made node by
# node. (Only tests: a `when` leaves nothing of its test behind.)
template pyOrDyn(sofar, T: untyped): untyped = sofar or T is PyDyn
template pyClassAndDyn(T, anyDyn: untyped): untyped =
  (T is ref and T isnot PyDyn and not (PyObject is T) and
    T isnot typeof(nil)) and (anyDyn)
template pyDynFitted(T: untyped): untyped =
  when T is PyDyn: discard else: discard

macro pyIfDyn*(e: untyped): untyped =
  ## `(if c: obj.method() else: self)`, which the checker writes as
  ## `pyIfDyn(if ...)`: where a branch is an unchecked Python value and
  ## another a class, the value is that class's, as it is when assigned to
  ## one. (To Nim alone the two have only `RootObj` in common.)
  result = e
  var cond = e
  while cond.kind in {nnkPar, nnkStmtList, nnkStmtListExpr} and cond.len == 1:
    cond = cond[0]
  if cond.kind notin {nnkIfExpr, nnkIfStmt} or cond.len < 2 or
      cond[^1].kind notin {nnkElse, nnkElseExpr}:
    return
  let count = cond.len
  var b = 0
  while b < count:
    # (an empty `{}` or `[]`, Nim's, has its type from the other branch,
    # and none alone: the `if` is Nim's own)
    var v = cond[b][cond[b].len - 1]
    while v.kind in {nnkPar, nnkStmtList, nnkStmtListExpr} and v.len == 1: v = v[0]
    if v.kind in {nnkCurly, nnkBracket} and v.len == 0: return
    inc b
  # Each branch's type, read in a block of its own and from a copy: a
  # branch may declare a name, and Nim reads a tree once.
  # (Nim's VM runs this for each such `if`: what is made once for the
  # first branch is copied for the others, with their parts put in, which
  # is fewer steps than making it again.)
  result = nnkStmtListExpr.newTree()
  var types: seq[NimNode]
  var anyDyn = newLit(false)
  var section: NimNode
  var k = 0
  while k < count:
    let branch = cond[k]
    let value = branch[branch.len - 1]
    let T = genSym(nskType, "branch")
    if k == 0:
      let blk = newNimNode(nnkBlockStmt)
      blk.add(newNimNode(nnkEmpty), value.copyNimTree)
      let par = newNimNode(nnkPar)
      par.add blk
      let typed = newNimNode(nnkCall)
      typed.add(ident"typeof", par)
      let test = newNimNode(nnkCall)
      test.add(ident"compiles", typed)
      let known = newNimNode(nnkElifBranch)
      known.add(test, typed.copyNimTree)
      let unknown = newNimNode(nnkElse)
      unknown.add bindSym"PyNoType"
      let which = newNimNode(nnkWhenStmt)
      which.add(known, unknown)
      let def = newNimNode(nnkTypeDef)
      def.add(T, newNimNode(nnkEmpty), which)
      section = newNimNode(nnkTypeSection)
      section.add def
    else:
      # `type T = when compiles(typeof((block: value))): typeof(...) ...`
      section = section.copyNimTree
      let def = section[0]
      def[0] = T
      let known = def[2][0]
      known[0][1][1][0][1] = value.copyNimTree
      known[1][1][0][1] = value.copyNimTree
    result.add section
    types.add T
    anyDyn = getAst(pyOrDyn(anyDyn, T))
    inc k
  let arms = nnkWhenStmt.newTree()
  var fitted: NimNode
  var i = 0
  while i < count:
    let T = types[i]
    k = 0
    if i == 0:
      fitted = cond.copyNimTree
      while k < count:
        let other = fitted[k]
        let at = other.len - 1
        let value = other[at]
        let asT = newNimNode(nnkCall)   # (its value, as a `T`)
        asT.add(ident"pyAs", T, value.copyNimTree)
        let v = getAst(pyDynFitted(types[k]))
        v[0][1] = asT
        v[1][0] = value
        v.copyLineInfo(value)
        other[at] = v
        inc k
    else:
      fitted = fitted.copyNimTree
      while k < count:   # (`when ...: pyAs(T, value) else: value`)
        let other = fitted[k]
        other[other.len - 1][0][1][1] = T
        inc k
    let arm = newNimNode(nnkElifBranch)
    arm.add(getAst(pyClassAndDyn(T, anyDyn)), fitted)
    arms.add arm
    inc i
  arms.add nnkElse.newTree(cond.copyNimTree)
  result.add arms

proc pyStarredTuple*(parts: varargs[PyArg]): PyTuple = discard
  ## (what `pyStarred` makes: its items, `*x`'s each of `x`'s)
macro pyStarred*(items: varargs[untyped]): untyped =
  ## `(a, b, *rest)`, which the checker writes as `pyStarred(a, b, *rest)`:
  ## a tuple of as many items as `rest` has when it runs.
  let parts = nnkBracket.newTree()
  for item in items:
    parts.add(if item.kind == nnkPrefix and item[0].eqIdent("*"): newCall(bindSym"pyStarArg", item[1])
              else: newCall(bindSym"pyArg", item))
  result = newCall(bindSym"pyStarredTuple", parts)

proc pyCpuEndian*(): Endianness = cpuEndian
  ## `cpuEndian`, which the checker writes as a call: the host building the
  ## generated C or Cython decides it (Python's `PY_BIG_ENDIAN`), not the
  ## host translating, which `cpuEndian` itself, a `const`, would fold to.

proc pyAssertions*(): bool = true
  ## Whether `assert` checks: not when Python runs with `-O`, as Python's
  ## `assert` does not (nor in C built with `NIMEXT_WITHOUT_ASSERTIONS`,
  ## as Cython's `CYTHON_WITHOUT_ASSERTIONS`).
proc pyAssertFailed*(msg: string) {.noreturn.} =
  raise newException(AssertionDefect, msg)
template pyAssert*(cond: untyped; msg = "") =
  ## `assert cond, msg`, which the checker writes as `pyAssert`: Python's
  ## `assert`, which `-O` turns off, condition and all. (`doAssert` is
  ## Nim's own, always on.)
  if pyAssertions() and not cond: pyAssertFailed(msg)

template pyUnpackedOf*(x: tuple; n: static int): untyped = x
proc pyUnpackedOf*(x: PyObject; n: static int): PyTuple = discard
  ## `(a, b) = x` of an object: its `n` items, as a tuple (Python raises
  ## when it has more or fewer)

macro pyAssignEach*(targets, value: untyped): untyped =
  ## `(a, b) = value`, which the checker writes as `pyAssignEach (a, b), value`:
  ## of a tuple, each takes its item; of any other object, what it gives.
  ## Each name must be a variable already, as in Nim (Python's would
  ## declare a new one).
  result = newStmtList()
  let whole = genSym(nskLet, "unpacked")
  # (of an object: a tuple of exactly as many items, which each target reads)
  let unpacked = newCall(bindSym"pyUnpackedOf", value, newLit(targets.len))
  unpacked.copyLineInfo(value)
  let held = nnkLetSection.newTree(
    nnkIdentDefs.newTree(whole, newEmptyNode(), unpacked))
  held.copyLineInfo(value)
  held[0].copyLineInfo(value)
  result.add held
  for i, t in targets:
    # (`whole[i]` made here, not by `quote`, which binds `[]` to this
    # module's: a Nim tuple's item is then Nim's, a C value)
    let item = nnkBracketExpr.newTree(whole, newLit(i))
    if t.kind == nnkIdent and not t.eqIdent("_"):
      let msg = "`" & $t & "` is no variable to assign: declare it first, " &
        "as Nim needs (`var " & $t & ": PyObject`)"
      let err = nnkPragma.newTree(nnkExprColonExpr.newTree(ident"error", newLit(msg)))
      err.copyLineInfo(t)
      let asgn = nnkAsgn.newTree(t, item)
      let check = quote do:
        when compiles((`t` = default(typeof(`t`)))): `asgn`
        else: `err`
      result.add check
    elif t.kind == nnkIdent: discard   # (`_`: the item is not kept)
    else: result.add nnkAsgn.newTree(t, item)

# --- Python classes ---------------------------------------------------------

type PyClassOf*[T] = object
  ## A class as a value: Python's `C(args)`, `C.attr`, `C[key]` and `C`
  ## itself, where to Nim `C` is a type. For a `{.pyclass.}` and for what is
  ## imported from Python, the checker reads `C` where a value is expected
  ## as `CPyClass`, which it declares as a `PyClassOf[C]`.

proc pyMadeBy*[T](cls: typedesc[T]; call: PyDyn): T {.discardable.} = discard
  ## `C(args)`: `call`, the class's call, which makes a `C`. (It keeps the
  ## arguments, for a back end to pass.)
template pyClassCall*[T](c: PyClassOf[T]; args: varargs[untyped]): T =
  pyMadeBy(T, pyOp(3, c, _, args))
template pyClassOne*[T](c: PyClassOf[T]; x: untyped): T =
  ## `C(x)`: Nim's conversion where `x` is of a class `C` derives from, or
  ## one that derives from `C` (the object itself, as one or the other);
  ## else the class's call, as Python's, which makes a new `C` of `x`, even
  ## of a `PyObject` that is a `C` already: `cast[C](x)` is that object.
  when typeof(x) isnot PyObject and typeof(x) is ref and T is ref and
      (typeof(x) is T or T is typeof(x)):
    T(x)
  elif T is PyBytes and typeof(x) is string:
    # (`PyBytes("...")`: the literal's bytes, where Python's `bytes(s)` of
    # a str is a TypeError)
    litBytes(x)
  else:
    pyClassCall(c, x)
macro `()`*[T](c: PyClassOf[T]; args: varargs[untyped]): untyped =
  if args.len == 1 and args[0].kind != nnkExprEqExpr:
    result = newCall(bindSym"pyClassOne", c, args[0])
  else:
    result = newCall(bindSym"pyClassCall", c)
    for a in args: result.add a
# (What a class's attribute or method gives is taken for an instance, as an
# enum's member or an alternate constructor is: still any Python object.
# One of Python's special names, `C.`=qualname``, is any Python object.)
macro pySpecialName*(field: untyped): bool =
  newLit(field.kind == nnkIdent and field.strVal.len > 1 and
    field.strVal[0] == '=')
proc pyAs*[T](cls: typedesc[T]; value: PyDyn): T {.discardable.} = discard
  ## `value`, Python's of the class (`C.name`, `C.name(args)`, `C[key]`),
  ## taken for a `C`.
template `.`*[T](c: PyClassOf[T]; field: untyped): untyped =
  when pySpecialName(field): pyOp(1, c, field) else: pyAs(T, pyOp(1, c, field))
template `.()`*[T](c: PyClassOf[T]; field: untyped;
                   args: varargs[untyped]): T = pyAs(T, pyOp(2, c, field, args))
proc pyClassItem*[T](c: PyClassOf[T]; key: auto): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
  ## `C[key]`, Python's subscription of a class (its `__class_getitem__`).
template `[]`*[T](c: PyClassOf[T]; key: typed): T = pyAs(T, pyClassItem(c, key))
proc new*[T](c: PyClassOf[T]): T {.capi: "__ntc_nim_new(#1)".} = discard
  ## `new(C)`, Nim's: an instance of the class with its fields zero (`nil`,
  ## `0`, `None`), of no `=cinit` and no `=init`, as Python's `C()` runs.
# (A class that is any Python object, as one imported from Python is, gives
# what a call of a Python object does: taken for the class expected of it.)
template `()`*(c: PyClassOf[PyObject]; args: varargs[untyped]): PyDyn =
  pyOp(3, c, _, args)
template `.`*(c: PyClassOf[PyObject]; field: untyped): PyDyn = pyOp(1, c, field)
template `.()`*(c: PyClassOf[PyObject]; field: untyped;
                args: varargs[untyped]): PyDyn = pyOp(2, c, field, args)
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
  # (`*`: a class with `__getattr__`, which has any name; not one to set)
  let known = name in names or (mode == 2 and name & "=" in names) or
    (mode != 2 and "*" in names)
  if exact and known:
    # (Python's, by the name: kept for a back end)
    if mode == 2:
      result = newCall(bindSym"pySetAttr", self, newLit(name), value)
    elif mode == 1:
      result = newCall(bindSym"pyCallMethod", self, newLit(name))
      if args != nil:
        for a in args: result.add pyArgOf(a)
    else: result = newCall(bindSym"pyGetAttr", self, newLit(name))
  else:
    let callee = ident(if mode == 2: name & "=" else: name)
    callee.copyLineInfo(field)
    result = newCall(callee, self)
    if args != nil:
      for a in args: result.add a
    if mode == 2: result.add value
    result.copyLineInfo(field)
    if mode != 2:
      # (said of each place, and as Nim says it of a field)
      let missing = nnkPragma.newTree(nnkExprColonExpr.newTree(ident"error",
        newLit("undeclared field: '" & name & "' for type " &
          (if inst.kind == nnkSym: inst.strVal else: cls))))
      missing.copyLineInfo(field)
      missing[0].copyLineInfo(field)
      let call = result
      result = quote do:
        when declared(`callee`): `call`
        else:
          `missing`
          PyDyn()
      proc place(n: NimNode; depth: int) =
        # (Nim's messages are to point at the source, not at this file)
        n.copyLineInfo(field)
        if depth > 0 and n != call:
          for child in n: place(child, depth - 1)
      place(result, 3)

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

# --- Python's own classes ---------------------------------------------------
# A class of Python's library that is declared here has its methods and no
# others, as a class of the module's own: `d.is_nann()` is a mistake. (The
# checker reads `from py/decimal import Decimal` as this type.)

type PyStdDecimal* = ref object of RootObj   ## `decimal.Decimal`
# (No object converts to it: its methods (`max`, `sqrt`, `real`) would then
# be those of every Python object. `Decimal(x)` makes one of an object.)
converter decimalTruth*(x: PyStdDecimal): bool = discard
converter decimalInt*(x: PyStdDecimal): int = discard   ## `int(d)`
converter decimalInt32*(x: PyStdDecimal): int32 = discard
converter decimalFloat*(x: PyStdDecimal): float = discard   ## `float(d)`
proc abs*(a: PyStdDecimal): PyStdDecimal = discard
proc `<`*(a: PyStdDecimal; b: auto): bool = discard
proc `<=`*(a: PyStdDecimal; b: auto): bool = discard
proc `==`*(a: PyStdDecimal; b: SomeNumber): bool = discard
proc `+=`*(a: var PyStdDecimal; b: auto) = discard
proc `-=`*(a: var PyStdDecimal; b: auto) = discard
proc `*=`*(a: var PyStdDecimal; b: auto) = discard
proc `/=`*(a: var PyStdDecimal; b: auto) = discard
proc `+`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `-`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `*`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `/`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `div`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `mod`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard
proc `**`*(a: PyStdDecimal; b: auto): PyStdDecimal = discard

proc adjusted*(self: PyStdDecimal): PyInt = discard
proc as_integer_ratio*(self: PyStdDecimal): PyTuple = discard
proc as_tuple*(self: PyStdDecimal): PyDyn = discard
proc canonical*(self: PyStdDecimal): PyStdDecimal = discard
proc conjugate*(self: PyStdDecimal): PyStdDecimal = discard
proc copy_abs*(self: PyStdDecimal): PyStdDecimal = discard
proc copy_negate*(self: PyStdDecimal): PyStdDecimal = discard
proc is_canonical*(self: PyStdDecimal): bool = discard
proc is_finite*(self: PyStdDecimal): bool = discard
proc is_infinite*(self: PyStdDecimal): bool = discard
proc is_nan*(self: PyStdDecimal): bool = discard
proc is_qnan*(self: PyStdDecimal): bool = discard
proc is_signed*(self: PyStdDecimal): bool = discard
proc is_snan*(self: PyStdDecimal): bool = discard
proc is_zero*(self: PyStdDecimal): bool = discard
proc radix*(self: PyStdDecimal): PyStdDecimal = discard
proc exp*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc is_normal*(self: PyStdDecimal; context: PyObject = nil): bool = discard
proc is_subnormal*(self: PyStdDecimal; context: PyObject = nil): bool = discard
proc ln*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc log10*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc logb*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc logical_invert*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc next_minus*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc next_plus*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc normalize*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc number_class*(self: PyStdDecimal; context: PyObject = nil): PyStr = discard
proc sqrt*(self: PyStdDecimal; context: PyObject = nil): PyStdDecimal = discard
proc to_eng_string*(self: PyStdDecimal; context: PyObject = nil): PyStr = discard
proc compare*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc compare_signal*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc compare_total*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc compare_total_mag*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc copy_sign*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc logical_and*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc logical_or*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc logical_xor*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc max*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc max_mag*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc min*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc min_mag*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc next_toward*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc remainder_near*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc rotate*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc same_quantum*(self: PyStdDecimal; other: auto; context: PyObject = nil): bool = discard
proc scaleb*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc shift*(self: PyStdDecimal; other: auto; context: PyObject = nil): PyStdDecimal = discard
proc fma*(self: PyStdDecimal; other, third: auto; context: PyObject = nil): PyStdDecimal = discard
proc quantize*(self: PyStdDecimal; exp: auto; rounding: PyObject = nil;
               context: PyObject = nil): PyStdDecimal = discard
proc to_integral*(self: PyStdDecimal; rounding: PyObject = nil;
                  context: PyObject = nil): PyStdDecimal = discard
proc to_integral_exact*(self: PyStdDecimal; rounding: PyObject = nil;
                        context: PyObject = nil): PyStdDecimal = discard
proc to_integral_value*(self: PyStdDecimal; rounding: PyObject = nil;
                        context: PyObject = nil): PyStdDecimal = discard
proc real*(self: PyStdDecimal): PyStdDecimal = discard
proc imag*(self: PyStdDecimal): PyStdDecimal = discard
proc from_float*(cls: PyClassOf[PyStdDecimal]; f: auto): PyStdDecimal = discard
proc from_number*(cls: PyClassOf[PyStdDecimal]; number: auto): PyStdDecimal = discard

# --- C's conversions ---------------------------------------------------------
#
# (Not between the integer types, which C and Cython convert freely:
# converters for those make Nim's own `int64 < int32` ambiguous.)

converter cEnumToInt*(x: enum): cint = discard        ## an enum is an `int`

proc `[]`*[T: not (UncheckedArray | array | seq | string | cstring | tuple)](
    p: ptr T; i: SomeInteger): var T = p[]
  ## C's `p[i]`. (Not of a pointer to what Nim indexes itself, which Nim
  ## does through the pointer: in a generic proc's body, where `a[i]` is a
  ## call of the `[]`s in scope, this would be the closer match.)
proc `[]`*(p: ptr cchar; i: int): var cchar = p[]
  ## (C's too: else `PyBytes`'s, by `charsToBytes`, matches `i` better)
macro `[]`*(t: tuple; i: static int): untyped = nnkBracketExpr.newTree(t, newLit(i))
  ## Nim's own `t[i]` (and `t[i] = v`, below): in a generic proc's body,
  ## where it is a call of the `[]`s in scope, a Python object's would
  ## match it, by the converter to `PyTuple`.
macro `[]=`*(t: var tuple; i: static int; v: untyped): untyped =
  nnkAsgn.newTree(nnkBracketExpr.newTree(t, newLit(i)), v)
# C's pointer arithmetic: typed as C types it, and no more checked than C
# checks it (a pointer does not say how much it points at).
proc `+`*[T](p: ptr T; n: SomeInteger): ptr T = discard
proc `-`*[T](p: ptr T; n: SomeInteger): ptr T = discard
proc `-`*[T](p, q: ptr T): int = discard
proc `+=`*[T](p: var ptr T; n: SomeInteger) = discard
proc `-=`*[T](p: var ptr T; n: SomeInteger) = discard
converter decayedAny*[N, T](x: array[N, T]): pointer = discard
proc `[]=`*[T](p: ptr T; i: SomeInteger; v: T) = discard   ## `p[i] = v`
proc `[]`*[T: char | uint8 | int8](p: ptr T; s: HSlice): PyBytes = discard
  ## `p[:n]`: the bytes of a C buffer

proc `or`*[A, B](a: A; b: B): B = discard
  ## Python's `a or b` of two unlike values: one of them. (Of two `bool`s
  ## or two integers it is Nim's.)
proc `and`*[A, B](a: A; b: B): B = discard
# (a Python object with one of C's enums: an error, as Nim has no `and` of
# an enum; the translator took it for `&` and nimext for Python's `and`. A
# `PyDyn` has its own, else the generic `and` above takes it.)
proc `and`*[T: enum](a: PyObject; b: T): PyObject {.error: "type mismatch: `and` of a Python object and an enum; write `cint(a) and cint(b)` for its bits".}
proc `and`*[T: enum](a: PyDyn; b: T): PyDyn {.error: "type mismatch: `and` of a Python object and an enum; write `cint(a) and cint(b)` for its bits".}
proc `and`*[T: enum](a: T; b: PyObject): PyObject {.error: "type mismatch: `and` of an enum and a Python object; write `cint(a) and cint(b)` for its bits".}
proc `and`*[T: enum](a: T; b: PyDyn): PyDyn {.error: "type mismatch: `and` of an enum and a Python object; write `cint(a) and cint(b)` for its bits".}
proc `or`*[T: enum](a: PyObject; b: T): PyObject {.error: "type mismatch: `or` of a Python object and an enum; write `cint(a) or cint(b)` for its bits".}
proc `or`*[T: enum](a: PyDyn; b: T): PyDyn {.error: "type mismatch: `or` of a Python object and an enum; write `cint(a) or cint(b)` for its bits".}
proc `or`*[T: enum](a: T; b: PyObject): PyObject {.error: "type mismatch: `or` of an enum and a Python object; write `cint(a) or cint(b)` for its bits".}
proc `or`*[T: enum](a: T; b: PyDyn): PyDyn {.error: "type mismatch: `or` of an enum and a Python object; write `cint(a) or cint(b)` for its bits".}
proc `xor`*[T: enum](a: PyObject; b: T): PyObject {.error: "type mismatch: `xor` of a Python object and an enum; write `cint(a) xor cint(b)` for its bits".}
proc `xor`*[T: enum](a: PyDyn; b: T): PyDyn {.error: "type mismatch: `xor` of a Python object and an enum; write `cint(a) xor cint(b)` for its bits".}
proc `xor`*[T: enum](a: T; b: PyObject): PyObject {.error: "type mismatch: `xor` of an enum and a Python object; write `cint(a) xor cint(b)` for its bits".}
proc `xor`*[T: enum](a: T; b: PyDyn): PyDyn {.error: "type mismatch: `xor` of an enum and a Python object; write `cint(a) xor cint(b)` for its bits".}

proc `+`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Add(#1, #2)".} = discard
proc `-`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Subtract(#1, #2)".} = discard
proc `*`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Multiply(#1, #2)".} = discard
proc `/`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_TrueDivide(#1, #2)".} = discard
proc `div`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_FloorDivide(#1, #2)".} = discard
proc `mod`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Remainder(#1, #2)".} = discard
proc `-`*(a: PyObject): PyDyn {.capi: "PyNumber_Negative(#1)".} = discard
proc `shl`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Lshift(#1, #2)".} = discard
proc `shr`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Rshift(#1, #2)".} = discard
proc `+=`*(a: var PyObject; b: auto) = discard
proc `+=`*(a: var (PyTuple | PyList); b: auto) = discard
  ## (a `var` parameter takes its own type alone: `t += (x,)` of a tuple)
proc `*`*[I, T](a: array[I, T]; n: SomeInteger): PyList = discard
  ## `[0] * n`: a list, its items repeated (a list of C values is Nim's
  ## array until then).
proc `-=`*(a: var PyObject; b: auto) = discard
proc `*=`*(a: var PyObject; b: auto) = discard
proc `/=`*(a: var PyObject; b: auto) = discard
proc `==`*(a: PyObject; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `<`*(a: PyObject; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LT)".} = discard
proc `<=`*(a: PyObject; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LE)".} = discard
{.push warning[InvalidCmpOp]: off.}
proc `>`*(a: PyObject; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_GT)".} = discard
proc `>=`*(a: PyObject; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_GE)".} = discard
{.pop.}
proc `$`*(a: PyObject): string {.capi: "PyObject_Str(#1)".} = discard
proc len*(a: PyObject): int {.capi: "PyObject_Length(#1)".} = discard
proc contains*(a: PyObject; b: auto): bool {.capi: "PySequence_Contains(#1, #2)".} = discard
proc `[]`*(a: PyObject; i: auto): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
proc `[]=`*(a: PyObject; i, v: auto) {.capi: "PyObject_SetItem(#1, #2, #3)".} = discard
proc `[]`*(a: PyObject; i, j: auto): PyDyn = discard   ## `a[i, j]`
proc `[]=`*(a: PyObject; i, j, v: auto) = discard
proc `[]`*(a: PyObject; i, j, k: auto): PyDyn = discard
proc `[]=`*(a: PyObject; i, j, k, v: auto) = discard
# (Said of each, so that `d[1]` is not read as a `str`'s, which a Python
# object converts to.)
proc `[]`*(a: PyTuple; i: int): PyDyn {.capi: "PySequence_GetItem(#1, $2)".} = discard
proc `[]`*(a: PyTuple; i: BackwardsIndex): PyDyn {.capi: "PySequence_GetItem(#1, $2)".} = discard
proc `[]`*(a: PyDict; i: int): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
proc `[]`*(a: PyDict; k: PyStr): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
  ## (a `str` key: not the `int` that it converts to)
proc `[]`*(a: PySet; i: int): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
proc `[]`*(a: PyBytes; i: int): PyByte = discard
proc `[]`*(a: PyBytes; i: BackwardsIndex): PyByte = discard
proc `[]`*(a: PyTuple | PyBytes; s: HSlice): PyDyn = discard

# A list, a tuple and a `bytes` join as Nim's sequences do, with `&`
# (Python's `+`, as the translator writes it): one of their kind, not a
# `str` (which Nim would take them for, by the converter).
proc `&`*(a, b: PyList): PyList {.capi: "PyNumber_Add(#1, #2)".} = discard
proc `&`*(a, b: PyTuple): PyTuple {.capi: "PyNumber_Add(#1, #2)".} = discard
proc `&`*(a, b: PyBytes): PyBytes {.capi: "PyNumber_Add(#1, #2)".} = discard
proc `&=`*(a: var PyList; b: PyList) = discard   ## (Python's `+=`)
proc `&=`*(a: var PyTuple; b: PyTuple) = discard
proc `&=`*(a: var PyBytes; b: PyBytes) = discard

# A `float`'s arithmetic gives a `float`, and an `int`'s an `int` (or, by
# `/`, a `float`).
template pyNumber(T, Other: typedesc) =
  proc `+`*(a: T; b: Other): T {.capi: "PyNumber_Add(#1, #2)".} = discard
  proc `-`*(a: T; b: Other): T {.capi: "PyNumber_Subtract(#1, #2)".} = discard
  proc `*`*(a: T; b: Other): T {.capi: "PyNumber_Multiply(#1, #2)".} = discard
  proc `div`*(a: T; b: Other): T {.capi: "PyNumber_FloorDivide(#1, #2)".} = discard
  proc `mod`*(a: T; b: Other): T {.capi: "PyNumber_Remainder(#1, #2)".} = discard
  proc `/`*(a: T; b: Other): PyFloat {.capi: "PyNumber_TrueDivide(#1, #2)".} = discard
pyNumber(PyFloat, PyFloat)
pyNumber(PyFloat, SomeNumber)
pyNumber(PyInt, PyInt)
pyNumber(PyInt, SomeInteger)
proc `-`*(a: PyFloat): PyFloat = discard
proc `-`*(a: PyInt): PyInt = discard
proc `[]`*(a: PyList; s: HSlice): PyList = discard
proc `[]`*(a: PyList; i: int | BackwardsIndex): PyDyn {.capi: "PySequence_GetItem(#1, $2)".} = discard
iterator items*(a: PyObject): PyDyn = discard
iterator range*[T: SomeInteger](stop: T): T = discard
  ## Python's `range`: a loop over it counts like a Nim range
iterator range*[T: SomeInteger](start, stop: T; step: T = 1): T = discard
proc range*(stop: SomeInteger): PyObject {.capiBuiltin: "range".} = discard
  ## (as a value)
proc range*(start: SomeInteger; stop: SomeInteger | PySize;
            step: SomeInteger = 1): PyObject {.capiBuiltin: "range".} = discard
iterator items*[T](a: PyListOf[T] | PySetOf[T] | PyTupleOf[T]): T = discard
proc `[]`*[T](a: PyListOf[T] | PyTupleOf[T]; i: int): T = discard
proc `[]`*[T](a: PyListOf[T] | PyTupleOf[T]; i: BackwardsIndex): T = discard
  ## (each exact, or a `PyListOf` taken for a `str` would win, and its item
  ## be a `char`)
iterator pairs*(a: PyObject): (PyDyn, PyDyn) = discard

# Python unpacks any object: `a, (b, c) = x`, `for a, (b, c) in xs`. Where a
# module does, the checker writes `pyUnpack[S] x` and `pyEachOf[S] xs`, `S` the
# tuple of the names (each a `PyObject`).
iterator pyEach*[S](xs: auto): S =
  var none: S
  if false: yield none
proc pyIsPython*(x: PyObject) = discard
proc pyIsPython*[T: PyObject](x: openArray[T]) = discard
template pyEachOf*[S](xs: untyped): untyped =
  ## What the checker writes: `pyEach` of a Python object, or of a seq of
  ## them, and what is Nim's (`xs.mitems`, a seq of tuples) as it is.
  when compiles(pyIsPython(xs)): pyEach[S](xs)
  else: xs
template pyItemsOf*(xs: untyped): untyped = items(xs)
  ## `for x in items`, of a variable named `items`, which hides the
  ## iterator where Nim looks it up (an object's name is a call of it):
  ## the iterator as it is named here, Python's or Nim's by the type.
template pyPairsOf*(xs: untyped): untyped = pairs(xs)
proc pyUnpack*[S](x: PyObject): S = discard
template pyUnpack*[S](x: tuple): untyped = x   ## (a tuple is Nim's to unpack)
iterator pairs*[T](a: PyListOf[T]): (int, T) = discard
  ## an index and an item (Python's `enumerate`, which Nim has not)
iterator pairs*(a: PyList | PyTuple): (int, PyDyn) = discard
  ## of any list or tuple: its index is an `int` all the same
proc add*(a: PyList; x: auto) {.capi: "PyList_Append(#1, #2)".} = discard
# (a seq of objects is Nim's: these, which take an `openArray`, are its
# own, not a list's that the seq converts to)
template `[]`*[T: ref object; U, V](s: seq[T]; x: HSlice[U, V]): seq[T] =
  system.`[]`(s, x)
template `&`*[T: ref object](a, b: seq[T]): seq[T] = system.`&`(a, b)
template `&`*[T: ref object](a: seq[T]; b: T): seq[T] = system.`&`(a, b)
template `&`*[T: ref object](a: T; b: seq[T]): seq[T] = system.`&`(a, b)
template contains*[T: ref object](a: seq[T]; x: T): bool = system.contains(a, x)
template `[]`*[T: ref object](a: seq[T]; i: BackwardsIndex): untyped = system.`[]`(a, i)
  ## (`xs[^1]` of a seq of objects: the seq's own, not of a list converted
  ## from it)
template `[]=`*[T: ref object](a: seq[T]; i: BackwardsIndex; x: T) =
  system.`[]=`(a, i, x)
template add*[T: not ref](a: var seq[PyObject]; x: T) =
  ## `xs.add 0` of a seq of objects: into the seq itself, the value boxed
  ## (not into a list converted from it)
  system.add(a, toPy(x))
proc incl*(a: PySet; x: auto) {.capi: "PySet_Add(#1, #2)".} = discard
  ## `s.incl x`: Python's `s.add(x)`
proc excl*(a: PySet; x: auto) {.capi: "(PySet_Discard(#1, #2) < 0 ? -1 : 0)".} = discard
  ## `s.excl x`: Python's `s.discard(x)`
proc find*(s, sub: PyStr): int {.capi: "PyUnicode_Find(#1, #2, 0, PY_SSIZE_T_MAX, 1)".} = discard
  ## `s.find(sub)`, Python's (else system's generic `find` takes a `str`)
proc keys*(a: PyDict): PyList {.capi: "PyDict_Keys(#1)".} = discard
proc values*(a: PyDict): PyList {.capi: "PyDict_Values(#1)".} = discard
proc toTable*(d: PyDict): PyDict {.capi: "Py_NewRef(#1)".} = discard
  ## `{k: v, ...}.toTable` is a dict literal. (Where `std/tables` is
  ## imported it is Nim's table: the checker leaves its pairs Nim's.)
  ## (the dict literal itself, as the translator writes it)

macro pySpread*(call: varargs[untyped]): untyped =
  ## `f(a, *args, **kwargs)`, which the checker writes as
  ## `pySpread(f, a, *args, **kwargs)`: `f` is read, and so are the
  ## arguments, but not against what `f` takes, which is known when it runs.
  result = newStmtList()
  let callee = call[0]
  var name = callee
  if callee.kind == nnkDotExpr:
    let owner = callee[0]
    result.add quote do:
      when compiles((discard `owner`)): discard `owner`   # (not a module)
    name = callee[1]
  if name.kind in {nnkIdent, nnkAccQuoted}:
    let label = if name.kind == nnkIdent: name.strVal else: name.repr
    let missing = nnkPragma.newTree(nnkExprColonExpr.newTree(ident"error",
      newLit((if callee.kind == nnkDotExpr: "undeclared field: '"
              else: "undeclared identifier: '") & label & "'")))
    missing.copyLineInfo(name)
    missing[0].copyLineInfo(name)
    result.add quote do:
      when not (declared(`name`) or compiles(`callee`)): `missing`
  else:
    result.add nnkDiscardStmt.newTree(callee)
  # The call, as it is made when it runs: of the object's method, or of the
  # object (or, of what is no object, its arguments read).
  var args: seq[NimNode]
  let read = newStmtList()
  for i in 1 ..< call.len:
    args.add pyArgOf(call[i])
    read.add nnkDiscardStmt.newTree(pyWritten(call[i]))
  let made =
    if callee.kind == nnkDotExpr:
      newCall(bindSym"pyCallMethod", callee[0], newLit(pyDynName(callee[1])))
    else: newCall(bindSym"pyCall", callee)
  for a in args: made.add a
  read.add newCall(bindSym"pyResult")
  result.add quote do:
    when compiles(`made`): `made` else: `read`

proc className*[T: ref](x: T): PyStr = discard
  ## `x.className` is `x.__class__.__name__`: the name of x's run-time class.

proc classModule*[T: ref](x: T): PyStr = discard
  ## `x.classModule` is `x.__class__.__module__`: the module of x's class.

# --- f-strings ---------------------------------------------------------------

proc pyFormat(text: string; parts: varargs[PyObject, toPy]): PyStr = discard
  ## An f-string: its text, as written, and the values of its `{...}`.

template pyFmtVal(x: untyped): untyped =
  ## A value of an f-string that has no conversion and no format: of a
  ## char, a bool, an enum, a tuple, a seq, an array, a set or an object,
  ## Nim's own text of it, as `std/strformat` writes one; of any other
  ## (a number, a string, an object of Python's), Python's.
  when typeof(x) is (char or bool or enum or tuple or seq or array or set or object):
    $x
  else:
    x

template pyNames*(names: varargs[untyped]) = discard
  ## The names inside a proc's f-strings, which the checker writes at its
  ## start: Nim puts declarations in order by the names that each has.

proc fstringPart(n, at: NimNode) =
  ## An expression of an f-string, as it is read: each node is where the
  ## string is, and one of Python's own classes that is called
  ## (`{PyDict(self)!r}`) is the class as a value (as the checker writes
  ## it outside one: see `PyClassOf`).
  n.copyLineInfo(at)
  let count = n.len
  if count == 0: return
  if n.kind == nnkCall:
    let head = n[0]
    if head.kind == nnkIdent:
      case head.strVal
      of "PyObject", "PyDict", "PyList", "PyTuple", "PySet", "PyBytes",
          "PyInt", "PyFloat", "PyBool", "PyStr":
        n[0] = ident(head.strVal & "PyClass")
      else: discard
  var i = 0
  while i < count:
    fstringPart(n[i], at)
    inc i

proc fstring(lit: NimNode): NimNode =
  ## The expressions of a Python f-string, for the checker: `{x}`,
  ## `{x!r}`, `{x:>8}` and `{x:{width}}` (`{{` is a brace).
  # (Nim's VM runs this for each f-string, a character at a time: it is
  # written for few steps, not to be short.)
  let s = lit.strVal
  result = newCall(bindSym"pyFormat", newLit(s))
  let n = s.len
  var i = 0
  while i < n:
    if s[i] != '{':
      inc i
    elif i + 1 < n and s[i + 1] == '{':
      i += 2
    else:
      var depth = 0
      var stop, close = -1   # where the expression ends; the closing brace
      var text = ""          # what is between the braces
      var k = i + 1
      while k < n:
        let c = s[k]
        case c
        of '\'', '"':
          # (what is quoted is not looked at: to the quote that closes it)
          text.add c
          inc k
          while k < n and s[k] != c:
            text.add s[k]
            inc k
          if k >= n: break
        of '(', '[', '{': inc depth
        of ')', ']': dec depth
        of '}':
          if depth == 0:
            close = k
            break
          dec depth
        of ':':
          if depth == 0 and stop < 0: stop = k
        of '!':
          if depth == 0 and stop < 0 and k + 2 < n:
            let (conv, next) = (s[k + 1], s[k + 2])
            if (conv == 'r' or conv == 's' or conv == 'a') and
                (next == '}' or next == ':'):
              stop = k
        else: discard
        text.add c
        inc k
      if close < 0:
        error("unmatched '{' in the format string", lit)
      if stop >= 0: text.setLen(stop - i - 1)
      # (`{x=}`, as Nim's and Python's: the text of `x=`, then its value)
      var last = text.len - 1
      while last >= 0 and text[last] == ' ': dec last
      if last > 0 and text[last] == '=': text.setLen(last)
      var e: NimNode
      try:
        e = parseExpr(text)
      except ValueError:
        error("not an expression in the format string: " & text, lit)
      fstringPart(e, lit)
      # (of no conversion and no format, one of Nim's own values is Nim's
      # `$` of it: see `pyFmtVal`)
      if stop < 0: result.add newCall(bindSym"pyFmtVal", e)
      else: result.add e
      i = close + 1

macro `&`*(format: string{lit}): PyStr = fstring(format)
  ## `&"{name}: {value!r}"` is Python's `f"..."`.
macro fmt*(format: string{lit}): PyStr = fstring(format)
macro f*(format: string{lit}): PyStr = fstring(format)

# --- Python builtins --------------------------------------------------------

proc pyAnswer(): bool = discard   # (not a constant: both branches are checked)

proc pyIsInstance*[X; S](x: X; cls: typedesc[S]): bool = discard
  ## `x of C`, Python's `isinstance(x, C)` of any `x`, which the checker
  ## writes `x =?= C`. (Nim's `of` is of related types only, and it takes
  ## one that cannot be for `false`.)
template `=?=`*(x: typed; cls: typedesc): bool = pyIsInstance(x, cls)
proc pyIsInstanceOf*(x: auto; cls: PyObject): bool {.capi: "PyObject_IsInstance(#1, #2)".} = discard
  ## `isinstance(x, cls)` of a class held in an object

macro isinstance*(x: typed; cls: untyped): untyped =
  ## `cls` is a class or a tuple of classes. (Of a class that is no type,
  ## only its answer: see `pyAnswer`.)
  var classes: seq[NimNode]
  if cls.kind in {nnkPar, nnkTupleConstr}:
    for c in cls: classes.add c
  else: classes.add cls
  result = newEmptyNode()
  for c in classes:
    # (`slice`, a builtin that prelude.nim calls, as a class: its type)
    # (builtins that prelude.nim calls, or Cython names, as classes: their types)
    let c =
      if c.kind != nnkIdent: c
      elif c.eqIdent("slice"): bindSym"PySlice"
      elif c.eqIdent("bytearray"): bindSym"PyByteArray"
      elif c.eqIdent("basestring"): bindSym"PyStr"
      else: c
    let call = newCall(bindSym"pyIsInstance", x, c)
    let byValue = newCall(bindSym"pyIsInstanceOf", x, c)   # (a class in an object)
    let test = nnkWhenStmt.newTree(
      nnkElifBranch.newTree(newCall(ident"compiles", call), call),
      nnkElifBranch.newTree(newCall(ident"compiles", byValue), byValue),
      nnkElse.newTree(newCall(bindSym"pyAnswer")))
    result = if result.kind == nnkEmpty: test
             else: infix(newPar(result), "or", newPar(test))
  if result.kind == nnkEmpty: result = newCall(bindSym"pyAnswer")
template issubclass*(cls, base: untyped): bool = pyAnswer()
proc getattr*(o: auto; name: string): PyDyn {.capi: "PyObject_GetAttr(#1, #2)".} = discard
proc getattr*(o: auto; name: string; default: auto): PyDyn {.capi: "__ntc_getattr3(#1, #2, #3)".} = discard
proc setattr*(o: auto; name: string; value: auto) {.capi: "PyObject_SetAttr(#1, #2, #3)".} = discard
proc hasattr*(o: auto; name: string): bool {.capi: "PyObject_HasAttrWithError(#1, #2)".} = discard
proc delattr*(o: auto; name: string) {.capi: "PyObject_DelAttr(#1, #2)".} = discard
proc callable*(o: auto): bool {.capi: "PyCallable_Check(#1)", raises: [].} = discard
proc str*(x: auto): PyStr {.capi: "PyObject_Str(#1)".} = discard
proc hash*(x: PyObject): int {.capi: "PyObject_Hash(#1)".} = discard
proc slice*(args: varargs[PyObject, toPy]): PyObject {.capiBuiltin: "slice".} = discard
proc all*(x: PyObject): bool {.capiBuiltin: "all".} = discard
proc any*(x: PyObject): bool {.capiBuiltin: "any".} = discard
proc id*(x: auto): int {.capiBuiltin: "id".} = discard
proc iter*(x: auto): PyObject {.capi: "PyObject_GetIter(#1)".} = discard
proc next*(it: PyObject): PyDyn {.capiBuiltin: "next".} = discard
proc next*(it: PyObject; default: auto): PyDyn {.capiBuiltin: "next".} = discard
proc pyBuiltinSorted*(x: auto): PyList {.capiBuiltin: "sorted".} = discard
  ## Python's `sorted`, which `from py/builtins import sorted` names (a
  ## Nim module has `std/algorithm`'s otherwise)
proc pyBuiltinReversed*(x: auto): PyObject {.capiBuiltin: "reversed".} = discard
  ## Python's `reversed`, as `pyBuiltinSorted`
proc sum*(x: PyObject): PyDyn {.capiBuiltin: "sum".} = discard
proc `**`*[T: SomeNumber](a: T; b: SomeNumber): T = discard
proc `**`*(a: PyObject; b: auto): PyDyn {.capi: "PyNumber_Power(#1, #2, Py_None)".} = discard

# `for i in 0 ..< n`, of a small unsigned `n`: C counts up to it. (Nim has
# these of `uint32` and `uint64`, and takes `0` for either.)
iterator `..<`*(a, b: uint8): uint8 = discard
iterator `..<`*(a, b: uint16): uint16 = discard
iterator `..`*(a, b: uint8): uint8 = discard
iterator `..`*(a, b: uint16): uint16 = discard

# `from py/cython/operator import dereference`: Cython's operators on C values
proc dereference*[T](p: ptr T): T = discard
proc preincrement*[T](x: var T): T {.discardable.} = discard
proc predecrement*[T](x: var T): T {.discardable.} = discard
proc postincrement*[T](x: var T): T {.discardable.} = discard
proc postdecrement*[T](x: var T): T {.discardable.} = discard

type CythonModule* = object
const cython* = CythonModule()
  ## `cython.critical_section(x)` and the rest of Cython's own module
type PyCriticalSection* = object
  ## `cython.critical_section(x)`: `x`'s lock, which a `with` holds
proc pyCriticalSection*(o: PyObject): PyCriticalSection = discard
macro `.()`*(m: CythonModule; f: untyped; args: varargs[untyped]): untyped =
  ## (`critical_section` kept, for a back end; the rest read)
  if f.eqIdent("critical_section") and args.len == 1:
    return newCall(bindSym"pyCriticalSection", args[0])
  result = newStmtList()
  for a in args: result.add nnkDiscardStmt.newTree(a)
  result.add newCall(bindSym"pyResult")
template `.`*(m: CythonModule; f: untyped): PyObject = PyObject()

# --- Python statements ------------------------------------------------------

proc pyEnter(ctx: auto): PyObject {.discardable.} = discard
proc pyWithEnd(ctx: auto) = discard
  ## (where the body of a `with` of `ctx` ends, for a back end)

proc leaves(n: NimNode): bool =
  ## Whether code surely ends by leaving (`return`, `raise`, `break`,
  ## `continue`), as Nim sees it: what follows it is unreachable. (Where
  ## unsure, no.)
  case n.kind
  of nnkReturnStmt, nnkRaiseStmt, nnkBreakStmt, nnkContinueStmt: true
  of nnkStmtList, nnkStmtListExpr: n.len > 0 and leaves(n[^1])
  of nnkIfStmt:
    if n.len == 0 or n[^1].kind != nnkElse: return false
    for b in n:
      if not leaves(b[^1]): return false
    true
  of nnkTryStmt:
    for b in n:
      if b.kind != nnkFinally and not leaves(b[^1]): return false
    true
  else: false

macro with*(args: varargs[untyped]): untyped =
  ## `with ctx:` and `with ctx as name:`. The body stays in the statements
  ## around it, as Python's does (its names are theirs), between the
  ## manager's `pyEnter` and `pyWithEnd`. (A body that ends by leaving has
  ## no `pyWithEnd`, which Nim would say is unreachable: it goes on to the
  ## end of the statements, where nothing else is reached.)
  result = newStmtList()
  var managers: seq[NimNode]
  for i in 0 ..< args.len - 1:
    var ctx = args[i]
    var name: NimNode = nil
    if ctx.kind == nnkInfix and ctx[0].eqIdent("as"):
      name = ctx[2]
      ctx = ctx[1]
    let m = genSym(nskLet, "manager")
    managers.add m
    result.add newLetStmt(m, ctx)
    if name != nil: result.add newVarStmt(name, newCall(bindSym"pyEnter", m))
    else: result.add newCall(bindSym"pyEnter", m)
  result.add args[^1]
  if not leaves(args[^1]):
    for i in countdown(managers.high, 0):
      result.add newCall(bindSym"pyWithEnd", managers[i])

template global*(names: varargs[untyped]) = discard
  ## `global name`: the proc assigns to the module's variable
proc pyDelItem*[O, K](o: O; key: K) = discard   ## `del o[key]`
proc pyDelAttr*[O](o: O; name: static[string]) = discard   ## `del o.name`
proc pyDelName*[T](x: var T) = discard   ## `del x`, of a local: unbinds it
macro del*(targets: varargs[untyped]): untyped =
  ## `del o[key]`, `del o.name` (each a call that a back end that reads the
  ## typed tree, nimext, sees), and `del name`, which unbinds it.
  result = newStmtList()
  for t in targets:
    if t.kind == nnkBracketExpr and t.len == 2:
      result.add newCall(bindSym"pyDelItem", t[0], t[1])
    elif t.kind == nnkDotExpr and t[1].kind in {nnkIdent, nnkAccQuoted}:
      result.add newCall(bindSym"pyDelAttr", t[0], newLit(pyDynName(t[1])))
    elif t.kind == nnkIdent:
      # (of a variable: a module's constant, or a loop's name past it, is
      # only unbound)
      let call = newCall(bindSym"pyDelName", t)
      result.add quote do:
        when compiles(`call`): `call`
  if result.len == 0: result.add nnkDiscardStmt.newTree(newEmptyNode())
proc yieldFrom*[T](source: T) = discard
  ## `yield from source` (a call, which a back end that reads the typed
  ## tree, nimext, sees)
  ## `yield from source`

proc pyBytesLiteral*(s: string): PyBytes {.error: "`b\"...\"` is Python's bytes literal, which Nim has not: write the string literal alone where bytes are expected (a `PyBytes`, a bytes method's argument, a `char *`), else `PyBytes(\"...\")`".} = discard

let `=name`*: PyStr = nil
  ## The module's `__name__`. (``x.`=name``` is `x.pyDunderName`, which the
  ## checker writes: see below.)
template pyDunderName*[X](x: X): PyDyn = pyGetAttr(x, "__name__")
  ## ``x.`=name```: `x.__name__`, of a class or any Python object, which
  ## Nim would take for a call of the module's `=name` (in backticks).

proc super*(): PyObject = discard
  ## Python's `super()`, as in ``super().`=init`(args)``.

proc pyOr*[T](a: T; rest: varargs[T]): T = discard
  ## Python's value-returning `a or b` (Nim's `or` is bitwise on integers).
proc pyAnd*[T](a: T; rest: varargs[T]): T = discard
  ## Python's value-returning `a and b`.

type PyBuiltins* = object
const builtins* = PyBuiltins()
  ## `builtins.id(x)` calls Python's builtin where `id(x)` would mean `x.id`.
proc pyBuiltin*(name: static[string]): PyObject = discard
  ## Python's builtin `name`, as a value.
macro `.()`*(b: PyBuiltins; f: untyped; args: varargs[untyped]): untyped =
  ## (a call of the builtin, as a back end reads it)
  result = newCall(bindSym"pyCall", newCall(bindSym"pyBuiltin", newLit(f.strVal)))
  for a in args: result.add pyArgOf(a)

template `=new`*[T: ref](cls, same: typedesc[T]; args: varargs[untyped]): T =
  ## ``C.`=new`(C, args)`` is `C.__new__(C, args)`: an instance of the class
  ## whose `=init` has not run.
  default(T)

# --- What a dynamic access gives ---------------------------------------------

# The operators of a Python object, again: a `PyDyn` is otherwise taken for
# a `str` or a number before it is taken for an object.
{.push warning[InvalidCmpOp]: off.}
proc `+`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Add(#1, #2)".} = discard
proc `-`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Subtract(#1, #2)".} = discard
proc `*`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Multiply(#1, #2)".} = discard
proc `/`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_TrueDivide(#1, #2)".} = discard
proc `div`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_FloorDivide(#1, #2)".} = discard
proc `mod`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Remainder(#1, #2)".} = discard
proc `-`*(a: PyDyn): PyDyn {.capi: "PyNumber_Negative(#1)".} = discard
proc `shl`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Lshift(#1, #2)".} = discard
proc `shr`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Rshift(#1, #2)".} = discard
proc `+=`*(a: var PyDyn; b: auto) = discard
proc `-=`*(a: var PyDyn; b: auto) = discard
proc `*=`*(a: var PyDyn; b: auto) = discard
proc `/=`*(a: var PyDyn; b: auto) = discard
proc `==`*(a: PyDyn; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_EQ)".} = discard
proc `<`*(a: PyDyn; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LT)".} = discard
proc `<=`*(a: PyDyn; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_LE)".} = discard
proc `>`*(a: PyDyn; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_GT)".} = discard
proc `>=`*(a: PyDyn; b: auto): bool {.capi: "__ntc_cmp_bool(#1, #2, Py_GE)".} = discard
proc `$`*(a: PyDyn): string {.capi: "PyObject_Str(#1)".} = discard
proc len*(a: PyDyn): int {.capi: "PyObject_Length(#1)".} = discard
proc contains*(a: PyDyn; b: auto): bool {.capi: "PySequence_Contains(#1, #2)".} = discard
proc `[]`*(a: PyDyn; i: auto): PyDyn {.capi: "PyObject_GetItem(#1, #2)".} = discard
proc `[]=`*(a: PyDyn; i, v: auto) {.capi: "PyObject_SetItem(#1, #2, #3)".} = discard
proc `[]`*(a: PyDyn; i, j: auto): PyDyn = discard
proc `[]=`*(a: PyDyn; i, j, v: auto) = discard
proc `**`*(a: PyDyn; b: auto): PyDyn {.capi: "PyNumber_Power(#1, #2, Py_None)".} = discard
{.pop.}

# Nim joins a `str` or `bytes` with `&`; `+` is Python's spelling, an error
# here as it is to Nim (the translator says so too). (Not said of a Python
# object and a `str`: an exact match there would also take an undeclared
# name's operand, an error already, and add a second one. The translator
# says it.)
template pyNoPlus(T: typedesc) =
  proc `+`*(a: T; b: auto): T {.error: "strings are concatenated with `&`, not `+`".}
  proc `+`*(a: auto; b: T): T {.error: "strings are concatenated with `&`, not `+`".}
  proc `+`*(a, b: T): T {.error: "strings are concatenated with `&`, not `+`".}
  proc `+=`*(a: var T; b: auto) {.error: "strings are appended with `&=`, not `+=`".}
pyNoPlus(string)
pyNoPlus(PyStr)
pyNoPlus(PyBytes)
proc `+`*(a: string; b: PyBytes): string {.error: "strings are concatenated with `&`, not `+`".}
proc `+`*(a: PyBytes; b: string): PyBytes {.error: "strings are concatenated with `&`, not `+`".}
proc `+`*(a: PyStr; b: PyBytes): PyStr {.error: "strings are concatenated with `&`, not `+`".}
proc `+`*(a: PyBytes; b: PyStr): PyBytes {.error: "strings are concatenated with `&`, not `+`".}

# (A `bytes`' item is a number: its arithmetic, said of it for the same
# reason.)
proc `+`*(a: PyByte; b: auto): PyDyn = discard
proc `-`*(a: PyByte; b: auto): PyDyn = discard
proc `*`*(a: PyByte; b: auto): PyDyn = discard
proc `div`*(a: PyByte; b: auto): PyDyn = discard
proc `mod`*(a: PyByte; b: auto): PyDyn = discard
proc `shl`*(a: PyByte; b: auto): PyDyn = discard
proc `shr`*(a: PyByte; b: auto): PyDyn = discard
proc `and`*(a: PyByte; b: auto): PyDyn = discard
proc `or`*(a: PyByte; b: auto): PyDyn = discard
proc `xor`*(a: PyByte; b: auto): PyDyn = discard
proc `==`*(a: PyByte; b: auto): bool = discard
proc `<`*(a: PyByte; b: auto): bool = discard
proc `<=`*(a: PyByte; b: auto): bool = discard
