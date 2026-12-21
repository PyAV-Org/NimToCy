## Procs of C's numbers, called from Python.

import std/math

proc square(x: cint): cint {.raises: [].} = x * x

proc sumSquares*(n: cint): int64 {.def.} =
  var i: cint = 0
  while i < n:
    result += int64(square(i))
    i += 1

proc clampByte*(x: cint): uint8 {.def.} =
  if x < 0:
    return 0
  elif x > 255:
    return 255
  return uint8(x)

proc mean*(a, b: float): float {.def.} = (a + b) / 2.0

proc both*(a, b: bool): bool {.def.} = a and b

# a `bool` is 0 or 1 where an integer is wanted: of any width
proc counted*(a, b: bool): int64 {.def.} =
  var n: int64 = a
  n += b
  result = n

proc scaled*(x: int64; k: cint = 3): int64 {.def.} = x * k

proc nothing*(x: cint) {.def.} = discard x

# Widening needs no conversion: a number to a type that holds all of it
proc widened*(a: int32; u: uint8; w: uint32; h: int16): PyTuple {.def.} =
  let big: int = a          # (Nim's own)
  let unsigned: int = u     # an unsigned integer to a wider signed one
  let wide: int64 = w
  let half: float = a       # a 32-bit integer to a float, exactly
  let small: float32 = h
  (big + unsigned + wide, half * 0.5, small, a * 0.5 + u)

# a float that Python makes of C numbers: as nimext computes it, a C double
proc timeOf*(pts: int64; num, den: cint): PyFloat {.def.} =
  PyFloat(pts) * num / den

proc floatMix*(a: cint; b: cdouble; c: int64): PyFloat {.def.} =
  PyFloat(a) + b - c

# Nim's integer types keep their width: a narrow one's arithmetic wraps (C
# does it in `int`), a literal is of its own type, and `high(int)` is all
# of an `int`
proc addI8*(a, b: int8): int8 {.def.} = a + b
proc mulU8*(a, b: uint8): uint8 {.def.} = a * b
proc wideU16*(a, b: uint16): int {.def.} = int(a * b)
proc notU8*(a: uint8): int {.def.} = int(not a)
proc negI8*(a: int8): int {.def.} = int(-a)
proc shlI16*(a: int16): int {.def.} = int(a shl 8)
proc bigShift*(n: int): int {.def.} = 1 shl n
proc bigShift64*(n: int): int64 {.def.} = 1'i64 shl n
proc allOnes*(): uint64 {.def.} = 0xFFFFFFFFFFFFFFFF'u64
proc intLimits*(): PyTuple {.def.} = (high(int), low(int))
proc fmodOf*(a, b: float): float {.def.} = a mod b

# Nim's variables start zeroed, each time: a struct, an array, a struct
# result; and an object's is None, a string's "", a seq's and a list's empty
type Pair = object
  a: int
  b: float

proc zeroStruct(): Pair =
  result.a = 3

proc zeroes*(): PyList {.def.} =
  result = PyList()
  for i in 0 ..< 3:
    var p: Pair
    var arr: array[3, int32]
    p.a += i
    arr[1] += int32(i)
    result.add (p.a, p.b, arr[0], arr[1], arr[2])
  let r = zeroStruct()
  result.add (r.a, r.b)

# `cpuEndian`: the C compiler's own build host decides, not nimext's
let isBig: bool = cpuEndian == bigEndian
proc isBigEndian*(): bool {.def.} = isBig

proc emptyStarts*(c: bool): PyTuple {.def.} =
  var o: PyObject
  var s: string
  var xs: seq[PyObject]
  var l: PyList
  if c:
    o = "set"
    s = "set"
  s &= "!"
  xs.add 1
  l.add 2
  (o, s, xs, l)

# Nim's `/` of C numbers: C's, of floats, which gives `inf` or `nan` where
# Python's raises ZeroDivisionError
proc divided*(a, b: float; i, j: int): (float, float, float) {.def.} =
  var x = a
  x /= b
  (a / b, i / j, x)

# std/math's procs of floats: C's (`<math.h>`), `float`'s of a `float32`
proc mathed*(x: float; y: float32): (float, float, float32, float, float32) {.def.} =
  (sqrt(x) + ln(x) + pow(x, 2.0), arctan2(x, 1.0) + hypot(x, x),
   sqrt(y) * sin(y), round(-x) + round(x, 1), round(y, 1))

# `round` as Nim's: half away from 0, a float (Python's: half to even, an
# int); with places, of `x * 10^p`, which makes 2.675 2.68
proc rounded*(x: float): (float, float) {.def.} = (round(x), round(x, 2))

# a `char` from `chr`, an int to Python, 0 .. 255 as Nim's; in a string,
# a byte (to Python, a str of its UTF-8, a byte past it "surrogateescape"'s)
proc chars*(n: int; c: char): (char, bool, string) {.def.} =
  var s = $chr(n) & c
  s.add chr(n + 1)
  s &= 'z'
  (chr(n), chr(n) == 'A', s & c)

# Nim's `char` is unsigned: Python's int of 0 .. 255 each way, in a seq, a
# field and a default (a constant one, not one Python makes once); compared
# as Nim compares it
type Glyph* = ref object of RootObj
  c* {.public.}: char
proc glyph*(n: int): Glyph {.def.} =
  result = Glyph()
  result.c = chr(n)
proc charOrd*(c: char = chr(250)): int {.def.} = ord(c)
proc charSeq*(): seq[char] {.def.} = @['a', '\xC8']
proc highChar*(c: char): bool {.def.} = c > 'z'
