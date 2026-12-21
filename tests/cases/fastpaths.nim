## Paths that C takes straight, as Cython does: each as Python has it all the
## same, at its edges.
import py/builtins

# `for i, x in xs` of a list or tuple: a count, not `enumerate`'s tuples
proc counted(xs: PyList): int {.def.} =
  for i, x in xs:
    if i == 1: continue
    result += i * int(x)

proc countedTuple(xs: PyTuple): int {.def.} =
  for i, x in xs: result += i

# (a list that grows as it is walked: its new items are walked too)
proc grownWalk(n: int): int {.def.} =
  var xs = PyList()
  xs.append(1)
  for x in xs:
    result += int(x)
    if len(xs) < n: xs.append(int(x) + 1)

# (any other object Python iterates: a list of a subclass, a generator)
proc walked(xs: PyObject): PyList {.def.} =
  result = PyList()
  for x in xs: result.append x

# `s[i]` of a str, by a C index: its character, `^k` and negative too
proc charAt(s: PyStr; i: int): int {.def.} =
  if s[i] == 'l': 1 else: 0

proc wideAt(s: PyStr; i: int): bool {.def.} = s[i] == 'e'

# `b[i]` of bytes, by a C index: its byte
proc byteAt(b: PyBytes; i: int): int {.def.} = int(b[i])
proc byteObj(b: PyBytes; i: int): PyObject {.def.} = b[i]
proc lastByte(b: PyBytes): int {.def.} = int(b[^1])

# slices by C bounds, of a str, list, tuple or bytes
proc strPart(s: PyStr; a, b: int): PyStr {.def.} = s[a ..< b]
proc strTail(s: PyStr; a: int): PyStr {.def.} = s[a .. ^1]
proc strInner(s: PyStr): PyStr {.def.} = s[1 .. ^2]
proc listPart(xs: PyList; a, b: int): PyList {.def.} = xs[a .. b]
proc tuplePart(t: PyTuple; a: int): PyObject {.def.} = t[a .. ^1]
proc bytesPart(b: PyBytes; a, b2: int): PyObject {.def.} = b[a ..< b2]

# an f-string's C integers: their digits
proc digits(i: int; u: uint64; c: cint): PyStr {.def.} = fmt"{i}|{u}|{c}|{i}|{i!s}"

# `len` of a list, tuple or dict
proc lens(xs: PyList; t: PyTuple; d: PyDict): int {.def.} = len(xs) * 100 + len(t) * 10 + len(d)

# a tuple of C numbers made for a loop or a test: no tuple
proc summed(a, b: int): int {.def.} =
  for x in (a, b, a * b):
    result += x

proc floats(a: float): float {.def.} =
  for x in (a, 0.5):
    result += x

proc among(i: int): bool {.def.} = i in (1, 3, 5)

proc swapped(n: int): int {.def.} =
  var a = 1
  var b = 2
  for i in 0 ..< n:
    (a, b) = (b, a + i)
  a * 1000 + b

# `bool(x)`, `int(x)`, `float(x)` of C values: made of them at once
proc flagSet(flags: cint): PyBool {.def.} = PyBool(flags and 4)
proc made(b: bool; x: int64; f: float): PyTuple {.def.} =
  (PyInt(b), PyInt(x), PyFloat(x), PyBool(f), PyBool(x), PyFloat(f))

# (an error in what prelude.nim's template makes is at the source's line)
proc intOf(o: PyObject): PyInt {.def.} = PyInt(o)

# `C(args)`: the class's own vectorcall, its `__init__` of the call's
# arguments; a subclass's, Python's own call
type Pt* = ref object of RootObj
  x*, y*: int
proc `=init`(self: Pt; x: int; y: int = 7) =
  self.x = x
  self.y = y
proc sum(self: Pt): int {.def.} = self.x + self.y

type Pt3* = ref object of Pt   # (its base's `__init__`)
  z*: int
proc `=cinit`(self: Pt3) = self.z = 5
proc zOf(self: Pt3): int {.def.} = self.z

type Bare* = ref object of RootObj   # (no `__init__`: any arguments, as object's)
  n*: int
proc nOf(self: Bare): int {.def.} = self.n

proc made3(x: int): int {.def.} =
  let p = Pt3(x)
  p.sum() + p.z

