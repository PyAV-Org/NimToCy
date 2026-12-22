## `std/sequtils`, compiled from its Nim: what each proc gives is what
## native Nim gives (see nimsequtils_check.py).

import std/[sequtils, sugar]

proc basics*(a: seq[int], s: seq[string]): seq[string] {.def.} =
  result.add $concat(a, @[9, 8], a)
  result.add $a.count(2)
  result.add $a.cycle(2)
  result.add $repeat(7, 3) & $repeat("x", 2)
  result.add $a.deduplicate() & $a.deduplicate(isSorted = true)
  result.add $a.minIndex & $a.maxIndex & $a.minmax
  result.add $zip(a, @["x", "y", "z"])
  result.add $unzip(@[(1, "a"), (2, "b")])
  result.add $a.distribute(2) & $a.distribute(3, false)
  result.add $a.map(proc (x: int): string = $x & "!")
  result.add $a.map(x => x * 2)
  block:
    var b = a
    b.apply(proc (x: var int) = x += 1)
    result.add $b
  block:
    var b = a
    b.apply(proc (x: int): int = x * 3)
    result.add $b
  result.add $a.filter(proc (x: int): bool = x mod 2 == 0)
  block:
    var b = a
    b.keepIf(proc (x: int): bool = x != 2)
    result.add $b
  block:
    var b = a
    b.delete(1 .. 2)
    result.add $b
  block:
    var b = a
    b.insert(@[50, 60], 1)
    result.add $b
  result.add $a.all(proc (x: int): bool = x > 0) & $a.any(proc (x: int): bool = x > 3)
  result.add $a.allIt(it > 0) & $a.anyIt(it > 3)
  result.add $toSeq(1 .. 4) & $toSeq(a.items) & $toSeq("ab")
  result.add $toSeq(countup(0, 6, 2))
  result.add $a.foldl(a + b) & $a.foldl(a & $b, "s") & $a.foldr(a - b)
  result.add $a.mapIt(it * it) & $a.mapIt($it)
  result.add $a.filterIt(it != 2) & $a.countIt(it > 1)
  block:
    var b = a
    b.keepItIf(it < 3)
    result.add $b
  block:
    var b = a
    b.applyIt(it * 10)
    result.add $b
  result.add $newSeqWith(3, 5) & $newSeqWith(2, newSeq[int](2))
  result.add $a.findIt(it == 2)
  block:
    var b = a
    b.addUnique(2)
    b.addUnique(77)
    result.add $b
  result.add $mapLiterals([1, 2, 3], float)
  result.add $min(a) & $max(a) & $min(@["b", "a"]) & $max(@[1.5, 0.5])
  result.add $s.map(proc (x: string): int = x.len) & $s.filterIt(it.len > 1) & $s.deduplicate & $concat(s, s).count("bb")
  result.add $s.mapIt(it & it) & $s.foldl(a & b) & $zip(s, a) & $s.cycle(2) & $s.anyIt(it == "a")
  result.add $zip(a, a).mapIt(it[0] + it[1]) & $zip(a, s).filterIt(it[0] > 1)

proc harder*(a: seq[int], s: seq[string], k: int): seq[string] {.def.} =
  var r: seq[int]
  for x in filter(a, proc (x: int): bool = x > 1): r.add x
  result.add $r
  # (closures that capture)
  result.add $a.map(x => x + k) & $a.filter(x => x != k) & $a.all(x => x < k) & $a.any(x => x == k)
  var b = a
  b.keepIf(x => x mod k != 0)
  b.apply(x => x * k)
  result.add $b & $a.mapIt(it + k) & $a.filterIt(it > k) & $a.foldl(a + b * k, 0)
  # (seqs of seqs, of tuples, of strings)
  let nested = @[@[1, 2], @[3], @[]]
  result.add $concat(nested) & $nested.mapIt(it.len) & $nested.filterIt(it.len > 0) & $nested.deduplicate
  let pairs = zip(a, s)
  result.add $pairs & $pairs.mapIt(it[1] & $it[0]) & $unzip(pairs)[1] & $pairs.count((2, "bb"))
  result.add $s.map(x => x.len) & $s.filter(x => x.len == 1) & $s.distribute(2) & $toSeq(s.items)
  var t = s
  t.insert(@["new"], 1)
  t.delete(0 .. 0)
  t.addUnique("new")
  t.addUnique("zz")
  result.add $t & $t.minIndex & $t.maxIndex & $t.minmax & $t.cycle(2).len & $repeat(s, 2)
  var ps: seq[string]
  for it in s.pairs: ps.add it[1] & $it[0]
  result.add $toSeq(a.pairs) & $toSeq(s.pairs) & $ps
  result.add $toSeq(0 ..< k) & $toSeq(countdown(k, 1)) & $newSeqWith(k, "q")
  result.add $a.foldr(a - b) & $s.foldl(a & "-" & b) & $a.allIt(it in 1 .. 3) & $s.anyIt(it.len > k)
  let empty: seq[int] = @[]
  result.add $empty.map(x => x) & $empty.deduplicate & $concat(empty, empty) & $empty.allIt(it > 0) & $empty.distribute(2)
