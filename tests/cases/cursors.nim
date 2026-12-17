## `{.cursor.}`: a variable that borrows its value, as in Nim. It is never
## copied into, freed or moved from; what it reads stays its owner's, and
## the programmer keeps the owner alive (and unchanged in length) while it
## is read.

proc squares(n: int): seq[int] =
  for i in 0 ..< n: result.add i * i

proc total(xs: seq[int]): int =
  var c {.cursor.} = xs
  for x in c: result += x

proc writesThrough(): int =
  var a = @[1, 2, 3]
  var c {.cursor.} = a
  c[0] = 9          # (the items are `a`'s)
  a[0]

proc copiedOut(): (int, int) =
  var a = @[1, 2]
  var c {.cursor.} = a
  var b = c         # a copy: a cursor's value is not its own to move
  b[0] = 5
  (a[0], b[0])

proc rebound(): int =
  var c {.cursor.}: seq[int]
  for n in 1 .. 4:
    c = squares(n)  # (held until the cursor gets another)
    result += c.len * 10 + c[^1]

proc fromCall(): int =
  let c {.cursor.} = squares(4)
  c[3] + c.len

proc pick(flag: bool; a, b: seq[int]): int =
  let c {.cursor.} = if flag: a else: b
  c[0]

proc seqs(): PyList {.def.} =
  let (a, b) = copiedOut()
  result = PyList()
  result.add total(@[1, 2, 3])
  result.add writesThrough()
  result.add a
  result.add b
  result.add rebound()
  result.add fromCall()
  result.add pick(true, @[1], @[2])
  result.add pick(false, @[1], @[2])

proc nested(n: int): PyList {.def.} =
  ## [[[...]]], `n` deep, built through a cursor at its innermost list
  result = PyList()
  var cur {.cursor.} = result
  for i in 0 ..< n:
    let inner = PyList()
    cur.add inner
    cur = inner

proc depth(o: PyObject): int {.def.} =
  var walk {.cursor.} = o
  while len(walk) > 0:
    walk = walk[0]    # (a new reference: the cursor's to hold)
    inc result

proc fresh(): int {.def.} =
  let t {.cursor.} = PyList()
  t.add 1
  t.add 2
  len(t)

proc kept(xs: PyList): PyList {.def.} =
  var c {.cursor.} = xs
  result = c          # (the caller's list, as a `PyList` is a reference)
