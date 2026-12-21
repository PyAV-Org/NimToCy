## Nim's `openArray[T]` of C values: a view of an array's, a seq's or a
## string's items, a pointer to the first and a length, never a copy. A
## `var openArray[T]` writes through it into the caller's.

type
  Pt = object
    x, y: int32
  Color = enum red, green, blue

proc total(xs: openArray[int]): int =
  for x in xs: result += x

proc weighted(xs: openArray[float]): float =
  for i, x in xs: result += x * float(i)

proc ends(xs: openArray[int]): (int, int, int, int) =
  (xs[0], xs[^1], xs.low, xs.high)

proc countChars(s: openArray[char]; c: char): int =
  for x in s:
    if x == c: inc result

proc passedOn(xs: openArray[int]): int = total(xs) + xs.len

proc doubled(xs: var openArray[int]) =
  for i in 0 ..< xs.len: xs[i] = xs[i] * 2
  inc xs[0]
  xs[^1] = -xs[^1]

proc bumped(xs: var openArray[int]) =
  for x in xs.mitems: x += 10

proc indexed(xs: var openArray[int]) =
  for i, x in xs.mpairs: x = x * 100 + i

proc passedOnVar(xs: var openArray[int]) =
  doubled(xs)
  doubled(xs.toOpenArray(0, 0))

proc at(xs: openArray[int]; i: int): int = xs[i]
proc back(xs: openArray[int]; k: int): int = xs[^k]
proc setAt(xs: var openArray[int]; i, v: int) = xs[i] = v

proc fromArray(): PyList {.def.} =
  var a = [1, 2, 3, 4]
  result = PyList()
  result.add total(a)
  result.add passedOn(a)
  doubled(a)
  result.add @a.toPy
  bumped(a)
  indexed(a)
  result.add @a.toPy
  let (f, l, lo, hi) = ends(a)
  result.add f
  result.add l
  result.add lo
  result.add hi

proc fromSeq(): PyList {.def.} =
  var s = @[5, 6, 7]
  result = PyList()
  result.add total(s)
  doubled(s)
  result.add s.toPy
  passedOnVar(s)
  result.add s.toPy
  result.add weighted(@[1.0, 2.0, 4.0])
  var empty: seq[int]
  result.add total(empty)
  bumped(empty)   # (no items: nothing to write)

proc fromString(s: string): int {.def.} =
  countChars(s, 'a') * 100 + countChars("banana", 'n') * 10 +
    countChars(s.toOpenArray(1, s.high), 'a')

proc fromLiteral(): PyList {.def.} =
  result = PyList()
  result.add total([1, 2, 3])
  result.add weighted([0.5, 0.5])
  result.add back([7, 8, 9], 1)

proc slices(): PyList {.def.} =
  var a = [1, 2, 3, 4, 5]
  let s = @[10, 20, 30, 40]
  result = PyList()
  result.add total(a.toOpenArray(1, 3))
  result.add total(s.toOpenArray(2, 3))
  result.add total(s.toOpenArray(2, 1))   # (empty)
  doubled(a.toOpenArray(3, 4))
  result.add @a.toPy
  var t = s
  setAt(t.toOpenArray(1, 2), 1, -1)
  result.add t.toPy

proc seqOf(xs: openArray[int]): seq[int] = @xs
proc part(xs: openArray[int]; a, b: int): seq[int] = xs[a .. b]
proc fromEnd(xs: openArray[int]): seq[int] = xs[1 .. ^1]
proc view(xs: openArray[int]; a, b: int): int = total(xs.toOpenArray(a, b))

proc copies(): PyList {.def.} =
  let a = [3, 4, 5, 6]
  result = PyList()
  result.add seqOf(a).toPy
  result.add part(a, 1, 2).toPy
  result.add fromEnd(a).toPy
  result.add view(a, 1, 3)

proc readAt(xs: seq[int]; i: int): int {.def.} = at(xs, i)
proc readBack(xs: seq[int]; k: int): int {.def.} = back(xs, k)
proc writeAt(xs: seq[int]; i: int): seq[int] {.def.} =
  result = xs
  setAt(result, i, 99)
proc viewAt(xs: seq[int]; a, b: int): int {.def.} = view(xs, a, b)
proc sliceAt(xs: seq[int]; a, b: int): seq[int] {.def.} = part(xs, a, b)

# item types: C structs, enums, tuples, bools, pointers, arrays
proc spread(ps: openArray[Pt]): int32 =
  for p in ps: result += p.x * p.y

proc moved(ps: var openArray[Pt]) =
  for i in 0 ..< ps.len: ps[i].x += 1

proc reds(cs: openArray[Color]): int =
  for c in cs:
    if c == red: inc result

proc firsts(ts: openArray[(int, float)]): float =
  for t in ts: result += float(t[0]) + t[1]

proc trues(bs: openArray[bool]): int =
  for b in bs:
    if b: inc result

proc nonNil(ps: openArray[ptr int]): int =
  for p in ps:
    if p != nil: result += p[]

proc rows(rs: openArray[array[2, int]]): int =
  for r in rs: result += r[0] * r[1]

proc itemTypes(): PyList {.def.} =
  var ps = [Pt(x: 1, y: 2), Pt(x: 3, y: 4)]
  moved(ps)
  var n = 5
  result = PyList()
  result.add spread(ps)
  result.add reds(@[red, blue, red])
  result.add firsts(@[(1, 0.5), (2, 0.25)])
  result.add trues([true, false, true])
  result.add nonNil([addr n, nil, addr n])
  result.add rows([[1, 2], [3, 4]])

# nested procs, and a closure that takes one
proc nested(n: int): int {.def.} =
  proc inner(xs: openArray[int]): int =
    for x in xs: result += x * n
  var s = newSeq[int](3)
  for i in 0 ..< 3: s[i] = i + 1
  inner(s) + inner([10])

# varargs of C values: an array of them
proc added(xs: varargs[int]): int =
  for x in xs: result += x
  result += xs.len * 1000

proc withVarargs(): int {.def.} = added(1, 2, 3) + added()

# a type of another name, and a `cint` one
proc ctotal(xs: openArray[cint]): cint =
  for x in xs: result += x

proc cints(): cint {.def.} =
  let a = [cint 1, 2]
  ctotal(a) + ctotal(@[cint 3])

# a loop over a run of one, and an iterator that takes one
iterator evens(xs: openArray[int]): int =
  for x in xs:
    if x mod 2 == 0: yield x

proc runs(): int {.def.} =
  let s = @[1, 2, 3, 4, 5, 6]
  for x in s.toOpenArray(1, 3): result += x
  for i, x in s.toOpenArray(4, 5): result += i * 100 + x * 1000
  for x in evens(s): result += x * 10000

# an openArray of strings: of a seq, an array or varargs, and a `var` one
proc joined(xs: openArray[string]; sep: string): string =
  for i, x in xs:
    if i > 0: result.add sep
    result.add x
proc lens(xs: varargs[string]): int =
  for x in xs: result += x.len
proc shout(xs: var openArray[string]) =
  for x in xs.mitems: x.add "!"

proc strViews*(): (string, string, int, seq[string]) {.def.} =
  var s = @["a", "bc", "d"]
  shout(s)
  let arr: array[2, string] = ["x", "y"]   # (Nim's, as declared)
  (joined(s, "-"), joined(arr, ""), lens("ab", "cde") + lens(s), s)
