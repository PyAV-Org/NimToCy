## Exercises most of the supported syntax. `features_check.py` imports the
## compiled module and checks behaviour.

import py/math
import std/algorithm

type
  Count = cint

  Color = enum
    red, green = 5, blue

  Point = object
    x, y: cdouble

  Shape* = ref object of RootObj
    name* {.public.}: PyStr
    sides {.readonly.}: cint
    scale: cdouble

  Square* = ref object of Shape
    side: cdouble

method area(self: Shape): cdouble {.cpdef, base.} =
  ## Area of the shape.
  0.0

method area(self: Square): cdouble {.cpdef.} =
  self.side * self.side * self.scale

proc newSquare*(side: cdouble; name = "square"): Square {.cpdef.} =
  result = Square()
  result.name = name
  result.sides = 4
  result.side = side
  result.scale = 1.0

proc sumTo*(n: cint): clonglong {.cpdef.} =
  ## Sum of 0..n inclusive, with a typed loop counter.
  var total: clonglong = 0
  for i in 0..n:
    total += i
  total

proc countdownList(n: int): PyList {.def.} =
  result = PyList()
  for i in countdown(n, 1):
    result.add i

proc bits(a, b: cint): cint {.cpdef, raises: [].} =
  (a and b) or (a xor b) shl 1

proc logic(a, b: bool): bool {.def.} =
  not (a and b) or (a xor b)

proc classify(n: cint): PyStr {.def.} =
  case n
  of 0: result = "zero"
  of 1, 2, 3: result = "small"
  of 4..9: result = "medium"
  else: result = "large"

proc colorValue(c: Color): cint {.cpdef.} =
  if c == green: return 50
  elif c == blue: return 60
  cint(c)

proc pointDist(ax, ay, bx, by: cdouble): cdouble {.def.} =
  var a = Point(x: ax, y: ay)
  var b: Point
  b.x = bx
  b.y = by
  let dx = a.x - b.x
  let dy = a.y - b.y
  math.sqrt(dx * dx + dy * dy)

proc firstPositive(xs: PyList): PyObject {.def.} =
  for x in xs:
    if x > 0:
      return x
  return nil

proc pointerWork(): cint {.def.} =
  var value: cint = 41
  var p: ptr cint = addr value
  if p != nil:
    p[] = p[] + 1
  var q: ptr cint = nil
  if q == nil and not p.isNil:
    result = p[]

proc strings(name: PyStr): PyStr {.def.} =
  var s = "hello, " & name
  s.add "!"
  if s.len > 5:
    s = s & " (" & $s.len & ")"
  s

proc slices(xs: PyList): PyList {.def.} =
  @[xs[^1], xs[1..2], xs[1..<2], xs[1..^1]]

proc safeDiv(a, b: cint): cint {.def.} =
  try:
    if b == 0:
      raise newException(ValueError, "division by zero")
    result = a div b
  except ValueError as e:
    result = -1
  finally:
    discard

proc mapping(): PyDict {.def.} =
  var d = {"a": 1, "b": 2}.toTable
  result = PyDict()
  for k, v in d:
    result[k] = v * 10

proc shadow(flag: bool): cint {.def.} =
  if flag:
    var x: cint = 3
    result = x
  else:
    var x: cdouble = 2.5
    result = cint(x * 2)

# `x_2` names the shadowing `x`: a local of that name is another variable
proc shadowNamed(): cint {.def.} =
  var x: cint = 1
  block:
    var x: cint = 2
    result = x
  var x_2: cint   # (Nim's 0, not the shadowing x's 2)
  result += x_2 + x

# a C local without a value is Nim's zero, each time it is declared
proc zeroed(n: cint): cint {.def.} =
  for i in 0 ..< n:
    var y: cint
    var p: ptr cint
    if p == nil: result += y
    y = 7

proc whileLoop(limit: cint): cint {.def.} =
  var n: Count = 0
  while true:
    inc n
    if n >= limit:
      break
  n

proc ternary(a: cint): PyStr {.def.} =
  if a > 0: "pos" elif a < 0: "neg" else: "zero"

proc shapeArea(s: Shape): cdouble {.def.} =
  s.area()

# `=cinit` and `=init` are `__cinit__` and `__init__`; Nim's destructor hook
# is `__dealloc__`.
type
  Handle = ref object of RootObj
    p: pointer

proc `=cinit`(self: Handle; size: cint = 0) =
  self.p = nil

proc `=init`(self: Handle; size: cint = 0) =
  discard size

proc `=destroy`(self: Handle) =
  if self.p != nil:
    self.p = nil

# `nil` is `cython.NULL` through a pointer typedef.
type IntPP = ptr ptr cint

proc nilSites(pp: ptr IntPP) =
  if pp[][] != nil:
    pp[][] = nil

# A plain class with only fields gets its `__init__` written for it.
type Marker {.pyclass.} = ref object
  x: float
  y: float
  label: PyStr

proc `=repr`(self: Marker): PyStr =
  return "<" & self.classModule & "." & self.className & " " & self.label & ">"

proc `$`(self: Marker): PyStr =
  return self.label

