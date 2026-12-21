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
