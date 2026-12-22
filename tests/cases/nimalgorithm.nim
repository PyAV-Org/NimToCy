## `std/algorithm`, compiled from its Nim: what each proc gives is what
## native Nim gives (see nimalgorithm_check.py).

import std/[algorithm, sequtils, strutils, sugar]

proc basics*(a: seq[int], s: seq[string]): seq[string] {.def.} =
  result.add $a.sorted & $a.sorted(Descending) & $s.sorted & $s.sorted(SortOrder.Descending)
  result.add $a.sorted(proc (x, y: int): int = cmp(y, x)) & $s.sorted((x, y) => cmp(x.len, y.len))
  result.add $a.sorted(cmp[int], Descending) & $s.sorted(cmp, Descending)
  block:
    var b = a
    b.sort()
    var t = s
    t.sort(Descending)
    result.add $b & $t
  block:
    var b = a
    b.sort((x, y) => cmp(y, x))
    result.add $b
  result.add $a.sortedByIt(-it) & $s.sortedByIt(it.len) & $s.sortedByIt((it.len, it))
  result.add $a.isSorted & $a.sorted.isSorted & $a.isSorted(Descending) & $s.isSorted
  result.add $a.isSorted(proc (x, y: int): int = cmp(y, x)) & $a.sorted.isSorted(cmp[int], Ascending)
  block:
    var b = a
    b.reverse()
    var c = a
    c.reverse(1, 2)
    result.add $b & $c
  result.add $a.reversed & $s.reversed & $a.reversed(1, 3)
  block:
    var b = a
    b.fill(7)
    var c = a
    c.fill(1, 2, 9)
    result.add $b & $c
  result.add $a.sorted.binarySearch(3) & $a.sorted.binarySearch(42) & $s.sorted.binarySearch("bb")
  result.add $a.sorted.binarySearch(3, cmp[int]) & $s.sorted.binarySearch(2, (x: string, k: int) => cmp(x.len, k))
  result.add $a.sorted.lowerBound(2) & $a.sorted.upperBound(2) & $s.sorted.lowerBound("b")
  result.add $a.sorted.lowerBound(2, cmp[int]) & $a.sorted.upperBound(2, (x, y: int) => cmp(x, y))
  block:
    var b = a
    let r = b.rotateLeft(1)
    var c = a
    discard c.rotateLeft(1 .. 2, 1)
    result.add $b & $r & $c
  result.add $a.rotatedLeft(1) & $a.rotatedLeft(-1) & $s.rotatedLeft(2) & $a.rotatedLeft(0 .. 2, 1)
  block:
    var b = a.sorted
    let r = b.nextPermutation()
    var c = b
    let q = c.prevPermutation()
    result.add $b & $r & $c & $q
  result.add $product(@[@[1, 2], @[3, 4]]) & $product(@[s, s]).len
  block:
    var r: seq[int]
    r.merge(@[1, 3, 5], @[2, 4])
    result.add $r
  block:
    var r: seq[int]
    r.merge(@[5, 3, 1], @[4, 2], (x, y: int) => cmp(y, x))
    result.add $r
  result.add $(1 * Descending) & $(-1 * Ascending) & $SortOrder.Ascending
  result.add $zip(a, s).sorted & $zip(s, a).sorted(Descending)

type Item = object
  name: string
  rank: int

proc harder*(a: seq[int], s: seq[string], k: int): seq[string] {.def.} =
  # (a comparator that captures; objects; seqs of seqs)
  result.add $a.sorted((x, y) => cmp(abs(x - k), abs(y - k))) & $a.sortedByIt(abs(it - k))
  var items: seq[Item]
  for i, n in s: items.add Item(name: n, rank: a[i])
  items.sort((x, y) => cmp(x.rank, y.rank), Descending)
  result.add $items.mapIt(it.name) & $items.sortedByIt(it.name).mapIt(it.rank)
  result.add $items.isSorted((x, y) => cmp(x.rank, y.rank), Descending) & $items.reversed.mapIt(it.rank)
  var nested = @[@[3, 1], @[2], @[3, 0, 4]]
  nested.sort((x, y) => cmp(x.len, y.len))
  result.add $nested & $nested.reversed & $nested.rotatedLeft(1) & $nested.sortedByIt(it[0])
  var perms: seq[string]
  var p = @[1, 2, 3]
  while true:
    perms.add $p
    if not p.nextPermutation(): break
  result.add perms.join("") & $perms.len
  let srt = a.sorted
  result.add $srt.lowerBound(k) & $srt.upperBound(k) & $srt.binarySearch(k) & $srt.lowerBound(99) & $srt.upperBound(0)
  var t = s
  t.sort(cmp, Descending)
  var e: seq[int] = @[]
  e.sort()
  e.reverse()
  result.add $t & $t.sorted(cmp) & $e & $e.sorted.isSorted & $e.reversed & $e.binarySearch(1)
