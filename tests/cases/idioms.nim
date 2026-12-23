## What a project's modules write of Python and C that nimext reads: the
## builtins by name, a critical section, classes as values, casts to a
## class, C strings of Python's, and the C functions Cython declares.
from libc/string import strlen, memcpy
from libc/stdlib import malloc, free
from libc/stdio import SEEK_SET, SEEK_CUR, SEEK_END
from cpython/unicode import PyUnicode_AsUTF8AndSize
from cpython/bytes import PyBytes_AsString
from py/typing import Literal, get_args
from py/numbers import Integral
from py/decimal import Decimal
import std/[strformat, math]   # (prelude.nim's `&"..."`: Nim's strformat is not imported)
from std/strformat import fmt

let Shade = Literal["dark", "light"]

type PySendResult {.importc: "PySendResult", header: "Python.h".} = enum
  PYGEN_ERROR = -1
  PYGEN_RETURN = 0
  PYGEN_NEXT = 1

proc lowBit*(x: cint): bool {.def.} =
  ## `and` of an integer and one of C's enums: C's bits
  if (x and PYGEN_NEXT) != 0:
    return true
  false

proc shadeAt*(i: int): Shade {.def.} =
  get_args(Shade)[i]

proc shadeIndex*(s: Shade): int {.def.} =
  get_args(Shade).index(s)

proc typeNamed*(o: PyObject): PyObject {.def.} =
  ## `o.uint8`: Python's attribute, which Nim reads as a conversion
  o.uint8

proc domName*(): PyStr {.def.} =
  ## `from` a package of a submodule not imported yet
  from py/xml import dom
  dom.`=name`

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

proc magic*(): PyBytes {.def.} = "cuda"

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

from py/dataclasses import dataclass

type Point {.pyclass, decorator: dataclass(frozen = true).} = ref object
  x: PyInt
  y: PyInt

proc point*(): PyObject {.def.} = Point(1, 2)

type Holder* = ref object of RootObj
  fn: PyObject

proc `=init`(self: Holder; fn: PyObject) =
  self.fn = fn

proc callHeld*(h: Holder; v: PyObject): PyObject {.def.} = h.fn(v)

proc gather*(a: PyObject; kwargs: PyKwargs): PyObject {.def.} = (a, kwargs)

proc gathered*(): PyObject {.def.} = gather(1, b = 2, c = 3)

proc total*(o: PyObject): cint {.def.} =
  let v: MemoryView[Const[uint8]] = o
  for i in 0 ..< len(v):
    result += cint(v[i])

proc fill*(o: PyObject; last: cint) {.def.} =
  let v: MemoryView[uint8] = o
  let src: MemoryView[Const[uint8]] = PyBytes("xyzw")
  v[0 ..< 2] = src[1 ..< 3]
  v[len(v) - 1] = uint8(last)

proc flatten*(o: PyObject): PyList {.def.} =
  result = PyList()
  for k, (a, b) in o:
    result.append(k)
    result.append(a + b)

proc counting*(n: cint): PyObject {.def.} = range(n)

proc corner*(o: PyObject): PyObject {.def.} = o[0, 2, 1..^1]

proc checked*(n: cint): cint {.def.} =
  assert n > 0, "n must be positive"
  n

proc firm*(n: cint): cint {.def.} =
  # (always on, as Nim's: Python's `-O` takes `assert` away, not this)
  doAssert n > 0, "n must be positive"
  doAssert n < 100
  n

proc stepped*(b: PyBytes): cint {.def.} =
  var p: ptr uint8 = cast[ptr uint8](PyBytes_AsString(b))
  p += 1
  cint(p[])

type Unary = proc (x: cint): cint {.cdecl.}

proc twice(x: cint): cint {.cdecl.} = x * 2

proc applied*(x: cint): cint {.def.} =
  let f: Unary = twice
  f(x)

proc scaled*(rate: cdouble, n: uint64): int64 {.def.} =
  ## a `cdouble` times a `uint64`, which Nim makes a Python float: cast
  ## to an integer, C's, which truncates
  cast[int64](rate * n)

proc dropped*(d: PyDict, key: PyStr, o: PyObject): PyDict {.def.} =
  ## `del d[key]`, `del o.name`
  del d[key]
  del o.name
  d

proc droppedFirst*(xs: PyList): PyList {.def.} =
  var xs = xs
  del xs[0]
  del xs[^1]
  xs