let PyDunderAll = ["Marker"]

# A `{.compileTime.}` proc is run by Nim when translating; only its results
# reach the output.
proc fourcc(tag: string): cint {.compileTime.} =
  cint(ord(tag[0]) + ord(tag[1]) shl 8 + ord(tag[2]) shl 16 + ord(tag[3]) shl 24)

let testTag: cint = fourcc("test")

# Nim's container names are Python's special methods.
proc len(self: Marker): int =
  return 2

proc `[]`(self: Marker; i: int): float =
  if i == 0: self.x else: self.y

proc `[]=`(self: Marker; i: int; value: float) =
  if i == 0: self.x = value
  else: self.y = value

proc contains(self: Marker; value: float): bool =
  return value == self.x or value == self.y

iterator items(self: Marker): float =
  for i in 0 ..< self.len:
    yield self[i]

proc tagBytes(short: bool): PyBytes {.def.} =
  if short: PyBytes("ab") else: PyBytes("abcd")

proc sign(n: cint): PyStr {.def.} =
  if n == 0:
    "zero"
  elif n > 0:
    (if n > 100: "big" else: "positive")
  else:
    "negative"

proc moduleName(): PyObject {.def.} =
  return `=name`

proc setDoc(f: PyObject; text: PyStr): PyObject {.def.} =
  f.`=doc` = text
  return f.`=doc`

proc lookups(cls, obj: PyObject): PyObject {.def.} =
  discard obj.`=dict`
  return cls.`=mro`

proc `=bool`(self: Marker): bool =
  return self.x != 0

proc scale(pts: int64; num: uint64): int64 =
  return pts * int64(num)

proc asBytes(data: pointer; n: int8): ptr uint8 =
  if n == 0: return nil
  return cast[ptr uint8](data)

proc widen(a: int16; b: uint16; c: uint32): int32 =
  return int32(a) + int32(b) + int32(c)

type Trait = enum
  visible, pinned, dirty

type Widget = ref object of RootObj
  traits: set[Trait]

# Only `method` puts a cdef proc in the class's vtable, where a subclass can
# override it; a cdef proc taking `self: Widget` is a plain function. An
# override raises no more than its base allows, and is noexcept with it.
method touch(self: Widget) {.base, raises: [].} =
  self.traits.incl dirty
  self.traits.excl pinned
  if visible in self.traits and pinned notin self.traits:
    self.traits = {visible, dirty}
  if self.traits == {}:
    self.traits = self.traits + {pinned}

proc isDirty(self: Widget): bool =
  return dirty in self.traits

proc dirtied(self: Widget): bool {.def.} =
  self.touch()
  return self.isDirty()

type Gadget = ref object of Widget

method touch(self: Gadget) =
  self.traits = {}

proc traitCount(self: Widget): int {.def, property.} =
  ## How many traits are set.
  return 0

proc pinnedBy(self: Widget): PyStr {.def, property.} =
  ## Who pinned it.
  ##
  ## :type: str, never empty
  return "someone"

proc drain(self: Widget): int {.def.} =
  while (var who = self.pinnedBy; who != ""):
    result += len(who)
    if (let n: int = self.traitCount; n) > 3: break

proc blankWidget(): Widget =
  return Widget.`=new`(Widget)

proc assign(prop: PyObject; target: Widget; value: PyObject) {.def.} =
  discard prop.`=set`(target, value)

proc add(self: Widget; n: int): int {.def.} =
  self.traitCount + n

proc addTwice(self: Widget; n: int): int {.def.} =
  self.add(self.add(n))

const maskBit: cint = 4

proc masks(flags: cint; other: auto): cint =
  ## `and`/`or`/`not` are bitwise on integers, whatever else is in the expression.
  var f = flags
  f = f or maskBit
  f = f and not maskBit
  if (f and maskBit) != 0 and other != nil:
    f = f xor 1
  if (flags and other) == 0:
    return (if other: flags else: 0) or maskBit
  (f shr 2) and 255

type Py_buffer {.importc.} = object

type Bytes = ref object
  size: cint

proc `=getbuffer`(self: Bytes; view: ptr Py_buffer; flags: cint) =
  if (flags and 1) != 0:
    raise newException(ValueError, "read-only")

proc `=releasebuffer`(self: Bytes; view: ptr Py_buffer) =
  discard

type Pair = object
  lo: int16
  hi: int64

type Packed* = ref object of RootObj
  ## Fields are declared to Cython widest first, so the object has no padding
  ## between them on any platform; fields of one width keep this order.
  ready: bool
  count: cint
  name: PyStr
  stamp: int64
  pair: Pair
  kind: int16
  traits: set[Trait]
  data: ptr cchar
  total: clong
  small: array[3, uint8]

type Local = ref object
  flag: bool
  owner: OrNone[Packed]
  ratio: float32

proc `=eq`(self: Local; other: auto): bool =
  ## Equal to its owner. (Only a type slot calls this.)
  if other.`=eq`(self.owner):
    return true
  self.flag

proc `=hash`(self: Local): int =
  (if self.flag: 1 else: 0)

