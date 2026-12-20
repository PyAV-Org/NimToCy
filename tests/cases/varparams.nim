## `var` parameters of Python types, as Nim has them: the caller's variable
## itself (in C a `PyObject **`), which the proc changes where it changes
## it. So a call may be any part of an expression, one variable may be
## passed to two of them, and a change in a `finally` is the caller's
## too. (Cython had none: its procs gave the new values back.)

proc bump(acc: var PyObject; n: int): int =
  acc = acc + n
  n

proc inExpressions*(): PyTuple {.def.} =
  var total: PyObject = 0
  var hits = 0
  if bump(total, 1) > 0:
    hits += 1
  let sum = bump(total, 2) * 10 + bump(total, 3)
  while bump(total, 4) < 0: discard
  (total, hits, sum)

proc both(a, b: var PyObject) =
  a = a + b
  b = b * 10

proc sameTwice*(): PyObject {.def.} =
  var x: PyObject = 1
  both(x, x)   # (a = 1 + 1, then b, the same, = 2 * 10)
  x

proc late(acc: var PyObject): int =
  try:
    acc = 1
    return 5
  finally:
    acc = acc + 1

proc finished(acc: var PyObject; n: int) =
  try:
    if n > 0:
      acc = n
      return
    acc = -1
  finally:
    acc = acc * 2

proc changedLate*(): PyTuple {.def.} =
  var a: PyObject = 0
  let r = late(a)
  var b, c: PyObject = 0
  finished(b, 4)
  finished(c, 0)
  (r, a, b, c)

# a proc of a class's (not a method), an inline proc and an {.exceptval.}
# one
type Box* = ref object of RootObj
  held: PyObject

proc put(self: Box; acc: var PyObject) =
  acc = self.held

proc inl(acc: var PyObject) {.inline.} =
  acc = acc & "!"

proc ev(acc: var PyObject; fail: bool): cint {.exceptval: -1.} =
  if fail:
    raise newException(ValueError, "failed")
  acc = acc + 8
  0

proc kinds*(fail: bool): PyTuple {.def.} =
  let b = Box()
  b.held = "held"
  var x, y: PyObject = nil
  b.put(x)
  y = "y"
  inl(y)
  var z: PyObject = 0
  discard ev(z, fail)
  (x, y, z)

# A `var` array of C values: the caller's, through a pointer to it
proc fillSquares(a: var array[4, int]) =
  for i in 0 ..< a.len: a[i] = i * i

proc bumpAll(a: var array[4, int]) =
  for x in a.mitems: inc x

proc copyIn(a: var array[4, int]; b: array[4, int]) = a = b

proc squares*(): seq[int] {.def.} =
  var a: array[4, int]
  fillSquares(a)
  bumpAll(a)
  result = @a
  var c: array[4, int]
  copyIn(c, [9, 8, 7, 6])
  result.add c[3]