proc evens*(n: cint): OrNone[PyList] {.def.} =
  ## an `OrNone[T]` result starts as None, as Python's
  if n < 0:
    return
  result = PyList()
  for i in 0 ..< n:
    result.add 2 * i

proc numberName*(n: cint): OrNone[PyStr] {.def.} =
  if n == 1:
    return "one"

proc sizeArg*(f: PyObject, fixed: bool, n: cint): PyObject {.def.} =
  ## `if c: nil else: n` of a C number: Python's `None if c else n`
  f(size = (if fixed: n else: nil))

proc itemsAt*(xs: PyList, index: PyObject): PyObject {.def.} =
  ## `xs[index]` of an object: an integer's or a slice's, Python's
  xs[index]

proc cutAt*(data: PyBytes, k: int): PyBytes {.def.} =
  ## `p[k] = 0` of a `ptr cchar`: C's store
  let p = cast[ptr cchar](malloc(csize_t(len(data) + 1)))
  memcpy(p, cast[ptr cchar](data), csize_t(len(data)))
  p[k] = 0
  result = p
  free(p)

proc charsAt*(data: PyBytes, i: Py_ssize_t): PyStr {.def.} =
  ## `p[i]` of a `ptr cchar`: C's char, 0 .. 255 as Nim's
  let p: ptr cchar = data
  var c: cchar
  c = p[i]
  let d: cchar = (if i + 1 >= len(data): '\0' else: p[i + 1])
  result = &"{int(c)},{int(d)}"

proc ownAbs*(x: PyObject): PyObject {.def.} =
  ## `builtins.abs` where the proc imports its own `abs`: that one, as the
  ## translator's `abs` finds it in Python
  from py/operator import abs
  builtins.abs(x)

proc plainAbs*(x: PyObject): PyObject {.def.} =
  builtins.abs(x)

proc isFalse*(x: PyObject): bool {.def.} =
  ## `x is false` of an object: Python's `is`
  x is false

proc sameWidth*(w: int64, o: PyObject): bool {.def.} =
  ## a C integer `==` an object: Python's, not as `bool`s
  w == o

proc named(_: typedesc[Tag], name: PyStr): Tag {.def.} =
  ## A tag of `name`:
  ##
  ## >>> Tag.named("x").label
  ## 'x'
  Tag(name)

proc doubled*(x: int): int {.def.} =
  ## Twice `x`:
  ##
  ## >>> doubled(2)
  ## 4
  2 * x

proc shout(self: Tag): PyStr {.def, property.} =
  ## The name, loud:
  ##
  ## >>> Tag("a").shout
  ## 'A'
  self.name.upper()

proc tagsOf*(names: PyList): PyTupleOf[Tag] {.def.} =
  ## a `PyTupleOf[C]`: a tuple, each of its items a `C`
  var tags: PyListOf[Tag] = []
  for name in names:
    tags.append(Tag(name))
  PyTuple(tags)

proc noTags*(): PyTupleOf[Tag] {.def.} =
  ()

proc tagNames*(names: PyList): PyStr {.def.} =
  ## a `for` over a `PyTupleOf[C]`: a `C` each time, its fields C's
  result = ""
  for t in tagsOf(names):
    result = result & t.name
  for t in noTags():
    result = result & t.name

proc castLen*(data: PyBytes): csize_t {.def.} =
  ## `cast[ptr cchar](b)` of bytes: its buffer, as Cython's `<char *>b`
  strlen(cast[ptr cchar](data))

proc nulAt*(data: PyBytes): Py_ssize_t {.def.} =
  var b: PyBytes = data
  b.find("\x00")

proc escaped*(): PyBytes {.def.} = "a\x00\nA"

proc zeros*(n: int): PyList {.def.} = [0] * n

proc negatedFirst*(t: PyObject): PyObject {.def.} =
  (-t[0], *t[1..^1])

proc nones*(n: int): PyList {.def.} =
  if n == 2:
    return [nil, nil]
  [nil]

proc picked*(t: PyObject, which: PyStr): PyList {.def.} =
  let picked = (if t of PyList: t else: [t])
  picked

type Keeper {.final.} = ref object of RootObj
  items: PyList

proc `=init`(self: Keeper) =
  self.items = []
  self.items.append(1)

proc kept*(self: Keeper): lent PyList {.def.} =
  self.items

