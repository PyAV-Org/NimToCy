## Nim's `delete`, `insert` and `del` of a seq, and std/algorithm's procs
## of C values and strings that compare them as `system.cmp` does, in C:
## `sort` step for step as Nim's merge sort

import std/algorithm
import std/sequtils

proc ints*(): seq[int] {.def.} =
  var p = @[3, 1, 2, 9]
  p.delete(0)
  p.insert(5, 0)
  p.insert(7, p.len)
  p.del(1)
  p

proc strs*(): seq[string] {.def.} =
  var p = @["a", "b", "c", "d"]
  p.delete(1)
  var x = "x"
  p.insert(x, 1)
  x.add "!"
  p.insert("y" & x)
  p.del(0)
  p

proc deleted*(i: int): seq[int] {.def.} =
  result = @[1, 2]
  result.delete(i)

proc inserted*(i: int): seq[int] {.def.} =
  result = @[1]
  result.insert(0, i)

proc sortedInts*(xs: seq[int]; down: bool): seq[int] {.def.} =
  result = xs
  result.sort(if down: Descending else: Ascending)

proc sortedStrs*(xs: seq[string]): seq[string] {.def.} = xs.sorted

proc nanSorted*(): seq[float] {.def.} =
  var q = @[3.0, NaN, 1.0, NaN, 0.5, 9.0, 2.0, -3.0, 8.0, 1.0, NaN, 4.0, 7.0, 6.0, 5.0,
            2.5, 0.0, 11.0, 10.0, 12.0]
  q.sort(Descending)
  q

proc found*(xs: seq[int]; k: int): (int, int, int, bool) {.def.} =
  (xs.binarySearch(k), xs.lowerBound(k), xs.upperBound(k), xs.isSorted)

proc foundStr*(xs: seq[string]; k: string): int {.def.} = xs.binarySearch(k)

proc rev*(xs: seq[string]): seq[string] {.def.} =
  result = xs.reversed
  result.reverse(0, 1)

proc revArr*(): int {.def.} =
  var a = [1, 2, 3, 4]
  a.reverse()
  a.sort(Descending)
  a[0] * 1000 + a[3] + int(a.isSorted(Descending))

proc chars*(s: string): string {.def.} =
  result = s
  result.sort()

# std/sequtils' `zip` and `unzip`, of C values (there is no builtin `zip`)
proc zipped*(a: seq[int]; b: seq[float]): seq[(int, float)] {.def.} = zip(a, b)

proc dotted*(a, b: seq[int]): int {.def.} =
  for x, y in zip(a, b).items: result += x * y

proc unzipped*(a: seq[int]; b: seq[float]): (seq[int], seq[float]) {.def.} =
  let z = zip(a, b)
  if (2, 1.5) notin z or z != zip(a, b): return
  z.unzip

# `sort` and `sorted` by a `cmp` given: a proc of the module's, a lambda,
# a closure; of items of any type, in the order Nim's merge sort leaves
# them. A `cmp` that raises ends the sort, each item still the seq's.
type Person = object
  name: string
  age: int
proc byCount(a, b: (char, int)): int = cmp(a[1], b[1])
proc byLength(a, b: string): int = cmp(a.len, b.len)
proc byAge(a, b: Person): int = cmp(a.age, b.age)
proc byName(a, b: Person): int = cmp(a.name, b.name)
proc downward(a, b: int): int = cmp(b, a)
proc sortedBy*(n: int): seq[string] {.def.} =
  var s: seq[(char, int)]
  for i in 0 ..< n: s.add (chr(97 + i), i * 7 mod 5)
  s.sort(byCount, SortOrder.Descending)
  for x in s: result.add $x[0] & $x[1]
  var w = @["ccc", "a", "bb", "dddd", "e", "ff"]
  w.sort(byLength)
  result.add w
  result.add sorted(w, byLength, SortOrder.Descending)
  var ps = @[Person(name: "z", age: 3), Person(name: "b", age: 1), Person(name: "m", age: 3), Person(name: "a", age: 2)]
  ps.sort(byAge)
  for p in ps: result.add p.name
  for p in sorted(ps, byName): result.add p.name & $p.age
  var xs = [5, 1, 4]
  xs.sort(downward)
  result.add $xs
  w.sort(proc (a, b: string): int = cmp(b, a))
  result.add w
  let pivot = n
  var ys = @[1, 12, 9, 7, 30]
  ys.sort(proc (a, b: int): int = cmp(abs(a - pivot), abs(b - pivot)))
  result.add $ys
  result.add $sorted(ps, proc (a, b: Person): int = cmp(b.name, a.name), SortOrder.Descending).len

proc noOrder(a, b: string): int =
  if a == "boom" or b == "boom": raise newException(ValueError, "no order")
  cmp(a, b)

proc raising*(xs: seq[string]): seq[string] {.def.} =
  var ys = xs
  try: ys.sort(noOrder)
  except ValueError: ys.add "raised"
  ys
