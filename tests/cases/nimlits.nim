## Literals: outside a `{.def.}` proc, `[a, b]` and `(a, b)` are Nim's (a
## `let` of no type, a seq; a tuple, Nim's); in one, Python's list and tuple.
import std/strutils

proc nimSide(): seq[string] =
  let x = ["a", "bb"]
  when x isnot seq[string]: {.error: "not a seq".}
  result = x
  result.add "$1-$2" % ["p", "q"]
  let t = (1, "z")
  when t isnot (int, string): {.error: "not a Nim tuple".}
  result.add t[1]

proc nimLiterals(): seq[string] {.def.} = nimSide()

proc pyLiterals(): PyObject {.def.} =
  let x = ["a", "bb"]
  let t = (1, "z")
  let u = (1, 2)
  (x, t, u)

let top = ["m", "n"]
proc topLit(): seq[string] {.def.} = top

# A Nim tuple's and a plain object's strings are Nim's own: changed in
# place, copied with it, and a str only where they leave for Python
type Named = object
  name: string
  n: int

proc tupleStrings*(s: string): (string, int, string) {.def.} =
  var t: (string, int, string) = (s, s.len, "x")
  let u = t
  t[0].add '!'
  t[2] = t[0] & u[2]
  (u[0] & t[2], t[1], t[0])

proc objectStrings*(s: string): (string, int) {.def.} =
  var o = Named(name: s, n: 1)
  let p = o
  o.name.add "?"
  o.n = p.name.len
  (p.name & o.name, o.n)

proc roundTrip*(t: (string, int)): (string, int) {.def.} =
  var t = t
  t[0].add "+"
  t

# `newPyList(n)` and `newPyListOf[C](n)`: of `n` Nones, as `newSeq`'s
# default items; a negative `n` is out of `Natural`'s range, as in Nim
type Box* = ref object of RootObj
  n {.public.}: int

proc plainSquares(k: int): PyList =
  result = newPyList(k)
  for i in 0 ..< k: result[i] = i * i

proc squares*(k: int): PyList {.def.} = plainSquares(k)
proc boxes*(k: int): PyListOf[Box] {.def.} =
  result = newPyListOf[Box](k)
  let b = Box()
  b.n = 7
  result[0] = b

proc natural(x: Natural): int = x + 1
proc toNatural*(k: int): int {.def.} = natural(k)

# `[a, b]` and `@[a, b]` of objects where a list is expected: a list of
# them (to Nim, an array or seq converted)
proc oneList(y: PyObject): PyList =
  var x: PyList = [y]
  x.append y
  x

proc boxList(b: Box): PyListOf[Box] = [b, nil]
proc boxSeq(b: Box): PyListOf[Box] = @[b, b, b]
proc counted(l: PyList): int = l.len

proc lists*(y: PyObject): PyObject {.def.} =
  var a: array[3, PyObject]
  a[1] = y
  let b = Box()
  b.n = 2
  (oneList(y), boxList(b).len, boxSeq(b).len, counted([y, y]), toPy(a))

# `PyDunderAll` (or `` `=all` ``): the module's `__all__`, of any type
let PyDunderAll: seq[string] = @["squares", "lists"]

# a list literal where a `PyListOf` is expected, outside a `{.def.}` proc:
# of items of its type, a subclass's or `nil`, and a proc's last expression
type
  Shape* = ref object of RootObj
    sides {.public.}: int
  Square* = ref object of Shape

proc lastOf(s: Square): PyListOf[OrNone[Shape]] =
  [OrNone[Shape](s)]

proc returned(s: Square): PyListOf[OrNone[Shape]] =
  if s == nil: return [nil]
  return [s, nil]

method tailOf(self: Shape; s: OrNone[Shape]): PyListOf[OrNone[Shape]] {.base.} =
  var sq = Square()
  sq.sides = 4
  if s == nil: return [nil]
  [sq]   # (a subclass's, after statements)

proc shapes*(s: Square): (PyListOf[OrNone[Shape]], PyListOf[OrNone[Shape]]) {.def.} =
  (lastOf(s), returned(s))

proc tails*(s: Square): (int, int) {.def.} =
  let t = Shape().tailOf(s)
  (Shape(t[0]).sides, Shape().tailOf(nil).len)

proc noShapes*(): PyListOf[OrNone[Shape]] {.def.} = returned(nil)

# a list literal as a Python call's argument: one argument, the list
proc called(f: PyObject; a, b: PyObject): PyObject = f([a, b], axis = 2)

proc listArg*(f: PyObject): PyObject {.def.} = called(f, 1, "x")

# an empty `[]` where a Python value is expected, outside a `{.def.}` proc:
# in an `if` expression's branch, and as an argument: an empty list
proc listOrEmpty(x: PyObject): PyList =
  return (if x != nil: PyList(x) else: [])

proc defaulted(d: PyDict; k: PyObject): PyObject = d.setdefault(k, [])

proc empties*(x: PyObject; d: PyDict): (PyList, PyObject) {.def.} =
  (listOrEmpty(x), defaulted(d, 1))
