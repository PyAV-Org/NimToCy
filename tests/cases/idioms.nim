## What a project's modules write of Python and C that nimc reads: the
## builtins by name, a critical section, classes as values, casts to a
## class, C strings of Python's, and the C functions Cython declares.
from libc/string import strlen
from cpython/unicode import PyUnicode_AsUTF8AndSize

type Raw = object
  values: array[4, cint]

type Box* = ref object of RootObj
  n: cint
  raw: ptr Raw
  label: PyObject

proc `=init`(self: Box; label: PyObject = nil) =
  self.label = label

proc ident*(b: Box): PyObject {.def.} = builtins.id(b)

proc locked*(b: Box): cint {.def.} =
  with cython.critical_section(b):
    b.n += 1
    if b.n > 3:
      return -1
  b.n

proc sentinel*(): PyObject {.def.} = PyObject()

proc numeric*(x: PyObject): bool {.def.} = isinstance(x, (PyInt, PyFloat))

proc asBox*(o: PyObject): cint {.def.} =
  if isinstance(o, Box):
    let b = cast[Box](o)
    return b.n
  -1

proc hasRaw*(b: Box): bool {.def.} = b.raw != nil

proc labelOr*(b: Box): PyObject {.def.} = b.label or "none"

proc cLength*(s: PyObject): cint {.def.} = cint(strlen(s))

proc utf8Size*(s: PyStr): Py_ssize_t {.def.} =
  var size: Py_ssize_t
  discard PyUnicode_AsUTF8AndSize(s, addr size)
  size

type Color = enum red, green, blue

proc magic*(): PyBytes {.def.} = b"cuda"

proc stored*(b: Box): cint {.def.} =
  var raw: Raw
  let p = addr raw.values[0]
  p[2] = 7
  {.cast(raises: []).}:
    raw.values[1] = p[2] + 1
  raw.values[1]

proc firstSet*(a, b: cint): cint {.def.} = pyOr(a, b)

proc firstTrue*(a, b: PyObject): PyObject {.def.} = pyOr(a, b)

proc limit*(): clong {.def.} = clong(high(cint))

proc warm*(c: cint): bool {.def.} =
  let k = Color(c)
  k in {red, green}

proc masked*(flags, flag: cint): cint {.def.} = flags and not flag

type Flag = enum fA, fB, fC

type Flagged* = ref object of RootObj
  flags: set[Flag]

proc mark*(f: Flagged; k: cint) {.def.} = f.flags.incl Flag(k)

proc unmark*(f: Flagged; k: cint) {.def.} = f.flags.excl Flag(k)

proc marked*(f: Flagged; k: cint): bool {.def.} = Flag(k) in f.flags

proc split*(key: PyStr): PyObject {.def.} =
  let (base, `_`, rest) = key.partition(":")
  (rest, base)

proc swapped*(pair: PyObject): PyObject {.def.} =
  var a, b: PyObject
  (a, b) = pair
  (b, a)

proc tailOf*(o: PyObject): PyObject {.def.} = o[1..^1]

proc headOf*(o: PyObject): PyObject {.def.} = o[0..<2]

proc lastOf*(o: PyObject): PyObject {.def.} = o[^1]

proc setFirst*(o: PyObject; v: PyObject) {.def.} = o[0] = v

proc isSlice*(o: PyObject): bool {.def.} = isinstance(o, slice)

proc isOf*(o, cls: PyObject): bool {.def.} = isinstance(o, cls)

proc nameOf*(): PyBytes {.def.} =
  let s: cstring = "abc"
  cast[PyBytes](s)

proc listed*(): PyList {.def.} =
  var raw: Raw
  raw.values[1] = 0
  raw.values[2] = 5
  result = PyList()
  result.add [raw.values[1], raw.values[2]]

proc joined*(a, b: PyStr): PyStr {.def.} =
  result = a
  result &= b

proc warnClass*(): PyList {.def.} =
  result = PyList()
  result.append(DeprecationWarning)

proc smaller*(a, b: csize_t): csize_t {.def.} = min(a, b)

type BaseErr {.pyclass.} = ref object of Exception
type BadValue {.pyclass, bases: [BaseErr, ValueError].} = ref object

proc bad*(): PyObject {.def.} = BadValue()