proc limits(n: int64): bool =
  ## `high(T)` and `low(T)` are C's limits of the type.
  if n > high(int32) or n < low(int32):
    return false
  var widest = high(int)
  var small: cint = low(cint)
  var zero = low(uint16)
  n < high(uint8) and widest > small and zero == 0

proc `=lt`(self: Local; other: auto): bool =
  self.ratio < other.ratio

proc `=neg`(self: Local): Local =
  self

proc `=radd`(self: Local; other: auto): PyObject =
  other

proc `=float`(self: Local): float =
  self.ratio

proc `=reduce`(self: Local): Packed =
  self.owner

type Suit = enum
  hearts, spades, clubs

proc colour(s: Suit; loud: bool): cint =
  ## A `case` that names every member ends in `else`.
  case s
  of hearts: result = 1
  of spades, clubs: result = 2
  case loud
  of true: result = result * 2
  of false: discard

type Scalar* = PyInt | PyFloat | PyStr | Packed
  ## What `describe` accepts: a union of Python types is a `TypeAlias`.

proc describe(value: Scalar): PyStr {.def.} =
  $value

proc minusMax(): int64 {.def.} =
  ## A limit after `-` is cimported too.
  -high(int16)

proc bump*(x: PyInt; flag: PyBool; m: Marker): PyObject =
  ## Python types a C declaration can't spell (`int`, `bool`, a plain
  ## class) are `object` in the .pxd, and in this signature to match it.
  if flag: x + 1 else: x

proc callBump(x: PyInt; flag: PyBool; m: Marker): PyObject {.def.} =
  bump(x, flag, m)

# Parameters are immutable, as in Nim: a body that changes one shadows it.
proc countdown(n: cint): cint =
  var n = n
  while n > 0:
    n -= 1
    result += 1

# Shadowing keeps the outer variable, as in Nim: Python gets another name.
proc shadows(x: int; flag: bool): int {.def.} =
  if flag:
    var x = x
    x += 1
    result += x
  for x in 0 ..< 3:
    result += x
  result += x

# An item of a `PyListOf[Widget]` is a Widget, as Nim types it.
proc dirtyCount(ws: PyListOf[Widget]): int {.def.} =
  for w in ws:
    w.touch()
    if w.isDirty(): result += 1

# What a class's `items` iterator, or a called iterator, yields types the
# loop variable.
type Shelf = ref object of RootObj
  stock: PyListOf[Widget]

iterator items(self: Shelf): Widget =
  for w in self.stock:
    yield w

iterator dirtyOnes(self: Shelf): Widget {.def.} =
  for w in self:
    if w.isDirty(): yield w

proc shelfCount(ws: PyListOf[Widget]): int {.def.} =
  var shelf = Shelf()
  shelf.stock = ws
  for w in shelf:
    w.touch()
  for w in shelf.dirtyOnes():
    if w.isDirty(): result += 1

# Python's `range` counts like a Nim range.
proc evens(n: int): int {.def.} =
  for i in range(0, n, 2):
    result += i

# A `var` parameter of a C type is passed by reference: a pointer the
# caller fills with the address of its variable.
proc swapInts(a, b: var cint) =
  let tmp = a
  a = b
  b = tmp

proc bumpTwice(x: var cint): cint =
  x += 1
  swapInts(x, x)
  inc x
  return x

proc swapped(a, b: cint): (cint, cint) {.def.} =
  var a = a
  var b = b
  swapInts(a, b)
  discard bumpTwice(b)
  return (a, b)

# `=init` and `=getattr` are `__init__` and `__getattr__`, declared or called.
type Tagged {.pyclass.} = ref object of ValueError
  tag: PyStr

proc `=init`(self: Tagged; tag: PyStr) =
  discard super().`=init`("tagged: " & tag)
  self.tag = tag

type Echo = ref object of RootObj
  hits: int

proc `=getattr`(self: Echo; name: PyStr): PyObject =
  self.hits += 1
  return name & "!"

# Python's for/else is a flag in Nim.
proc firstNegative(xs: PyListOf[PyInt]): PyObject {.def.} =
  var found = false
  var result2: PyObject = nil
  for x in xs:
    if x < 0:
      found = true
      result2 = x
      break
  if not found:
    raise newException(ValueError, "no negative number")
  return result2

# `=enter` and `=exit` are `__enter__` and `__exit__`: a context manager.
type Guard = ref object of RootObj
  depth {.readonly.}: int

proc `=enter`(self: Guard): Guard =
  self.depth += 1
  self

proc `=exit`(self: Guard; excType, excValue, traceback: PyObject) =
  self.depth -= 1

proc guarded(g: Guard): int {.def.} =
  let inside = g.`=enter`()
  result = inside.depth
  g.`=exit`(nil, nil, nil)

# More special methods: `=int`, `=setattr` and `=class_getitem`.
type Knob = ref object of RootObj
  level {.readonly.}: int

proc `=int`(self: Knob): int = self.level

proc `=setattr`(self: Knob; name: PyStr; value: PyObject) =
  if name == "level":
    self.level = value
  else:
    raise newException(KeyError, name)