# (a `=cinit` of the call's arguments, a base's too, of the vectorcall's)
type Sized* = ref object of RootObj
  n*, k*: int
proc `=cinit`(self: Sized; n: int; k: int = 1) =
  self.n = n
  self.k = k
proc nk(self: Sized): int {.def.} = self.n * 10 + self.k

type Sized2* = ref object of Sized
  m*: int
proc `=cinit`(self: Sized2; n: int; k: int = 1) = self.m = n + k
proc `=init`(self: Sized2; n: int; k: int = 1) = self.m += 100
proc mOf(self: Sized2): int {.def.} = self.m

# `import` in a proc: the module of sys.modules, or imported as it runs
proc colorsys(): float {.def.} =
  import py/colorsys
  float(colorsys.rgb_to_hsv(0.0, 0.0, 1.0)[2])

# `a & b` of lists, tuples and `bytes`: Python's `+`, of their kind
proc joinedLists(a, b: PyList): PyTuple {.def.} =
  let c = a & b
  (c, len(c), len(a & b & a))
proc joinedTuples(a, b: PyTuple): PyTuple = a & b
proc joinedTuplesDef(a, b: PyTuple): PyTuple {.def.} = joinedTuples(a, b)
proc joinedBytes(a, b: PyBytes): PyTuple {.def.} = (a & b, len(a & b))
proc joinedAny(a: PyObject; b: PyStr): PyStr {.def.} = a & b

proc grown(a: PyList; b: PyBytes): PyTuple {.def.} =
  var x = a & a
  x &= a
  var y = b
  y &= b
  (x, y)

