## `std/tables`, `std/sets` and `std/hashes`: Nim's own tables and hash
## sets, compiled from their Nim, no dict and no set of Python's. What
## each proc gives is what a native Nim program gives of the same code,
## in the same order (see nimtables_check.py).
import std/[tables, sets, hashes, strutils, algorithm]


proc words(n: int): seq[string] =
  for i in 0 ..< n: result.add "w" & $(i * 7 mod 31)

proc basic*(n: int): seq[string] {.def.} =
  var t = initTable[string, int]()
  for w in words(n): t[w] = t.getOrDefault(w) + 1
  result.add $t.len
  for k, v in t: result.add k & "=" & $v
  result.add $t.hasKey("w0") & $("w7" in t) & $("nope" in t) & $t.contains("w14")
  result.add $t["w0"] & "," & $t.getOrDefault("nope") & "," & $t.getOrDefault("nope", -5)
  t.del("w0")
  t.del("nope")
  result.add $t.len
  var v = 0
  result.add $t.pop("w7", v) & $v & $t.pop("w7", v)
  result.add $t.mgetOrPut("new", 40) & $t.mgetOrPut("new", 50)
  t.mgetOrPut("new", 0) += 2
  result.add $t["new"]
  result.add $t.hasKeyOrPut("new", 1) & $t.hasKeyOrPut("newer", 9) & $t["newer"]
  for k in t.keys: result.add k
  for x in t.values: result.add $x
  for k, x in t.mpairs: x = x * 10
  for x in t.mvalues: x += 1
  result.add $t
  t.clear()
  result.add $t.len & $t

proc ints*(n: int): seq[string] {.def.} =
  var t: Table[int, string]
  for i in 0 ..< n: t[i * 37 mod 101] = "v" & $i
  for k, v in t: result.add $k & ":" & v
  var gone = 0
  for i in 0 ..< n:
    if i mod 3 == 0:
      t.del(i * 37 mod 101)
      inc gone
  result.add $t.len & "/" & $gone
  for k, v in t: result.add $k & ":" & v
  var u = t
  u[1000] = "copy"
  result.add $(1000 in t) & $(1000 in u) & $(t == u)
  u.del(1000)
  result.add $(t == u)

proc lists*(n: int): seq[string] {.def.} =
  var t: Table[string, seq[int]]
  for i in 0 ..< n: t.mgetOrPut("k" & $(i mod 4), @[]).add i
  for k, v in t: result.add k & "=" & $v
  t["k1"].add 99
  result.add $t["k1"].len & $t.getOrDefault("zz").len

proc floats*(): seq[string] {.def.} =
  var t = {1.5: 'a', 2.5: 'b', -0.5: 'c'}.toTable
  for k, v in t: result.add $k & $v
  var e = {'x': 1.0, 'y': 2.0}.toTable
  e['z'] = e['x'] + e['y']
  for k, v in e: result.add $k & $v

proc tuples*(n: int): seq[string] {.def.} =
  var t: Table[(int, int), int]
  for i in 0 ..< n: t[(i mod 3, i mod 5)] = i
  for k, v in t: result.add $k[0] & "," & $k[1] & "=" & $v
  result.add $t[(0, 0)] & $((9, 9) in t)

proc missing*(k: string): int {.def.} =
  var t = {"a": 1}.toTable
  t[k]

proc counted*(text: string): seq[string] {.def.} =
  var c = initCountTable[char]()
  for ch in text: c.inc ch
  c.inc 'z', 3
  result.add $c.len & $c['a'] & $c['?']
  let (k, v) = c.largest
  result.add $k & $v
  for k, v in c: result.add $k & $v
  var w = toCountTable(text.split(' '))
  result.add $w.len & $w.getOrDefault("the")

proc ordered*(n: int): seq[string] {.def.} =
  var t = initOrderedTable[string, int]()
  for i in 0 ..< n: t["k" & $(n - i)] = i
  t.del("k3")
  t["k3"] = -3
  for k, v in t: result.add k & "=" & $v
  t.sort(proc (a, b: (string, int)): int = cmp(a[1], b[1]))
  for k, v in t: result.add k & "=" & $v
  result.add $t.len & $("k1" in t)

proc passed(t: Table[string, int]; k: string): int = t.getOrDefault(k, -1)
proc filled(t: var Table[string, int]; n: int) =
  for i in 0 ..< n: t[$i] = i
proc made(n: int): Table[string, int] =
  for i in 0 ..< n: result[$i] = i * i

proc handed*(n: int): seq[string] {.def.} =
  var t: Table[string, int]
  filled(t, n)
  result.add $passed(t, "2") & $passed(t, "x")
  let m = made(n)
  result.add $m.len & $m[$(n - 1)]


proc uniq*(xs: seq[string]): seq[string] {.def.} =
  var s = initHashSet[string]()
  for x in xs: s.incl x
  s.excl "drop"
  result.add $s.len & $("a" in s) & $s.contains("zz") & $s.containsOrIncl("new") & $s.containsOrIncl("new")
  for x in s: result.add x
  var o = initOrderedSet[string]()
  for x in xs: o.incl x
  for x in o: result.add x
  var t = initHashSet[string]()
  t.incl "a"
  t.incl "q"
  result.add $(s * t).len & $(s + t).len & $(s - t).len & $(t <= s) & $s.missingOrExcl("a") & $(s == t)
  var n = toHashSet(@[3, 1, 2])
  result.add $n.card & $(n.pop() > 0)