proc `=class_getitem`(cls: typedesc[Knob]; item: PyObject): PyObject =
  return item

proc knobOf(level: int): Knob {.def.} =
  result = Knob()
  result.level = level

# `{.raises: [...].}` is checked; `raises: []` is Cython's `noexcept`.
proc checkedHalf(n: cint): cint {.raises: [ValueError].} =
  if n mod 2 != 0:
    raise newException(ValueError, "odd")
  n div 2

proc lookupHalf(n: cint): cint {.raises: [KeyError].} =
  if n < 0:
    raise newException(KeyError, "negative")
  n

proc safeHalf(n: cint): cint {.raises: [].} =
  try:
    result = checkedHalf(lookupHalf(n))
  except ValueError, KeyError:
    result = -1

proc vouched(xs: PyList): cint {.raises: [].} =
  {.cast(raises: []).}:
    result = cint(len(xs))

proc halves(a, b: cint; xs: PyList): (cint, cint, cint) {.def.} =
  (safeHalf(a), safeHalf(b), vouched(xs))

# Nim's float constants are C's `INFINITY` and `NAN`, as in Nim's own C.
proc ratio(num, den: cint): cdouble {.nogil, raises: [].} =
  if den != 0: num.cdouble / den.cdouble
  elif num == 0: NaN
  elif num > 0: Inf
  else: NegInf

proc ratios(num, den: cint): cdouble {.def.} = ratio(num, den)

# `x of T` is `isinstance(x, T)`, for a class or a Python type of prelude.nim.
proc isGadget(w: Widget): bool {.def, raises: [].} = w of Gadget
proc isSequence(o: PyObject): bool {.def, raises: [].} =
  not (o of PyInt) and (o of PyList or o of PyTuple)

# C-only code raises nothing: a C array's items, conversions.
proc spans(a, b, c: cint): cdouble {.raises: [].} =
  var xs: array[3, cint] = [a, b, c]
  var total: cint = 0
  for x in xs: total += x
  total.cdouble() + c.cdouble

proc spanned(a, b, c: cint): cdouble {.def.} = spans(a, b, c)

# A proc type is a C function pointer, so `nil` is NULL.
type Tick = proc (x: cint): cint {.cdecl, raises: [].}
proc tick(x: cint): cint {.cdecl, raises: [].} = x + 1
proc hasTick(on: bool): bool {.def.} =
  var cb: Tick = nil
  if on: cb = tick
  cb != nil

# `when`: only the branch Nim would compile is translated. Conditions may use
# consts, {.compileTime.} procs and `defined` (the tester passes
# -d:nimextTest).
const Tier = 2
proc doubled(x: int): int {.compileTime.} = 2 * x

when Tier > 1:
  proc tierName(): PyStr {.def.} = "high"
else:
  proc tierName(): PyStr {.def.} = "low"

type Rig = ref object of RootObj
  base: cint
  when doubled(Tier) == 4:
    boost: cint

proc rigged(x: cint): cint {.def.} =
  when defined(nimextTest) and not defined(nimextNever):
    result = x + 1
  else:
    result = x
  var r = Rig()
  r.boost = 2
  result += (when Tier >= 2: r.boost else: r.base)

# {.noGcClear.}: the GC leaves the fields of a Keeper in a cycle, so
# `=destroy` may still use them.
type Keeper {.noGcClear.} = ref object of RootObj
  items: PyObject   # (the list itself, shared: a `PyList` field takes a copy)
  loop: PyList

proc `=destroy`(self: Keeper) =
  discard self.items.clear()

proc keeperCycle(): PyList {.def.} =
  result = @[]
  var k = Keeper()
  k.items = result
  k.loop = @[]
  k.loop.add k   # a cycle the GC breaks by clearing the list, not k
  result.add 1

# `^k` counts from the end, as in Nim: `-k` in a Python sequence, `N - k` in a
# C array (Cython would read before a C array's start).
proc lastOf(xs: PyList): PyObject {.def.} = xs[^1]
proc lastTwo(xs: PyList): PyList {.def.} = xs[^2..^1]

proc fromEnd(k: cint): cint {.def.} =
  var a: array[4, cint] = [10, 20, 30, 40]
  a[^1] + a[^k]

# Nim's `pairs`: an index and an item, a key and a value, or a class's own
type Slot = ref object
  n: cint

type Rack = ref object
  items: PyListOf[Slot]   # a field named like the iterator

iterator pairs(self: Rack): (int, Slot) =
  for i, s in self.items:
    yield (i, s)

proc slotOf(n: cint): Slot {.def.} =
  result = Slot()
  result.n = n

proc rackOf(slots: PyListOf[Slot]): Rack {.def.} =
  result = Rack()
  result.items = slots

proc slotSum(slots: PyListOf[Slot]): int {.def.} =
  for i, s in slots:
    result += i * s.n

proc rackSum(rack: Rack): int {.def.} =
  for i, s in rack:
    result += i * s.n
  for i, s in rack.pairs:
    result += i * s.n

proc charIndexes(s: PyStr; t: PyTuple): int {.def.} =
  for i, ch in s:
    result += i
  for i, x in t:
    result += i

