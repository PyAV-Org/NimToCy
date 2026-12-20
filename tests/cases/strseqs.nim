## Nim's `seq[string]`: a seq of Nim strings, each its own (copied with the
## seq, freed with it), a list of strs only where it crosses to Python; and
## a seq of seqs, so too

import std/strutils

proc made*(): seq[string] {.def.} =
  var parts = newSeq[string]()
  parts.add "x"
  var y = "y"
  parts.add y
  y.add "!"
  parts.add y & "?"
  parts

proc sized*(n: int): seq[string] {.def.} =
  var parts = newSeq[string](n)
  parts[0] = "q"
  parts[^1] = parts[0] & "r"
  parts

proc lit*(): seq[string] {.def.} =
  var p = @["c", "a", "b"]
  let q = p
  p[0] = "z"
  p.add q
  p

proc roundTrip*(xs: seq[string]): seq[string] {.def.} =
  var r = xs
  r.add "end"
  r

proc lens*(xs: seq[string]): int {.def.} =
  for x in xs: result += x.len

proc shown*(xs: seq[string]): string {.def.} = $xs

proc popped*(): (string, int) {.def.} =
  var p = @["a", "bb"]
  let x = p.pop
  (x, p.len)

proc same*(a, b: seq[string]): bool {.def.} = a == b and (a.len == 0 or a[0] in b)

proc sliced*(xs: seq[string]): seq[string] {.def.} = xs[1 .. ^1] & xs[0]

proc cut*(n: int): seq[string] {.def.} =
  var p = @["a", "b", "c", "d"]
  p.setLen n
  p.setLen 4
  p

proc nested*(): seq[seq[int]] {.def.} =
  var a = @[1, 2]
  result.add a
  result.add a
  a[0] = 9
  var b = result
  b[0][0] = 7
  result.add b[0]

proc nestedShown*(): string {.def.} = $(@[@["a"], @[]])

var heard: seq[string]
proc hear*(s: string): int {.def.} =
  heard.add s
  heard.len

proc heardAll*(): seq[string] {.def.} = heard

type
  Bag = object
    name: string
    tags: seq[string]
  Box* = ref object of RootObj
    words*: seq[string]

proc mkBag(n: string): Bag = Bag(name: n, tags: @[n, n & "2"])

proc bagged*(): (int, seq[string]) {.def.} =
  var a = mkBag("a")
  var b = a
  b.tags.add "x"
  a.tags[0] = "z"
  (a.tags.len, b.tags & a.tags)

proc tupled*(): (seq[string], int) {.def.} =
  var t: (seq[string], int) = (@["p"], 1)
  let u = t
  t[0].add "q"
  (u[0] & t[0], t[1])

proc newBox*(): Box {.def.} =
  result = Box()
  result.words.add "w"
proc push*(b: Box; w: string) {.def.} = b.words.add w
proc boxWords*(b: Box): seq[string] {.def.} = b.words

proc shout*(xs: seq[string]): seq[string] {.def.} =
  result = xs
  for x in result.mitems: x.add "!"

proc total(xs: openArray[string]): int =
  for x in xs: result += x.len

proc viaOa*(xs: seq[string]): int {.def.} = total(xs) + total(@["ab", "c"])

proc indexed*(xs: seq[string]): string {.def.} =
  for i, x in xs: result.add $i & x

proc joined*(xs: seq[string]): string {.def.} = xs.join(", ")

proc splitted*(s: string): seq[string] {.def.} = s.split(',')

proc splitStr*(s, sep: string; n: int): seq[string] {.def.} = s.split(sep, n)
proc splitWs*(s: string): seq[string] {.def.} = s.split()
proc splitSet*(s: string): seq[string] {.def.} = s.split({',', ';'})
proc joinedNone*(): string {.def.} =
  var e: seq[string]
  e.join("-") & "|" & @["solo"].join("-")
