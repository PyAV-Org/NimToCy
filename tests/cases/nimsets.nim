## `std/sets`, compiled from its Nim: a `HashSet` and an `OrderedSet` of
## Nim's own, no set of Python's. What each proc gives, and the order a
## set is read in, is what native Nim gives (see nimsets_check.py).

import std/[sets, hashes, strutils, sequtils, algorithm]
type
  P = object
    x, y: int
  W = object
    seen: HashSet[string]
    order: OrderedSet[int]

proc basics*(x: int, s: string): seq[string] {.def.} =
  block:
    let row = (var h = initHashSet[int](); h.incl 3; h.incl 1; h.incl 3; h.incl x; $h.len & " " & $h.card & " " & $(3 in h) & " " & $(4 in h) & " " & $h.contains(x) & " " & $h)
    result.add row
  block:
    let row = (var h = toHashSet(["b", "a", "c", s]); h.incl "a"; $h.len & " " & $("a" in h) & " " & $(s in h) & " " & $("z" notin h) & " " & $h)
    result.add row
  block:
    let row = (var h = toHashSet(@[1, 2, 3, 4, 5]); h.excl 2; h.excl 9; h.excl toHashSet([4, 5]); $h & " " & $h.len)
    result.add row
  block:
    let row = (var h = initHashSet[string](); $h.containsOrIncl(s) & " " & $h.containsOrIncl(s) & " " & $h.missingOrExcl(s) & " " & $h.missingOrExcl(s) & " " & $h.len)
    result.add row
  block:
    let row = (var h = toHashSet([1, 2]); h.incl toHashSet([2, 3, 4]); h.incl toOrderedSet([7, 8]); $h.len & " " & $h)
    result.add row
  block:
    let row = (var h = toHashSet([x]); let v = h.pop; $v & " " & $h.len)
    result.add row
  block:
    let row = (var h = toHashSet(["a", "b"]); h.clear; h.incl s; $h & " " & $h.len)
    result.add row
  block:
    let row = (let a = toHashSet([1, 2, 3, 4]); let b = toHashSet([3, 4, 5]); $(a + b).len & " " & $(a * b) & " " & $(a - b) & " " & $(a -+- b) & " " & $union(a, b).len & " " & $intersection(a, b).len & " " & $difference(a, b).len & " " & $symmetricDifference(a, b).len)
    result.add row
  block:
    let row = (let a = toHashSet([1, 2]); let b = toHashSet([1, 2, 3]); $(a < b) & " " & $(a <= b) & " " & $(b < a) & " " & $(a <= a) & " " & $(a < a) & " " & $(a == b) & " " & $(a == toHashSet([2, 1])) & " " & $disjoint(a, b) & " " & $disjoint(a, toHashSet([7])))
    result.add row
  block:
    let row = (let a = toHashSet([1, 2, 3]); let m = a.map(proc (v: int): string = $(v * x)); $m.len & " " & $(($x) in m) & " " & $(m == toHashSet([$x, $(2 * x), $(3 * x)])))
    result.add row
  block:
    let row = (var t = 0; var n = 0; for v in toHashSet([5, 6, 7, x]): (t += v; inc n); $t & " " & $n)
    result.add row
  block:
    let row = (var parts: seq[string]; for v in toHashSet(["one", "two", "three", "four", "five", s]): parts.add v; parts.join(","))
    result.add row
  block:
    let row = (var parts: seq[string]; var h = initHashSet[int](); for i in 0 ..< 40: h.incl i * 37 mod 101; for v in h: parts.add $v; parts.join(","))
    result.add row
  block:
    let row = (var h = initHashSet[int](2); for i in 0 ..< 1000: h.incl i * 7; for i in 0 ..< 500: h.excl i * 14; $h.len & " " & $(7 in h) & " " & $(14 in h) & " " & $(6993 in h))
    result.add row
  block:
    let row = $hash(toHashSet([1, 2, 3])) & " " & $(hash(toHashSet([3, 2, 1])) == hash(toHashSet([1, 2, 3]))) & " " & $hash(toHashSet([s]))
    result.add row
  block:
    let row = (let h = toHashSet(s); $h.len & " " & $('l' in h) & " " & $('z' in h) & " " & $toHashSet("aab").len)
    result.add row
  block:
    let row = (var h = initHashSet[(int, string)](); h.incl (1, "a"); h.incl (1, "a"); h.incl (x, s); $h.len & " " & $((x, s) in h) & " " & $((1, "b") in h))
    result.add row
  block:
    let row = (var h = initHashSet[P](); h.incl P(x: 1, y: 2); h.incl P(x: 1, y: 2); h.incl P(x: x, y: 0); $h.len & " " & $(P(x: x, y: 0) in h))
    result.add row
  block:
    let row = (var h = initHashSet[seq[int]](); h.incl @[1, 2]; h.incl @[1, 2]; h.incl @[x]; $h.len & " " & $(@[x] in h) & " " & $(newSeq[int]() in h))
    result.add row
  block:
    let row = (var o = initOrderedSet[string](); o.incl "b"; o.incl "a"; o.incl s; o.incl "b"; $o & " " & $o.len & " " & $o.card & " " & $("a" in o) & " " & $("q" in o))
    result.add row
  block:
    let row = (var o = toOrderedSet([5, 3, 9, 1, x]); o.excl 9; o.excl 77; $o & " " & $o.len & " " & $o.containsOrIncl(3) & " " & $o.containsOrIncl(4) & " " & $o.missingOrExcl(5) & " " & $o.missingOrExcl(5) & " " & $o)
    result.add row
  block:
    let row = (var parts: seq[string]; let o = toOrderedSet(["z", "y", s, "x"]); for v in o: parts.add v; for i, v in o.pairs: parts.add $i & v; parts.join(","))
    result.add row
  block:
    let row = (let a = toOrderedSet([1, 2, 3]); let b = toOrderedSet([3, 2, 1]); $(a == b) & " " & $(a == toOrderedSet([1, 2, 3])) & " " & $(hash(a) == hash(b)) & " " & $hash(a))
    result.add row
  block:
    let row = (var o = toOrderedSet(@[1, 2, 3]); o.clear; o.incl x; o.incl 1; $o & " " & $o.len)
    result.add row
  block:
    let row = (var o = initOrderedSet[int](); for i in 0 ..< 300: o.incl 300 - i; for i in 0 ..< 100: o.excl i * 3; var t = 0; var first = -1; for v in o: (t += v; first = (if first < 0: v else: first)); $o.len & " " & $t & " " & $first)
    result.add row
  block:
    let row = $toHashSet([1]) & " " & $toHashSet(["a"]) & " " & $toOrderedSet(["a", "b"]) & " " & $initHashSet[int]() & " " & $initOrderedSet[string]() & " " & $toHashSet(['c'])
    result.add row
  block:
    let row = (var a = toHashSet([1, 2]); var b = a; b.incl 3; $a.len & " " & $b.len & " " & $(a == b))
    result.add row
  block:
    let row = (var w = W(seen: initHashSet[string](), order: initOrderedSet[int]()); w.seen.incl s; w.order.incl x; w.order.incl 1; $w.seen.len & " " & $w.order & " " & $(s in w.seen))
    result.add row
  block:
    let row = (let h = toHashSet([3, 1, 2]); var q = toSeq(h); q.sort(); $q & " " & $toSeq(toOrderedSet([3, 1, 2])))
    result.add row
  block:
    let row = (var h: HashSet[int]; var o: OrderedSet[string]; h.incl x; o.incl s; $h.len & " " & $o.len & " " & $(x in h) & " " & $h.isValid)
    result.add row