proc dictPairs(d: PyDictOf[PyStr, int]): int {.def.} =
  for k, v in d:
    result += len(k) * v

proc arraySum(k: cint): int {.def.} =
  var arr: array[3, cint] = [k, 2 * k, 3 * k]
  for i, x in arr:
    result += i * x
  for x in arr:
    result += x

# Loops that fill a list or dict: comprehensions
proc invertedPairs(d: PyDict): PyDict {.def.} =
  result = PyDict()
  for k, v in d: result[v] = k
proc afterFirst(t: PyTuple): PyList {.def.} =
  result = PyList()
  for i, x in t:
    if i > 0: result.add x
proc rackProducts(rack: Rack): PyList {.def.} =
  result = PyList()
  for i, s in rack: result.add i * s.n
proc slotNs(slots: PyListOf[Slot]): PyList {.def.} =
  result = PyList()
  for s in slots: result.add s.n
proc dictKeys(d: PyDict): PyList {.def.} =
  result = PyList()
  for k in d.keys: result.add k

proc kwargLengths(kwargs: PyKwargs): int {.def.} =
  for k, v in kwargs:
    result += len(k) * 10 + len($v)

# A template of static parameters: Nim computes each call when translating.
template fourcc*(a, b, c, d: static[char]): cint =
  cast[cint]((a.uint32) or (b.uint32 shl 8) or (c.uint32 shl 16) or (d.uint32 shl 24))

const avc1 = fourcc('a', 'v', 'c', '1')

proc tagKind(tag: cint): cint {.def.} =
  case tag
  of avc1: 1
  of fourcc('h', 'v', 'c', '1'): 2
  else: 0

# A list is a value, as a `seq` is: `var b = a`, `b = a` and returning a
# parameter or a field copy it.
proc copiedList(a: PyList; rows: PyListOf[PyList]): PyList {.def.} =
  # (a `PyList` is a reference, as Python's list is: each name holds the
  # same list)
  var b = a
  b.add 1
  var a = a
  a.add 2
  var row = rows[0]
  row.add 3
  b = row
  b.add 4
  result = a

proc sameList(a: PyList): PyList {.def.} = a

proc copiedBytes(a: bytearray): bytearray {.def.} =
  var b = a
  b.append(1)
  result = a

# `sink`: the proc takes the value over, and may change it; a caller's
# last read moves it, any other copies it. `lent`: a location, not a copy.
type Shelf2 = ref object of RootObj
  stock: PyList

proc `=init`(self: Shelf2) = self.stock = []

proc hold(self: Shelf2; xs: sink PyList) {.def.} =
  xs.add 0
  self.stock = xs

proc held(self: Shelf2): lent PyList {.def.} = self.stock

proc heldCopy(self: Shelf2): PyList {.def.} = self.stock

proc shelved(a: PyList): Shelf2 {.def.} =
  result = Shelf2()
  var mine = PyList()
  mine.add 9
  result.hold(a)      # a parameter's list: the same one (a reference)
  result.hold(mine)

# Python's special names: `=x` is `__x__`.
type Countdown* = ref object of RootObj
  left: cint

proc `=init`(self: Countdown; n: cint) = self.left = n
proc `=iter`(self: Countdown): Countdown = self
proc `=next`(self: Countdown): cint =
  if self.left <= 0: raise StopIteration()
  self.left -= 1
  self.left + 1
proc `=call`(self: Countdown; by: cint): cint = self.left * by
proc `=floordiv`(self: Countdown; other: cint): cint = self.left div other
proc `=format`(self: Countdown; spec: PyStr): PyStr = "countdown:" & spec
proc countdownName(): PyObject {.def.} = Countdown.`=qualname`

# A first parameter `typedesc[C]` makes a static method; {.classmethod.} one
# given the class it is called on.
proc kind(cls: typedesc[Dial]): PyObject {.def, classmethod.} =
  return cls.`=name`

# doctest finds the examples of a static method, and of an extension type's
# property (in the module's `__test__`)
type Dial* = ref object of RootObj
  turns: cint

proc fresh(cls: typedesc[Dial]; turns: cint): Dial {.def.} =
  ## A dial turned `turns` times.
  ##
  ## >>> Dial.fresh(2).turned
  ## 2
  result = Dial()
  result.turns = turns

proc turned(self: Dial): cint {.def, property.} =
  ## How many times it was turned.
  ##
  ## >>> Dial.fresh(3).turned
  ## 3
  self.turns

# A C value's parameter is used as it is, not copied: on x86-64 a `va_list`
# is an array, which C cannot assign.
{.push header: "stdarg.h", importc.}
type va_list* {.incompleteStruct.} = object
{.pop.}

type LogCallback = proc (level: cint; args: va_list) {.cdecl, nogil, raises: [].}

proc quietLog(level: cint; args: va_list) {.cdecl, nogil, raises: [].} =
  if level > 2:
    return

proc logCallback(): LogCallback = quietLog