proc hs*(): seq[string] {.def.} =
  result.add $hash(1.5)
  result.add $hash(-0.5)
  result.add $hash('a')
  result.add $hash((1, 2))
  result.add $hash(12345)
  result.add $hash("hello")
  result.add $hash(true)
  result.add $(hash(3) !& hash(4))
  result.add $(!$(hash(3) !& hash(4)))
  result.add $'a'
  result.add $hash(@[1, 2, 3])
  result.add $hash(7'u8)
  result.add $hash(-3)

# A class's tables: its own, freed with it, and what they hold of Python's
# seen by the collector.
type
  Store* = ref object of RootObj
    t: Table[string, int]
    objs: Table[string, PyObject]
    names: seq[(string, int)]

proc newStore*(): Store {.def.} = Store()
proc put*(self: Store; k: string; v: int) {.def.} =
  self.t[k] = v
  self.names.add (k, v)
proc get*(self: Store; k: string): int {.def.} = self.t[k]
proc keep*(self: Store; k: string; o: PyObject) {.def.} = self.objs[k] = o
proc kept*(self: Store; k: string): PyObject {.def.} = self.objs[k]
proc size*(self: Store): int {.def.} = self.t.len + self.objs.len + self.names.len
proc drop*(self: Store; k: string) {.def.} = self.objs.del k

# `TableRef`, Nim's `ref` of a table: a box of the runtime's, which Python
# counts; two names of one are one table.

proc fill(t: TableRef[string, int]; n: int) =
  for i in 0 ..< n: t["k" & $i] = i

proc refs*(n: int): seq[string] {.def.} =
  let t = newTable[string, int]()
  fill(t, n)
  let u = t   # (the same table)
  u["extra"] = -1
  result.add $t.len & $u.len & $("extra" in t) & $t["k1"] & $t.getOrDefault("zz", 7)
  t.del("k0")
  for k, v in t: result.add k & "=" & $v
  result.add $(t == u) & $t.hasKey("k0")
  var o = newOrderedTable[int, string]()
  o[3] = "c"; o[1] = "a"
  for k, v in o: result.add $k & v
  let c = newCountTable[char]()
  c.inc 'x'; c.inc 'x'; c.inc 'y'
  result.add $c['x'] & $c.len
  let w = {"a": 1, "b": 2}.newTable
  result.add $w.len & $w["b"]
  result.add $t

# `sort` of a `CountTable`: Nim's merge sort of its slots, by their counts.
proc sorts*(n: int): seq[string] {.def.} =
  var c = toCountTable("abracadabra the cat sat")
  c.sort()
  for k, v in c: result.add $k & $v
  c.sort(SortOrder.Ascending)
  for k, v in c: result.add $k & $v
  result.add $c.largest.key & $c.largest.val & $c.smallest.key & $c.smallest.val
  let r = newCountTable("mississippi")
  r.sort()
  for k, v in r: result.add $k & $v

# A class's `TableRef`s: references of its own, which the collector sees.
type Counted* = ref object of RootObj
  t: TableRef[string, PyObject]
  u: CountTableRef[string]
proc newCounted*(): Counted {.def.} = Counted(t: newTable[string, PyObject](), u: newCountTable[string]())
proc tally*(self: Counted; k: string; o: PyObject): int {.def.} =
  self.t[k] = o
  self.u.inc k
  self.u[k] + self.t.len
proc isSet*(self: Counted): bool {.def.} = not self.t.isNil

# A table's value that is an object holding a string: `t[key]`, which
# Nim's `[]` lends, gives a copy of its own (the table keeps its string).
type Held = object
  text: string
  flag: bool

proc heldRuntime*(name: string): bool {.def.} =
  var t = initTable[string, Held]()
  t["x"] = Held(text: "P", flag: true)
  t["yy"] = Held(text: "Q")
  name in t and t[name].flag

proc heldArray*(name: string): PyStr {.def.} =
  var arr: array[2, (string, Held)]
  arr[0] = ("x", Held(text: "long enough to be allocated", flag: true))
  arr[1] = ("yy", Held(text: "Q"))
  let t = arr.toTable
  if name in t: t[name].text & "!" else: "?"

# `(try: a except E: b)` where it is an argument or what a table's item is
# given, and `for c in Color`, over an enum's type: each of its values.
type
  TryColor = enum tcRed, tcGreen, tcBlue

proc enumNames*(): string {.def.} =
  var s = ""
  for c in TryColor: s.add $c & ";"
  var hits: array[TryColor, int]
  for c in TryColor:
    hits[c] = ord(c) * 2
  for c in TryColor: s.add $hits[c]
  s

proc enumCount*(k: int): int {.def.} =
  var t = 0
  for c in TryColor:
    if ord(c) == k: continue
    t = t * 10 + ord(c) + 1
    if c == tcGreen: break
  for a in TryColor:
    for b in TryColor: t += ord(a) * ord(b)
  t

proc parsed(s: string): int =
  if s.len == 0: raise newException(ValueError, "empty")
  parseInt(s)

proc tryArg*(a, b: string): int {.def.} =
  # (a `try` that is an argument, and one that a table's item is given)
  var t: Table[string, int]
  t[a] = (try: parsed(a) except ValueError: -1)
  t[b] = (try: parsed(b) except ValueError: -2)
  max((try: parsed(a) except ValueError: 0), 3) * 100 + t[a] * 10 + t[b]

proc linesOf(text: string): seq[string] =
  if text.len == 0: raise newException(IOError, "none")
  text.splitLines

proc tryLines*(text: string): seq[string] {.def.} =
  var held: Table[string, seq[string]]
  held["k"] = (try: linesOf(text) except IOError: @[])
  held["k"]
