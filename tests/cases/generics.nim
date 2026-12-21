## Generic procs of C values: Nim makes an instance of one for each list
## of type arguments it is called with, inferred or explicit, and nimext
## writes each instance the module uses as a C function of its own.

import std/[math, sequtils, algorithm]

type
  Pt = object
    x, y: int32
  Color = enum red, green, blue

# PyAV's rows of packed pixels, of 8-, 16- and 32-bit samples: one proc.
proc packedRow[T: uint8 | uint16 | uint32](p {.noalias.}, a {.noalias.},
    b {.noalias.}, c {.noalias.}, d {.noalias.}: ptr T; n, width: cint;
    unpack: bool) {.nogil, raises: [].} =
  if n == 3:
    if unpack:
      for x in 0 ..< width: a[x] = p[3 * x]; b[x] = p[3 * x + 1]; c[x] = p[3 * x + 2]
    else:
      for x in 0 ..< width: p[3 * x] = a[x]; p[3 * x + 1] = b[x]; p[3 * x + 2] = c[x]
  elif unpack:
    for x in 0 ..< width: a[x] = p[4 * x]; b[x] = p[4 * x + 1]; c[x] = p[4 * x + 2]; d[x] = p[4 * x + 3]
  else:
    for x in 0 ..< width: p[4 * x] = a[x]; p[4 * x + 1] = b[x]; p[4 * x + 2] = c[x]; p[4 * x + 3] = d[x]

proc unpacked[T: uint8 | uint16 | uint32](xs: seq[int]; n: cint; explicit: bool): seq[int] =
  ## `xs`, packed `n` to a pixel, as `n` planes, one after another.
  let width = cint(xs.len div n)
  var p = newSeq[T](xs.len)
  for i, x in xs: p[i] = T(x)
  var a, b, c, d = newSeq[T](max(width, 1))
  if width > 0:
    if explicit:
      packedRow[T](addr p[0], addr a[0], addr b[0], addr c[0], addr d[0], n, width, true)
    else:
      packedRow(addr p[0], addr a[0], addr b[0], addr c[0], addr d[0], n, width, true)
  for i in 0 ..< width: result.add int(a[i])
  for i in 0 ..< width: result.add int(b[i])
  for i in 0 ..< width: result.add int(c[i])
  if n == 4:
    for i in 0 ..< width: result.add int(d[i])
  # (and packed again)
  var q = newSeq[T](xs.len)
  if width > 0:
    packedRow(addr q[0], addr a[0], addr b[0], addr c[0], addr d[0], n, width, false)
  for i in 0 ..< q.len:
    if q[i] != p[i]: return @[-1]

proc unpack*(xs: seq[int]; n, bits: int): seq[int] {.def.} =
  case bits
  of 8: unpacked[uint8](xs, cint(n), false)
  of 16: unpacked[uint16](xs, cint(n), true)
  else: unpacked[uint32](xs, cint(n), false)

# Constraints, and none.
proc twice[T](x: T): T = x + x
proc halfOf[T: SomeInteger](x: T): T = x div 2
proc halfOf[T: SomeFloat](x: T): T = x / 2
proc larger[A, B](a: A; b: B): float = max(float(a), float(b))
proc pick[T](c: bool; a, b: T): T = (if c: a else: b)