# A string built with `&=` keeps its pieces until it is read (in C, a list
# joined once).
proc built(n: cint; piece: PyStr): PyStr {.def.} =
  var s = "<"
  for i in 0 ..< n:
    s &= piece
    if len(s) == 4:
      s &= "|"
  s &= ">"
  return s

proc counted(piece: PyStr): PyStr {.def.} =
  var s = piece
  s &= piece
  s &= $len(s)
  return s

proc builtThenRaised(n: cint): PyStr {.def.} =
  var s = ""
  for i in 0 ..< n:
    s &= "x"
  if n > 2:
    raise ValueError(s)
  return s

# A str's characters are Py_UCS4 (as Cython infers them): compared as
# characters, and a str of one as objects.
proc charsOf(s: PyStr): PyList {.def.} =
  result = PyList()
  var vowels = 0
  for c in s:
    if c == 'a' or c == 'e':
      vowels += 1
    result.add $c
  result.add vowels

# `(x, y) = (y, x)` takes both values before it gives either.
proc swappedPair(a, b: int): PyTuple {.def.} =
  var x = a
  var y = b
  (x, y) = (y, x)
  result = (x, y)

# A float that a loop grows is a C double.
proc grown(n: int): float {.def.} =
  var x = 1.0
  for i in 0 ..< n:
    x = x * 2.0
  x

proc doubledTo(n: int): PyList {.def.} =
  result = PyList()
  for i in range(n): result.add i * 2

# d[k] of a dict: a missing key, and None, as Python has them
proc lookedUp(d: PyDict; k: PyObject): PyObject {.def.} = d[k]
proc itemAt(xs: PyList; i: int): PyObject {.def.} = xs[i]

# for k, v in d.items(): an exact dict's own, a subclass's items(), and a
# dict that grows on the way
proc itemPairs(d: PyDict; stopAt: PyObject): PyList {.def.} =
  result = PyList()
  for k, v in d:
    if k == stopAt:
      break
    result.add (k, v)

proc growWhileWalking(d: PyDict) {.def.} =
  for k, v in d:
    d[$k & "!"] = v

# $ of C integers, and & of strs
proc digitsOf(a: int64; b: uint64; c: int8; d: cuint): PyStr {.def.} =
  $a & "," & $b & "," & $c & "," & $d

proc lenOfJoined(a, b: PyStr): int {.def.} = len(a & b)

# an object and a C integer: an int's added and compared in C
proc plusMinus(o: PyObject; c: int): PyTuple {.def.} =
  (o + c, o - c, c - o, o < c, c < o, o == c, c >= o)

# a str's and a dict's methods
# (Nim's own find, for a string, is the one --check sees)
proc strCalls(s, x: PyStr): PyTuple {.def.} =
  (s.startswith(x), s.endswith("z"), s.find(x), s.rfind(x), s.count(x),
   s.replace(x, "-"), x.join(["a", "b"]), s.split(), s.split(x))

proc dictGets(d: PyDict; k: PyObject): PyTuple {.def.} = (d.get(k), d.get(k, 7))

# a tuple and a list of new values and of names
proc mixedSeqs(o: PyObject; n: int): PyTuple {.def.} = ((o, n, o), [n, o, n + 1])

# Python's print, imported as a Nim file must import it
from py/builtins import print

proc say(x: int; to: PyObject) {.def.} = print("say", x, file = to)

# A local read where it may be unbound is checked, and only there.
proc unboundAfterDel(c: bool): PyObject {.def.} =
  var x: PyObject = 1
  if c:
    del x
  x

proc delInLoop(n: int): PyList {.def.} =
  result = PyList()
  var x: PyObject = 0
  for i in 0 ..< n:
    result.add x
    del x

proc delInWhile(n: int): int {.def.} =
  var x: PyObject = 5
  var i = 0
  while i < n:
    result += int(x)
    del x
    i += 1

proc reboundAfterIf(c: bool): PyObject {.def.} =
  var x: PyObject = 1
  del x
  if c:
    x = 2
  else:
    raise newException(ValueError, "no")
  x

proc delInTry(c: bool): PyObject {.def.} =
  var x: PyObject = 1
  try:
    del x
    if c: raise newException(ValueError, "v")
    x = 3
  except ValueError:
    discard
  x

# a list's own methods, and a subclass's
proc indexOf(xs: PyList; x: PyObject): PyObject {.def.} = xs.index(x)

proc noSuchMethod(xs: PyList): PyObject {.def.} = xs.frobnicate()

# Cython's cpython.memoryview
from cpython/memoryview import PyMemoryView_FromObject, PyMemoryView_Check

proc viewOf(o: PyObject): PyObject {.def.} =
  result = PyMemoryView_FromObject(o)
  assert PyMemoryView_Check(result)

# len() of a memory view
proc viewLen(o: PyObject): int {.def.} =
  let v: MemoryView[Const[uint8]] = o
  if csize_t(len(v)) < 2:
    raise ValueError(&"too short: {len(v)}")
  len(v)

# A method two classes have, one as an iterator: of a value of either, a
# loop over it is Python's own lookup.
type
  Stepper* = ref object of RootObj
    n: cint
  Walker* = ref object of RootObj
    n: cint