# Nim's `abs` of a C number: C's
proc absOf(i: int; f: float): PyTuple {.def.} = (abs(i), abs(f), abs(-3'i32))

# a builtin's method: C's (`add` of a set, `sort` of a list), or its type's
# own, taken once; of a subclass, its own
proc setOf(n: int): int {.def.} =
  var s = PySet()
  for i in 0 ..< n: s.add(i mod 4)
  len(s)
proc sortedOf(xs: PyList): PyList {.def.} =
  var ys = PyList(xs)
  ys.sort()
  ys
proc counted3(xs: PyList): int {.def.} = int(xs.count(3))
proc counted3o(f: PyObject): int {.def.} =
  let xs: PyList = f()   # (of a subclass: Python's call is its)
  int(xs.count(3))
proc upperOf(s: PyStr): PyStr {.def.} = s.upper()
proc missing(s: PyStr): PyObject {.def.} = s.nosuch()
proc madeOf(o: PyObject): PyTuple {.def.} = (PyList(o), PyTuple(o), len(PySet(o)))

# a float literal: an object made once
proc scaled(o: PyObject): PyObject {.def.} = o * 1.5

# a str's methods of None: Python's AttributeError
proc splitOf(s: OrNone[PyStr]; sep: OrNone[PyStr]): PyList {.def.} = s.split(sep)
proc startsHe(s: OrNone[PyStr]): bool {.def.} = s.startswith("he")

# two objects compared: Python's operator (of no identity shortcut); two
# ints or two floats in C
proc compared(a, b: PyObject): PyTuple {.def.} = (a == b, a < b, a <= b, a > b, a >= b)
proc sameEq(a: PyObject): bool {.def.} = a == a

# `x in s` of a str, and `d[k]` of a dict: their own, with Python's errors
proc hasLo(s: OrNone[PyStr]): bool {.def.} = "lo" in s
proc hasAny(s: PyStr; x: PyObject): bool {.def.} = x in s
proc keyed(d: OrNone[PyDict]; k: PyObject): PyObject {.def.} = d[k]
proc keyedA(d: PyDict): PyObject {.def.} = d["a"]
proc keyedOf(f: PyObject): PyObject {.def.} =
  let d: PyDict = f()   # (of a subclass: its `__missing__`)
  d["zz"]
proc modeOf(mode: PyObject = "r"): int {.def.} =
  if mode == "w": 1 elif mode == "r": 2 else: 0

# an override of a cpdef method: cpdef too, as Cython requires (a Python
# call of it finds its own, and Nim's call a Python subclass's)
type
  Plane* = ref object of RootObj
  Tile* = ref object of Plane
    side: cdouble

method area(self: Plane): cdouble {.cpdef, base.} = 0.0
method area(self: Tile): cdouble = self.side * self.side

proc tile(side: cdouble): Tile {.def.} =
  result = Tile()
  result.side = side

proc areaOf(p: Plane): cdouble {.def.} = p.area()

# `max` and `min` of two objects: Python's, the first of two equal ones
proc maxMin(a, b: PyObject): PyTuple {.def.} = (max(a, b), min(a, b))

# slices of a str and bytes by C bounds; of None, Python's TypeError
proc strCut(s: OrNone[PyStr]; a, b: int): PyStr {.def.} = s[a ..< b]
proc bytesCut(s: PyBytes; a, b: int): PyBytes {.def.} = s[a ..< b]
proc strRest(s: PyStr): PyStr {.def.} = s[1 .. ^1]

# getattr with a default: the default only of an AttributeError
proc attrOr(o: PyObject; name: PyStr; d: PyObject): PyObject {.def.} =
  getattr(o, $name, d)

# a call that leaves defaults out
proc withDefaults(a: int; b: int = 2; c: PyObject = nil): PyTuple {.def.} = (a, b, c)

# `s[i]` of a str, wanted as an object: its str of one character, as
# Python's (a comparison with a character stays C's)
proc charUpper(s: PyStr): PyStr {.def.} = s[0].upper()
proc charFmt(s: PyStr; b: bool): PyStr {.def.} = &"{s[0]}{\".D\"[b]}{s[^1]}"
proc charList(s: PyStr): PyList {.def.} =
  result = PyList()
  result.add s[1]
proc charIs(s: PyStr; o: PyObject): bool {.def.} = o == s[0]
proc charA(s: PyStr): bool {.def.} = s[0] == 'a' and s[^1] == 'c'

# an object's bits with a C enum's member: as `cint`s
type Bits* {.anonymous.} = enum
  BIT_ONE = 1
  BIT_TWO = 2
proc bitsOf(xs: PyList): PyList {.def.} =
  result = PyList()
  for x in xs:
    result.add PyBool(cint(x) and cint(BIT_TWO))
    result.add cint(x) or cint(BIT_ONE)

# a conversion the source writes, `int(a) + int(b)`: each converted, as the
# translator's casts, and C's `+`; of no conversion written, Python's
proc convAdd(a, b: PyObject): int {.def.} = int(a) + int(b)
proc convHalf(x: PyObject): float {.def.} = float(x) * 0.5
proc convDiv(a: PyObject): int {.def.} = int(a div 7) + int(a mod 7)
proc implicitAdd(n: int; o: PyObject): PyObject {.def.} = n + o

# a list's `reverse`; a dict's `values()` and `keys()` walked
proc reversedOf(xs: PyList): PyList {.def.} =
  var ys = PyList(xs)
  ys.reverse()
  ys
proc valuesSum(d: PyDict): int {.def.} =
  for v in d.values(): result += int(v)
proc keysOf(d: PyDict): PyList {.def.} =
  result = PyList()
  for k in d.keys(): result.add k
proc valuesOfMade(f: PyObject): int {.def.} =
  let d: PyDict = f()   # (a subclass: its own `values()`)
  for v in d.values(): result += int(v)
proc valuesGrow(d: PyDict): int {.def.} =
  for v in d.values():
    d[result + 100] = v
    result += 1

# isinstance of Python's types, a subclass's too
proc numberish(o: PyObject): bool {.def.} = isinstance(o, (PyInt, PyFloat))
proc listish(o: PyObject): bool {.def.} = isinstance(o, PyList) or isinstance(o, PyDict)

# `*args` of positional arguments
proc starred(a: PyObject; rest: varargs[PyObject]): PyTuple {.def.} = (a, rest)

# `div` and `mod` of an object by a C integer: Python's, rounded down
proc divModBy(a: PyObject; c: int): PyTuple {.def.} = (a div c, a mod c)

# a `PyList` is a reference, as Python's list is: a local, a field or an
# item that takes one holds the same list
type ListBox* = ref object
  items: PyList
proc sharedLen(xs: PyList): int {.def.} =
  let ys = xs
  var zs = ys
  result = len(zs) + ys.len
  for y in ys:
    if y in zs and ys[0] == y: result += 1
proc changedCopy(xs: PyList): PyList {.def.} =
  var ys = xs
  ys[0] = 5
  ys.add 6
  ys
proc storedCopy(xs: PyList; b: ListBox): PyList {.def.} =
  let ys = xs
  b.items = ys
  b.items.add 7
  b.items
proc itemChanged(rows: PyList): PyList {.def.} =
  var ys = rows
  ys[0] = 9
  ys

# a bytes' items, from its buffer: the byte itself where it is only read
# as a C number; a bytearray's item, by an index Python takes, checked
proc byteSum(b: PyBytes): int {.def.} =
  for c in b: result += int(c)
proc byteObjs(b: PyBytes): PyList {.def.} =
  result = PyList()
  for c in b:
    if c == 200: result.add -1 else: result.add c
proc byteLen(b: PyBytes): int {.def.} = len(b)
proc arrAt(i: int): int {.def.} =
  var a = bytearray(4)
  a[1] = 200'u8
  a[3] = 9'u8
  int(a[i])
proc arrSet(i: int; v: uint8): PyObject {.def.} =
  var a = bytearray(3)
  a[i] = v
  inc a[0]
  a
# Nim's `char` is 0 .. 255, where C's may be signed
proc highChar(): PyList {.def.} =
  let a = char(200)
  result = PyList()
  result.add(a > 'a')
  result.add(a <= 'a')
  result.add(ord(a))
  result.add(int(a) + 1)

# Python's library where C has the same, called by position: C's call
import py/os
import py/weakref
from py/builtins import sorted
from py/threading import get_ident
proc fsPath(x: PyObject): PyObject {.def.} = os.fspath(x)
proc fsEncode(x: PyObject): PyObject {.def.} = os.fsencode(x)
proc threadId(): PyObject {.def.} = get_ident()
proc weakTo(x: PyObject): PyObject {.def.} = weakref.ref(x)
proc weakCalling(x, f: PyObject): PyObject {.def.} = weakref.ref(x, f)
proc zeros(n: int): PyObject {.def.} = bytearray(n)
proc zerosWide(n: uint64): PyObject {.def.} = bytearray(n)   # (Python's)
proc viewOf(o: PyObject): PyObject {.def.} = memoryview(o)
proc sortedItems(o: PyObject): PyList {.def.} = sorted(o)

# `x in {"a", "b"}` of literals: a frozenset made once, not a set each time
proc rgbLike(f: PyObject): bool {.def.} = f in {"rgb24", "bgr24"}
proc notRgb(f: PyObject): bool {.def.} = f notin {"rgb24", "bgr24"}

# `d.get(k, default)` of a dict where classes have a `get` too: the dict's,
# and a default tuple of literals made once
type Shelf* = ref object of RootObj
proc get(self: Shelf, key: PyObject): PyObject {.def.} = "shelf"
type Drawer* = ref object of RootObj
proc get(self: Drawer, key: PyObject, default: PyObject = nil): PyObject {.def.} = "drawer"
let sizes = {"a": (1, 2, "x")}
proc sizeOf(k: PyObject): PyObject {.def.} =
  let (n, w, name) = sizes.get(k, (nil, nil, nil))
  (n, w, name)
proc noneTuple(k: PyObject): PyObject {.def.} = sizes.get(k, (nil, nil, nil))

# A slice of literals, `a[0..^1]`: made once
proc wholeAnd(a: PyObject, i: int): PyObject {.def.} = a[0..^1, i]
proc slices(a: PyObject): PyList {.def.} =
  result = PyList()
  result.add a[0..^1]
  result.add a[1..<3]
  result.add a[^2..^1]
  result.add a[1..2]
  result.add a[^3..<(^1)]
  result.add a[1..<(^1)]
  result.add a[^3 ..< ^1]
  result.add a[1 ..< ^1]

# `x in {1, 2}` of int literals: Python's set of an object (its ints any),
# Nim's own of a number
proc intsIn(x: PyObject): bool {.def.} = x in {1, 2, 300}
proc intsNotIn(x: PyObject): bool {.def.} = x notin {1, -4}
proc cIntsIn(x: int): bool {.def.} = x in {1, 2} and (x + 1) notin {3, 9}

# A str's method of what a str's method gives (`s.strip().lower()`): the
# str's own, as of a `str`
proc normalized(p: PyStr): PyObject {.def.} = p.strip().lower().removesuffix("le")
proc fields(p: PyStr): PyObject {.def.} = p.strip().split(",")
