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