proc walk(self: Stepper): PyList {.def.} =
  result = PyList()
  result.add 1

iterator steppers(self: Walker, args: varargs[PyObject]): PyObject {.def.} =
  for a in args:
    yield a

iterator walk(self: Walker, args: varargs[PyObject]): PyObject {.def.} =
  for s in self.steppers(*args):
    for x in s.walk():
      yield x

# a C string compared with an object: as the object Cython makes of it
proc sameName(p: ptr Const[cchar]; value: PyObject): bool =
  p != nil and p == value and value == p

proc namedLike(value: PyObject): bool {.def.} = sameName("abc", value)

# `div` and `mod` of C integers are Nim's: C's, which truncate
proc truncated(a, b: cint): PyTuple {.def.} = (a div b, a mod b)
proc truncated64(a, b: int64): PyTuple {.def.} = (a div b, a mod b)

# A def proc's result, a def property, and arithmetic of an object with a
# literal are objects to Cython: `div` of them is Python's.
type Cell* {.final.} = ref object of RootObj
  y: cint

proc down(self: Cell): cint {.def, property.} = self.y
proc downCall(self: Cell): cint {.def.} = self.y

proc divOfObjects(c: Cell; shape: PyObject): PyTuple {.def.} =
  var height = shape[0]
  height = height * 2 div 3
  (c.down div 16, c.downCall() div 16, height, shape[0] * 2 div 3)

proc newCell(y: cint): Cell {.def.} =
  result = Cell()
  result.y = y

# a C float and an object: C's arithmetic when the object is a float
proc floatPlusObjects(xs: PyList): float {.def.} =
  result = 0.5
  for x in xs:
    result += x
    result -= x * 0.5
    result *= 1.0

# A list and a loop that only fills it are a list comprehension; not where
# the loop reads the list, nor where a caught exception would show the list
# the loop had made so far.
proc squaresTo(n: int): PyList {.def.} =
  result = PyList()
  for i in 0 ..< n:
    result.add i * i

proc pairsTo(n: cint): PyList {.def.} =
  var got = PyList()
  for i in 0 ..< n:
    for j in 0 ..< n:
      if i < j:
        got.add (i, j)
  got

proc withLengths(xs: PyList): PyList {.def.} =
  result = PyList()
  for x in xs:
    result.add len(result)

proc checked(x: PyObject): PyObject {.def.} =
  if x == "x": raise ValueError("bad")
  x

proc untilBad(xs: PyList): PyList {.def.} =
  result = PyList()
  try:
    result = PyList()
    for x in xs:
      result.add checked(x)
  except ValueError:
    discard

proc fromArray(): PyList {.def.} =
  let a: array[3, cint] = [1, 2, 3]
  result = PyList()
  for x in a:
    result.add x

# `mod` of an untyped loop variable over a Python list: Python's `%`
proc modsOf(xs: PyList): PyList {.def.} =
  result = PyList()
  for x in xs:
    result.add x mod 3

# A set filled by a loop is a set comprehension; a list read once, by a
# `sum`, `tuple` or `join` in the statement after, a generator expression.
proc longLengths(names: PyList): PySet {.def.} =
  let got = PySet()
  for name in names:
    if len(name) > 1:
      got.add len(name)
  got

proc joinedUpper(names: PyList): PyStr {.def.} =
  var parts = PyList()
  for name in names:
    parts.add name.upper()
  let s: PyStr = "-".join(parts)
  s

proc tupleAndLen(names: PyList): PyTuple {.def.} =
  var parts = PyList()
  for name in names:
    parts.add name
  (PyTuple(parts), len(parts))

# `incl` and `excl` of a Python set: its `add` and `discard`
proc toggled(s: PySet): PySet {.def.} =
  s.incl 1
  s.excl 2
  s.excl 99
  s

proc shortOnes(names: PyList): PySet {.def.} =
  let got = PySet()
  for name in names:
    if len(name) < 3: got.incl name
  got

# `result` of an `OrNone[PyList]` starts out None, as Nim's nil
proc maybeSquares(n: int): OrNone[PyList] {.def.} =
  if n < 0: return
  result = PyList()
  for i in 0 ..< n: result.add i * i

# A field of the list's name is not the list: `self.names`
type Roster* = ref object of RootObj
  names: PyList

proc newRoster(names: PyList): Roster {.def.} =
  result = Roster()
  result.names = names

proc upperNames(self: Roster): PyTuple {.def.} =
  var names = PyList()
  for name in self.names:
    names.add name.upper()
  PyTuple(names)

# a `let` and then an `if` that adds: `if (x := v) ...`
proc found(keys: PyList; table: PyDict): PyList {.def.} =
  var hits = PyList()
  for key in keys:
    let hit = table.get(key)
    if hit != nil:
      hits.add hit
  hits

# at module level, a comprehension that stays a global
var squaresOfFive = PyList()
for i in 0 ..< 5:
  squaresOfFive.add i * i

# A proc of a class dispatches statically, as Nim's do: a Python subclass's
# method of that name is Python's to call, not Nim's.
type Greeter* = ref object of RootObj
  name: PyStr