proc basics*(): PyList {.def.} =
  result = PyList()
  result.add twice(21)
  result.add twice(1.25)
  result.add int(twice(200'u8))   # (wraps, as Nim's uint8 does)
  result.add twice[int16](-7)
  result.add halfOf(9)
  result.add halfOf(9.0)
  result.add halfOf(int8(-9))
  result.add larger(3, 2.5)
  result.add larger(1.5'f32, 2'u16)
  result.add int(pick(false, 'a', 'b'))
  result.add pick(true, true, false)
  result.add ord(pick(false, red, blue))

# Pointers, arrays and openArrays of `T`; `var T`; `sizeof(T)`.
proc sumPtr[T](p: ptr UncheckedArray[T]; n: int): T =
  for i in 0 ..< n: result += p[i]

proc first[T](p: ptr T): T = p[]

proc arraySum[N, T](a: array[N, T]): T =
  for x in a: result += x

proc oaSum[T](xs: openArray[T]): T =
  for x in xs: result += x

proc scale[T](xs: var openArray[T]; k: T) =
  for x in xs.mitems: x *= k

proc bump[T](x: var T; by: T) = x += by

proc swapped[T](a, b: var T) =
  let t = a
  a = b
  b = t

proc width[T](x: T): int = sizeof(T)

proc kind[T](x: T): int =
  when T is uint8: 1
  elif T is SomeFloat: 2
  else: 3

proc places*(): PyList {.def.} =
  result = PyList()
  var a = [1'u16, 2, 300]
  result.add int(sumPtr(cast[ptr UncheckedArray[uint16]](addr a[0]), 3))
  var f = [0.5, 0.25]
  result.add sumPtr(cast[ptr UncheckedArray[float]](addr f[0]), 2)
  result.add int(first(addr a[2]))
  result.add arraySum([1, 2, 3, 4])
  result.add arraySum([1.5'f32, 2.5])
  var s = @[1, 2, 3]
  result.add oaSum(s)
  result.add oaSum([0.5, 1.0])
  result.add oaSum(s.toOpenArray(1, 2))
  scale(s, 10)
  scale(a, 2'u16)
  result.add s.toPy
  result.add int(a[2])
  var x = 5'i8
  bump(x, 3)
  result.add int(x)
  var p = Pt(x: 1, y: 2)
  var q = Pt(x: 3, y: 4)
  swapped(p, q)
  result.add int(p.x * 10 + q.x)
  result.add width(1'u8) * 1000 + width(1'u16) * 100 + width(1.0) * 10 + width(p)
  result.add kind(1'u8) * 100 + kind(1.0'f32) * 10 + kind(1)

# Objects, tuples and enums as type arguments; generic procs that call
# generic procs, and themselves.
proc both[T](x: T): (T, T) = (x, x)
proc firstOf[T](t: (T, T)): T = t[0]
proc echoed[T](x: T): T = firstOf(both(x))
proc fact[T](n: T): T = (if n <= 1: T(1) else: n * fact(n - 1))
proc nth[T: enum](x: T): int = ord(x) + 1

proc composed*(): PyList {.def.} =
  result = PyList()
  let p = echoed(Pt(x: 7, y: 8))
  result.add int(p.y)
  let t = echoed((1, 2.5))
  result.add t[1]
  result.add ord(echoed(green))
  result.add fact(10)
  result.add int(fact(5'u8))
  result.add fact(5.0)
  result.add nth(blue)

# A generic proc that raises: its instances do as well.
proc checked[T](x: T): T =
  if x < T(0): raise newException(ValueError, "negative: " & $x)
  x

proc checkedSum*(a: int; b: float): float {.def.} = float(checked(a)) + checked(b)

# From a nested proc, and from the module's start.
let started = twice(4) + int(halfOf(5'u32))

proc nested*(k: int): int {.def.} =
  proc inner(x: int): int = twice(x) + k
  inner(10) + started

# Generic procs of Nim's library, compiled from its own Nim as the
# module's instances: of a seq, an array, an openArray of C values.
proc libSeq*(): seq[int] {.def.} =
  let s = @[3, 9, 1, 9]
  @[sum(s), prod(s), max(s), min(s), s.find(9), s.find(7), s.count(9),
    cumsummed(s)[2], s.reversed[0], s.deduplicate.len]

proc libArray*(): seq[float] {.def.} =
  let a = [1.5, 2.5, 0.5]
  @[sum(a), max(a), min(a), float(a.find(2.5)), max(a.toOpenArray(1, 2))]
