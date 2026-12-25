## Declarations that the translator rejected, as Cython had no way to
## write them, and nimext compiles from Nim's typed tree, as Nim has them:
## templates and macros, converters, generic object types, types and
## compile-time procs declared in a proc, `import ... except`, pragma
## blocks, sets of an enum with holes, and loops that change an array's
## items or walk an array of arrays.

import std/macros
import std/strutils except toUpper

template twice(x: untyped): untyped = x * 2
template swapped(a, b: untyped) =
  let t = a
  a = b
  b = t

macro tripled(x: untyped): untyped = newCall(ident"*", x, newLit(3))

converter toCint(b: bool): cint = (if b: 1 else: 0)

type Pair[T] = object
  first, second: T

template sameLen(): bool = a.len == b.len
  ## (`a` and `b` are the caller's: no name of nimext's own is `b`)

proc lensMatch*(a, b: PyList): bool {.def.} = sameLen()

proc expanded*(a, b: cint): PyTuple {.def.} =
  var x = a
  var y = b
  swapped(x, y)
  (twice(a), tripled(b), x, y)

proc converted*(flag: bool): cint {.def.} =
  let n: cint = flag
  n + 10

proc paired*(a: cint; f: float): PyTuple {.def.} =
  var p = Pair[cint](first: a, second: a + 1)
  var q = Pair[float](first: f)
  q.second = q.first * 2
  p.second += 1
  (p.first + p.second, q.second)

proc local*(a: cint): cint {.def.} =
  type Point = object
    x, y: cint
  proc sq(x: cint): cint {.compileTime.} = x * x
  const k = sq(3)
  var p = Point(x: a, y: 2)
  p.x + p.y + k

proc upper*(s: PyStr): PyStr {.def.} = toUpperAscii(s)

proc pragmas*(a: cint): cint {.def.} =
  {.push overflowChecks: off.}
  result = a + 1
  {.pop.}
  {.cast(gcsafe).}:
    result += 1

type Level* = enum low = 1, mid = 4, high = 9

proc levels*(): PyList {.def.} =
  var s: set[Level] = {low}
  s.incl high
  result = PyList()
  result.add mid in s
  result.add high in s
  result.add card(s)
  s.excl low
  result.add s == {high}
  result.add $s

proc bumped*(a: cint): PyList {.def.} =
  var xs = [cint 1, 2, 3]
  for x in xs.mitems: x += a
  for i, x in xs.mpairs: x += cint(i * 10)
  result = PyList()
  for i, x in xs: result.add x

proc grid*(a: cint): PyList {.def.} =
  var g: array[2, array[3, cint]]
  g[1][2] = a
  g[0][1] = 7
  result = PyList()
  for row in g: result.add row[1] + row[2]
  for i, row in g: result.add row[2] * cint(i + 1)
  for row in g.mitems: row[0] = 1
  for i, row in g.mpairs: row[0] += cint(i)
  result.add g[0][0]
  result.add g[1][0]

iterator rows*(a: cint): cint {.def.} =
  ## (in a generator, whose frame holds the loop's pointer to a row)
  var g: array[2, array[2, cint]]
  g[1][1] = a
  for row in g: yield row[1]
  for row in g.mitems:
    row[0] = 3
    yield row[0]

type Box* = ref object of RootObj
  ## (a C string in an array, which Python reads as its str)
  name* {.readonly.}: array[8, char]

proc newBox*(): Box {.def.} =
  result = Box()
  result.name[0] = 'b'
  result.name[1] = 'x'