proc newGreeter(name: PyStr): Greeter {.def.} =
  result = Greeter()
  result.name = name

proc greeting(self: Greeter): PyStr {.def.} = "hello"
proc greetTwice(self: Greeter): PyStr {.def.} =
  self.greeting() & ", " & self.greeting()

# A property's getter dispatches statically too; its setter is Python's.
type Gauge* = ref object of RootObj
  raw: cint

proc level(self: Gauge): cint {.def, property.} = self.raw
proc `level=`(self: Gauge; v: cint) {.def.} = self.raw = v

proc newGauge(): Gauge {.def.} = Gauge()

proc bumped(g: Gauge): cint {.def.} =
  g.level = g.level + 5
  g.level

# `C.__new__(C, args)`: the type's tp_new with those arguments, which
# `__cinit__` takes, and no `__init__`.
type Sized* = ref object of RootObj
  size: cint
  inited: bool

proc `=cinit`(self: Sized; size: cint = 0) =
  self.size = size

proc `=init`(self: Sized; size: cint = 0) =
  self.inited = true

proc sizedRaw(n: cint): Sized {.def.} = Sized.`=new`(Sized, n)
proc sizedSize(s: Sized): cint {.def.} = s.size
proc sizedInited(s: Sized): bool {.def.} = s.inited

# A base's `__cinit__(*args, **kwargs)` takes whatever its subclasses' do.
type Base3* = ref object of RootObj
  nargs: int
  keys: PyObject

proc `=cinit`(self: Base3; args: varargs[PyObject]; kwargs: PyKwargs) =
  self.nargs = len(args)
  self.keys = sorted(kwargs)

type Sub3* = ref object of Base3
  w: cint

proc `=cinit`(self: Sub3; w: cint = 0; name: PyObject = nil) =
  self.w = w

type Quiet3* = ref object of RootObj
  made: bool

proc `=cinit`(self: Quiet3; args: varargs[PyObject]; kwargs: PyKwargs) =
  self.made = true

type QuietSub3* = ref object of Quiet3

proc `=cinit`(self: QuietSub3; w: cint = 0) = discard

proc base3Seen(b: Base3): PyObject {.def.} = (b.nargs, b.keys)
proc quiet3Made(q: Quiet3): bool {.def.} = q.made

# A field of a field, read through without a reference of its own.
type Inner4* = ref object of RootObj
  count*: cint
  label*: PyObject

type Outer4* = ref object of RootObj
  inner*: OrNone[Inner4]

proc `=init`(self: Outer4) {.def.} =
  self.inner = nil

proc innerCount(o: Outer4): cint {.def.} =
  if o.inner == nil or o.inner.label == nil:
    return -1
  return o.inner.count

# Truth of a str, list, tuple or dict: whether it's empty.
proc strOr(s: PyStr): PyStr {.def.} = s or "empty"
proc listTrue(l: PyList): bool {.def.} = bool(l)
proc tupleTrue(t: PyTuple): bool {.def.} = bool(t)
proc dictTrue(d: PyDict): bool {.def.} = bool(d)

proc newInner4(count: cint; label: PyObject = nil): Inner4 {.def.} =
  result = Inner4()
  result.count = count
  result.label = label
proc setInner4(o: Outer4; i: Inner4) {.def.} =
  o.inner = i
proc innerOf(o: Outer4): PyObject {.def.} = o.inner

# A C string `or` an object: as in Cython, whether it is NULL decides, and
# NULL is never made a string; two C strings `or`ed stay one in C.
proc nameOr(p: cstring): PyObject = p or PyBytes("none")
proc firstC(a, b: cstring): cstring = a or b
proc namesOr(): PyTuple {.def.} =
  (nameOr(nil), nameOr(""), nameOr("abc"), firstC(nil, "b"), firstC("a", "b"))

# A tuple's items read for the last time are moved out of it, each one.
proc pairSwap(o: PyObject): (PyObject, PyObject) {.def.} =
  let (a, b) = o
  (b, a)

proc firstTwice(x: (PyObject, PyObject)): PyObject {.def.} =
  var t = x
  let a = t[0]
  let b = t[0]
  for i in 0 ..< 2:
    discard t[1]
  discard a
  b

# `getCurrentExceptionMsg()`: the message of the exception being handled
# (of the inner `except` while it runs, the outer's after it; "" of none).
proc caughtMsg*(k: int): string {.def.} =
  try:
    if k == 0: raise newException(ValueError, "zero")
    if k == 1: raise newException(OSError, "one")
    "none" & getCurrentExceptionMsg()
  except ValueError, OSError:
    "caught " & getCurrentExceptionMsg()

proc nestedMsg*(): string {.def.} =
  try:
    raise newException(ValueError, "outer")
  except ValueError:
    var inner = ""
    try:
      raise newException(IOError, "inner")
    except IOError:
      inner = getCurrentExceptionMsg()
    inner & "/" & getCurrentExceptionMsg()

# `getStackTrace()`: Nim's, compiled without its stack traces.
proc traced*(): string {.def.} = getStackTrace()