type Tag {.final.} = ref object of RootObj
  name: PyStr

proc `=init`(self: Tag, name: PyStr) =
  self.name = name

proc `=eq`(self: Tag, other: PyObject): bool =
  other of Tag and cast[Tag](other).name == self.name

proc sameTag*(a: Tag, b: Tag): bool {.def.} =
  a == b

proc label(self: Tag): PyStr {.def, property.} =
  self.name

proc otherLabel*(o: PyObject): PyObject {.def.} =
  ## `o.label` of an object of no class: Python's, not `Tag`'s
  let t = o
  t.label

proc integral*(x: PyObject): bool {.def.} =
  isinstance(x, Integral)

proc decimalSign*(v: PyObject): int {.def.} =
  if isinstance(v, Decimal):
    if v > 0: return 1
    return -1
  0

type Mood {.pure.} = enum
  low, mid, high

proc rank*(n: cint): cint {.def.} =
  let m = Mood(n)
  var r: bool
  case m
  of Mood.low: r = true
  of Mood.mid: r = false
  of Mood.high: r = true
  if r: n + 1 else: n * 3

# `releaseGil:` gives the GIL back for its body, however the body ends, and
# `acquireGil:` takes it again inside
proc PyByteArray_AsString(o: PyObject): ptr cchar {.importc, header: "Python.h".}
proc PyThread_get_thread_ident(): culong {.importc, header: "Python.h", nogil, raises: [].}

proc waitedFree*(flag: PyObject; spins: int): bool {.def.} =
  ## Whether, the GIL given back, another thread set `flag[0]` within
  ## `spins` turns (it cannot run while this one holds the GIL).
  let p = PyByteArray_AsString(flag)
  var i: int = 0
  releaseGil:
    while p[] == '\0' and i < spins:
      discard PyThread_get_thread_ident()   # (a call: `p[0]` read again)
      inc i
  i < spins

proc gilTaken*(n: cint): PyList {.def.} =
  var got: PyList
  releaseGil:
    var k: cint = n * 2
    acquireGil:
      got = PyList()
      got.append(k)
    k += 1
    acquireGil:
      got.append(k)
  got

proc gilReturned(n: cint): cint =
  for i in 0 ..< 3:
    releaseGil:
      if n == i: return n + 10
      if n < 0: break
      if n == 5:
        acquireGil:
          raise newException(ValueError, "five")
  -1

proc gilLeft*(n: cint): cint {.def.} = gilReturned(n)

proc gilRaised*(n: cint): cint {.def.} =
  ## (`raise` in `releaseGil:`: the GIL taken for it)
  releaseGil:
    if n < 0:
      raise newException(ValueError, "negative")
    result = n * 2

type Counted* = ref object of RootObj
  n: cint

proc `=init`(self: Counted; n: cint) {.def.} =
  self.n = n

proc len(self: Counted): PyInt =
  ## (a C value returned from `releaseGil:`: an object after the GIL's
  ## taken)
  releaseGil:
    return self.n + 1

proc gilBack(n: cint): cint {.nogil, raises: [].} =
  ## (C's callback, as FFmpeg calls one: the GIL taken, and given back as
  ## `return` leaves)
  acquireGil:
    return n + 1

proc gilCalledBack*(n: cint): cint {.def.} =
  releaseGil:
    result = gilBack(n)
    result = gilBack(result)

# `ptr Const[void]`: C's `const void *`, as a comparator of `qsort` takes
proc qsort(base: pointer; n, size: csize_t;
           cmp: proc (a, b: ptr Const[void]): cint {.cdecl, nogil.}) {.importc, header: "stdlib.h", nogil.}

proc byValue(a, b: ptr Const[void]): cint {.cdecl, nogil, raises: [].} =
  let x = cast[ptr cint](a)[]
  let y = cast[ptr cint](b)[]
  cint(x > y) - cint(x < y)

proc sortedThree*(a, b, c: cint): PyTuple {.def.} =
  var v: array[3, cint] = [a, b, c]
  qsort(addr v[0], 3, csize_t(sizeof(cint)), byValue)
  var first: ptr Const[void] = addr v[0]
  (v[0], v[1], v[2], first == cast[ptr Const[void]](addr v[0]))

# a nested tuple unpacked over a literal list
proc nestedOver*(): PyList {.def.} =
  result = PyList()
  for a, (b, c) in [(1, (2, 3)), (4, (5, 6))]:
    result.append(a + b * c)

