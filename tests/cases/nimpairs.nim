## A `{k: v}` and a list of tuples are Python's, a dict and a list: but of
## what holds a Nim object, of which Python has none, they are Nim's own,
## an array of pairs.

import std/tables

type
  Info = object
    c: string
    check: bool

const infos = {
  "x": Info(c: "P", check: true),
  "yy": Info(c: "Q"),
}
const listed = [("p", Info(c: "P", check: true)), ("q", Info(c: "Q"))]
let names = {"a": 1, "b": 2}

var byName: Table[string, Info]

proc infoCount*(): int {.def.} =
  for (name, info) in infos:
    result += info.c.len + name.len

proc infoOf*(name: string): PyStr {.def.} =
  if byName.len == 0:
    for (k, v) in infos: byName[k] = v
  byName.getOrDefault(name, Info(c: "?")).c

proc infoTable*(name: string): bool {.def.} =
  let t = infos.toTable
  name in t and t[name].check

proc inListed*(name: string): bool {.def.} =
  for (n, info) in listed:
    if n == name: return info.check
  false

proc localPairs*(n: int): int {.def.} =
  let pairs = {"a": Info(c: "A"), "b": Info(c: "BB")}
  for (k, v) in pairs: result += v.c.len * n

proc pyNames*(): PyObject {.def.} = names

proc pyDict*(x: PyObject): PyObject {.def.} = {"a": x, "b": (1, "t"), "c": [1, 2]}

# `for k, (a, b) in t`: the value, a tuple, unpacked as the body begins (of a
# table's `pairs`, an ordered one's, and a seq's).
type PairFn = object
  c: string
  n: int

proc tablePairs*(k: int): string {.def.} =
  var t: Table[string, (string, int)]
  t["a"] = ("x", k)
  t["b"] = ("yy", k + 1)
  var parts: seq[string]
  for name, (text, count) in t:
    parts.add name & "=" & text & $count
  var total = 0
  for key, (text, count) in t.pairs:
    if count > k: continue
    total += count + text.len + key.len
  (if parts[0] < parts[1]: parts[0] & parts[1] else: parts[1] & parts[0]) & $total

proc orderedPairs*(k: int): string {.def.} =
  var t = initOrderedTable[int, (string, PairFn)]()
  t[3] = ("three", PairFn(c: "c3", n: k))
  t[1] = ("one", PairFn(c: "c1", n: k * 2))
  var s = ""
  for key, (name, fn) in t:
    s.add $key & name & fn.c & $fn.n & ";"
    if key == 1: break
  s

proc seqPairs*(k: int): string {.def.} =
  let xs = @[("a", k), ("b", k + 1)]
  var s = ""
  for i, (name, v) in xs:
    s.add $i & name & $v
  for i, (name, v) in xs.pairs:
    s.add $i & name & $v
  s
