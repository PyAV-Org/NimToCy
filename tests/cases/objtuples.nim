# C tuples of Python objects: a variable owns its items; a call's tuple is
# held until the statement ends; a literal lends what it reads
proc mk(s: PyObject): PyList = @[s, s]

proc t1*(s: PyObject): PyObject {.def.} =
  var x: PyObject = nil
  var y: PyObject = nil
  (x, y) = (mk(s), mk(s))
  return (x, y)

proc t2*(s: PyObject): PyObject {.def.} =
  let (x, y) = (mk(s), mk(s))
  return (x, y)

proc t3*(s: PyObject): PyObject {.def.} =
  let t = (mk(s), 3)
  return t[0]

proc pair(s: PyObject): (PyObject, int) =
  return (mk(s), 3)

proc t4*(s: PyObject): PyObject {.def.} =
  let (a, n) = pair(s)
  return (a, n)

proc t5*(s: PyObject): PyObject {.def.} =
  var t = pair(s)
  t = pair(s)
  t = (mk(s), 4)
  return t[0]

proc swapped*(a, b: PyObject): PyTuple {.def.} =
  var x = a
  var y = b
  (x, y) = (y, x)
  (x, y)

proc tupDef*(t: (PyObject, int)): PyObject {.def.} = t[0]

proc tupBack*(s: PyObject): (PyObject, int) {.def.} = (mk(s), 2)

proc nested(s: PyObject): ((PyObject, int), PyObject) = ((mk(s), 1), s)

proc t6*(s: PyObject): PyObject {.def.} =
  var t = nested(s)
  let inner = t[0]
  t = nested(s)
  discard nested(s)
  (inner[0], t[1])

proc pick(c: bool; s: PyObject): (PyObject, int) =
  if c: (mk(s), 1) else: (s, 2)

proc t7*(c: bool; s: PyObject): PyObject {.def.} =
  var r = (if c: pick(c, s) else: (s, 0))
  for i in 0 ..< 3:
    let k = pick(i mod 2 == 0, s)
    r = k
  r[0]

proc boom(s: PyObject): (PyObject, int) =
  result = (mk(s), 1)
  discard result[0][99]

proc t8*(s: PyObject): PyObject {.def.} =
  try:
    let t = boom(s)
    return t[0]
  except IndexError:
    return "caught"

proc t9*(xs: PyObject): PyObject {.def.} =
  var acc: PyObject = 0
  for item in xs:
    let (a, (b, c)) = item
    acc = acc + c
    discard (a, b)
  acc

# An object of Python objects (or Nim strings, Python's str): as a tuple's,
# its own, copied, released, and Nim's default ("" of a string) where unset
type
  Held = object
    o: PyObject
    name: PyStr
    n: int
  Nested = object
    h: Held
    tag: string
  Holder = ref object
    h: Held
    pair: array[2, Held]

proc o1*(k: PyObject): PyObject {.def.} =
  var a = Held(o: k, name: "a", n: 1)
  var b = a
  b.o = nil
  b.name = "b"
  return (a.o, a.name, b.o, b.name, b.n)

proc o2*(): PyObject {.def.} =
  var h: Held
  let given = Held(n: 2)
  var t: (PyStr, int)
  return (h.o, h.name, given.name, t[0])

proc o3*(k: PyObject; s: string): PyObject {.def.} =
  var x = Nested(h: Held(o: k), tag: s)
  var y = x
  y.h.o = "y"
  y.tag = "w"
  return (x.h.o, x.tag, y.h.o, y.tag)

proc o4*(k: PyObject): PyObject {.def.} =
  var a: array[2, Held]
  a[0] = Held(o: k)
  a[1] = a[0]
  a[0].o = "z"
  var b = a
  b[1].o = 5
  var objs: array[3, PyObject]
  objs[1] = k
  return (a[0].o, a[1].o, b[1].o, objs[1], objs[0])

proc kept(h: Held): Held = h

proc o5*(k: PyObject): PyObject {.def.} =
  let c = Holder()
  c.h = kept(Held(o: k, n: 3))
  c.pair[1] = c.h
  let d = c.h
  c.h.o = "m"
  return (d.o, c.h.o, c.pair[1].o, c.pair[0].name, c.h.n)

var heldHere: Held
proc o6*(k: PyObject): PyObject {.def.} =
  heldHere = Held(o: k)
  result = heldHere.o
  heldHere = Held()

# `$` of a tuple and of an object: Nim's, each item as `addQuoted` writes
# it (a char and a string quoted, a seq as `@[...]`), a named tuple's and
# an object's with their names; a Python object in one by its `repr`.
type
  KeyVal = tuple[key: char, val: int]
  Spot = object
    x, y: float
    name: string

proc keyVal(n: int): KeyVal = (key: 'a', val: n)

proc shown*(n: int; o: PyObject): seq[string] {.def.} =
  var b: (char, string, float, int)
  b[0] = 'x'; b[1] = "s\n"; b[2] = 1.5; b[3] = n
  var c: (int,)
  var d: tuple[xs: seq[string], ok: bool, t: (int, uint8)]
  d.xs = @["a", "b"]; d.t[1] = 9
  var p: (PyObject, int)
  p[0] = o
  result.add $keyVal(n)
  result.add $b
  result.add $c
  result.add $d
  result.add $p
  result.add $Spot(x: 1.0, y: n.float, name: "pt")

# `$` of a seq, an array, a slice and an openArray: Nim's too, `@[...]` of
# a seq, its items as `addQuoted` writes them.
proc shownSeqs*(n: int; o: PyObject): seq[string] {.def.} =
  var a = @[1, 2, n]
  var s = @["a", "b\n"]
  var e: seq[float]
  var b = @[byte 1, 255]
  var nn = @[@[1], @[2, 3]]
  var c = @['x', 'y']
  var t = @[(1, "a")]
  var arr = [1.5, 2.0]
  var bs = @[true, false]
  var os = @[o, o]
  result.add $a
  result.add $s
  result.add $e
  result.add $b
  result.add $nn
  result.add $c
  result.add $t
  result.add $arr
  result.add $bs
  result.add $os
  result.add $(1 .. n)
  result.add $a.toOpenArray(0, 1)

# `let (a, b) = value` of a value that an `if`, a `case` or a block makes:
# each branch's is unpacked, Python's object as Nim's tuple.

proc pickedPair(n: int): (string, bool) = ("n" & $n, n > 1)

proc viaIf*(n: int): PyStr {.def.} =
  let (text, changed) =
    if n > 0: pickedPair(n)
    else: ("", false)
  text & $changed

proc viaCase*(n: int; o, p: PyObject): PyObject {.def.} =
  let (a, b) =
    case n
    of 0: o
    of 1: p
    else:
      if n > 5: o
      else: p
  a + b

proc viaBlock*(o: PyObject): PyObject {.def.} =
  var (a, b) = block:
    let twice = o
    twice
  a - b