# what follows a `return` is not in the C (as clang's -Wunreachable-code asks)
proc earlyOut*(): int {.def.} =
  {.push warning[UnreachableCode]: off.}
  return 1
  var x = 2
  return x
  {.pop.}

# a C enum without a value is its first member, 0 (Cython wants it cast)
proc unsetMood*(): cint {.def.} =
  var m: Mood
  result = (if m == Mood.low: 1 else: 2)

# libc's constants: C's, as its header has them
proc whence*(k: cint): cint {.def.} =
  if k == 0: SEEK_SET elif k == 1: SEEK_CUR else: SEEK_END

# An imported function's object result: a new reference, NULL when it
# raised (`PyUnicode_EncodeFSDefault`), or `{.borrowed.}`, another's
# (`PyTuple_GetItem`)
proc PyUnicode_EncodeFSDefault(unicode: PyObject): PyBytes {.importc, header: "Python.h".}
proc PyTuple_GetItem(t: PyObject; i: int): PyObject {.importc, header: "Python.h", borrowed.}

proc fsEncoded*(url: PyObject): PyBytes {.def.} =
  let name_obj: PyBytes = PyUnicode_EncodeFSDefault(url)
  name_obj

proc firstItem*(t: PyObject): PyObject {.def.} =
  PyTuple_GetItem(t, 0)

# An object's `div` and `mod` (Python's `//` and `%`), a character added to
# a str, `ord` of a str's character, a loop's `(a, b)` of objects, and a
# `doAssert`'s message that is computed
proc objDiv*(y: PyObject): PyObject {.def.} = 10 div y
proc objMod*(y: PyObject): PyObject {.def.} = 10 mod y
proc addChr*(s: PyStr; n: int): PyStr {.def.} = s & chr(n)
proc ordAt*(s: PyStr; i: int): int {.def.} = ord(s[i])

proc pairsSwapped*(xs: PyObject): PyObject {.def.} =
  var r = PyList()
  for (a, b) in xs:
    r.add [b, a]
  r

proc present*(a: PyObject) {.def.} =
  doAssert a != nil, &"missing {a}"

# A module's variable of no type is Python's global, the module's attribute:
# a proc that only gives it a new value may fail (nimext stores it in the
# module's dict too)
var ticks = 0
proc tick() = ticks += 1
proc setTicks*(n: int) {.cpdef.} = ticks = n
proc ticked*(): int {.def.} =
  tick()
  tick()
  ticks

proc withEmpty*(n: int): PyObject {.def.} =
  ## (a tuple with an empty one in it, as a `=reduce`'s `(Class, ())`)
  let t = (n, ())
  t

# `new(C)`, Nim's: no `=cinit`, of the class or its bases, and no `=init`,
# so a class can guard its Python constructor and still be made here
type Guarded* = ref object of RootObj
  n* {.readonly.}: int
  o* {.readonly.}: PyObject
  s* {.readonly.}: string

proc `=cinit`(self: Guarded) =
  raise RuntimeError("cannot make a Guarded")

type GuardedSub* = ref object of Guarded
  m* {.readonly.}: int

proc `=cinit`(self: GuardedSub, x: int) =
  self.m = x

proc `=init`(self: GuardedSub, x: int) =
  self.m += 100

proc guarded*(n: int): Guarded {.def.} =
  result = new(Guarded)
  result.n = n

proc guardedSub*(): GuardedSub {.def.} =
  result = new(GuardedSub)
  result.m += 1

# a cast of a struct: to its own type, no C cast (which ISO C has not, and
# MSVC refuses); to another of its size, its bytes
type
  PairA = object
    x, y: int32
  PairB = object
    lo, hi: int32

proc structCasts*(a, b: int32): (int32, int32) {.def.} =
  let p = PairA(x: a, y: b)
  let same = cast[PairA](p)
  let other = cast[PairB](same)
  (other.lo, other.hi)

proc wrapIndex(index: PyObject, n: int): PyObject {.def.} =
  ## A copy of a parameter that is given another value holds its own
  ## reference (one that never is borrows the parameter's: see `keptIndex`).
  var index = index
  if index of PyInt:
    if index < 0:
      index += n
  index

proc keptIndex(index: PyObject): bool {.def.} =
  var index = index
  if index of PyInt: return index < 0
  false
