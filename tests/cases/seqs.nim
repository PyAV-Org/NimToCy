## Nim's `seq[T]` of a C type: a value of its own, a length and a pointer
## to its items, which a `def` takes from a Python iterable and returns as
## a list.

type Color = enum red, green, blue

proc squares(n: int): seq[int] =
  result = newSeq[int](n)
  for i in 0 ..< n: result[i] = i * i

proc total(xs: seq[int]): int =
  for x in xs: result += x

proc grow(xs: var seq[int]; v: int) =
  xs.add v

proc replaced(xs: var seq[int]) =
  xs = @[7, 8]   # (the caller's seq takes these items)

proc api(n: int): seq[int] {.def.} =
  var s = squares(n)
  var t = s        # a copy: `s` is read again below
  t.add 100
  grow(s, total(t))
  s.setLen(s.len + 1)
  s[^1] = s.high
  s

proc weighted(xs: seq[float]): float {.def.} =
  for i, x in xs: result += x * float(i)
  if 2.5 in xs: result += 1000

proc lit(): seq[int] {.def.} = @[3, 1, 2]

proc ops(): PyList {.def.} =
  var a = @[1, 2, 3]
  let b = a & @[4]
  a &= 9
  a.add b
  var c = newSeqOfCap[int](8)
  c.add 5
  let last = a.pop()
  result = PyList()
  result.add a.toPy
  result.add b.toPy
  result.add c.len
  result.add last
  result.add(a == @[1, 2, 3, 9, 1, 2, 3])
  result.add(b != a)
  result.add(4 in b)
  result.add(4 notin a)
  result.add a[1 .. 2].toPy
  result.add a[^3 .. ^1].toPy
  result.add a[2 ..< 4].toPy

proc text(): PyStr {.def.} =
  let flags = @[true, false]
  let fs = @[1.5, 2.0]
  $squares(3) & " " & $flags & " " & $fs & " " & $(@['a', 'b'])

proc byRef(): seq[int] {.def.} =
  var s = @[1]
  replaced(s)
  grow(s, 9)
  s

proc fromCalls(): int {.def.} =
  # a seq a call makes: read once, then freed
  result = squares(4)[3] + squares(5).len
  for x in squares(3): result += x

proc colors(): seq[Color] = @[blue, red]

proc colorOrds(): PyList {.def.} =
  result = PyList()
  for c in colors(): result.add int(c)

proc smalls(xs: seq[int32]): seq[int32] {.def.} =
  result = xs
  result.add int32(1)

proc fromArray(): seq[cdouble] {.def.} =
  let a = [0.5, 0.25]
  @a

proc emptyOps(): int {.def.} =
  var s: seq[int]
  for i in 0 ..< 3: s.add i
  var e = newSeq[int]()
  e.add s.len
  e[0]

proc readAt(xs: seq[int]; i: int): int {.def.} = xs[i]

proc popEmpty(): int {.def.} =
  var s: seq[int]
  s.pop()

proc shrinking(): int {.def.} =
  # Nim's `items` reads each item when it gets to it: a seq that shrinks
  # under the loop ends it with an IndexError, not a read past its end
  var s = @[1, 2, 3]
  for x in s:
    result += x
    s.setLen(1)

# a seq given a copy or a new seq again (in a loop) takes it into its own
# memory, where nothing else holds that memory: what took it before keeps
# its own
proc keptEach(src: seq[int]): PyList {.def.} =
  result = PyList()
  for i in 0 ..< 3:
    var t = src           # (a copy, each time)
    t[0] = i
    result.add t.toPy
  for i in 0 ..< 3:
    var z = newSeq[int](2)
    z[1] = i
    result.add z.toPy

proc reused(src: seq[int]): PyList {.def.} =
  result = PyList()
  var t = newSeq[int](8)
  for i in 0 ..< 3:
    t = src               # (into `t`'s memory)
    t[^1] = i
    result.add t.toPy
  result.add src.toPy     # (never changed)

proc movedOut(): PyList {.def.} =
  ## `t`, read for the last time, is moved into `keep`; the next `t` is
  ## other memory, not what `keep` has
  var keep: seq[int]
  let src = @[1, 2]
  for i in 0 ..< 3:
    var t = src
    t[0] = i
    if i == 1: keep = t
  result = PyList()
  result.add keep.toPy
  result.add src.toPy

proc aliasCursor(xs: seq[int]): int {.def.} =
  let c {.cursor.} = xs
  for x in c: result += x
  result += c[^1]

# A copy of an array, or of a seq read by an `if` or into a tuple, is its
# own, as in Nim (Python would share one list)
type ArrBox* = ref object of RootObj
  arr: array[3, int]

proc arrayCopies*(): PyTuple {.def.} =
  var a = [1, 2, 3]
  var b = a
  b[0] = 100
  let box = ArrBox()
  var c = box.arr
  c[0] = 7
  (a[0], b[0], box.arr[0], c[0])

proc branchCopy*(c: bool; a, b: seq[PyObject]): PyTuple {.def.} =
  var r: seq[PyObject] = (if c: a else: b)
  r.add 0
  (a, b, r)

proc tupleCopy*(a: seq[PyObject]): PyTuple {.def.} =
  var a = a
  let t: (seq[PyObject], int) = (a, 1)
  a.add 2
  (t[0], a)

# A seq whose type Nim infers (of an `if`, a slice, an item of a seq of
# seqs, a loop's item, a tuple's) is still a seq: `add` appends
proc inferredSeqs*(c: bool; a: seq[PyObject]; xss: seq[seq[PyObject]]): PyTuple {.def.} =
  var r = (if c: a else: @[])
  r.add 1
  var s = a[0 .. ^1]
  s.add 2
  var firsts: seq[PyObject] = @[]
  for x in xss:
    var y = x
    y.add 3
    firsts.add y[0]
  var both = @[a, a]
  both[0].add 4
  var (p, q) = (a, a)
  p.add 5
  q.add 6
  (a, r, s, xss, firsts, both, p, q)

# A seq of C pointers, and a generator's seq, which lives between yields
type Tm {.importc: "struct tm", header: "<time.h>", incompleteStruct.} = object

proc setAt(d: ptr ptr Tm; n: int) =
  d[] = cast[ptr Tm](n)

proc sumAt(p: ptr ptr Tm; n: int): int =
  if p == nil: return -1
  for i in 0 ..< n:
    result += cast[int](cast[ptr UncheckedArray[ptr Tm]](p)[i])

proc pointers*(n: int): int {.def.} =
  var ps: seq[ptr Tm]
  if n > 0:
    ps = newSeq[ptr Tm](n)
    for i in 0 ..< n:
      setAt(addr ps[i], i + 1)
  let p = (if ps.len > 0: addr ps[0] else: nil)
  sumAt(p, ps.len)

iterator marked*(n: int): PyObject {.def.} =
  var seen = newSeq[bool](n)
  for i in 0 ..< n:
    seen[i] = i mod 2 == 0
    yield i
    if seen[i]: yield -i

# a `seq` default, which the `def` function's call converts as it does an
# argument's
proc defaulted*(xs: seq[int] = @[]; ys: seq[int] = @[4, 5]): (int, int) {.def.} =
  var zs = xs
  zs.add 1
  (zs.len, ys.len + ys[^1])

# `$` of unsigned items (`seq[byte]`), as Nim writes them
proc unsignedText(): PyStr {.def.} =
  let bs: seq[byte] = @[1'u8, 255]
  $bs & " " & $(@[65535'u16]) & " " & $(@[4294967295'u32])

# `mitems` and `mpairs`: the loop's variable is the item itself.
type MPt = object
  x, y: int

proc bumpAll(s: var seq[int]; n: int) =
  for x in s.mitems: x += n

proc bumped*(n: int): seq[int] {.def.} =
  var s = @[1, 2, 3]
  for x in s.mitems: x += n
  bumpAll(s, 100)   # (a `var` parameter's)
  s

proc paired*(): seq[int] {.def.} =
  var s = @[1, 2, 3]
  for i, x in s.mpairs: x = x * 10 + i
  s

proc movedPoints*(): seq[int] {.def.} =
  var ps = @[MPt(x: 1, y: 2), MPt(x: 3, y: 4)]
  for p in ps.mitems: p.x = p.x + p.y
  for p in ps: result.add p.x

# A seq in an object, a tuple or an array of them: its own, copied with
# it, freed with it (a class's field of such an object too)
type
  Bag = object
    items: seq[int]
    name: PyStr
    n: int
  Shelf = object
    bag: Bag
    tags: seq[float]
  Keeper = ref object
    bag: Bag

proc mkBag(k: int): Bag =
  result.n = k
  for i in 0 ..< k: result.items.add i * 10

proc bagCopy*(): seq[int] {.def.} =
  var a = Bag(items: @[1, 2], name: "a")
  var b = a
  b.items.add 3
  a.items[0] = 9
  result = a.items & b.items

proc bagResults*(k: int): int {.def.} =
  var total = 0
  for i in 0 ..< k:
    let b = mkBag(i)
    total += b.items.len + b.n
  total

proc shelfCopy*(): seq[float] {.def.} =
  var s = Shelf(bag: mkBag(2), tags: @[1.5])
  var t = s
  t.tags.add 2.5
  t.bag.items.add 7
  result = s.tags & t.tags
  result.add float(s.bag.items.len * 10 + t.bag.items.len)

proc bagArray*(): seq[int] {.def.} =
  var arr: array[2, Bag]
  arr[0] = mkBag(3)
  arr[1] = arr[0]
  arr[1].items.add 99
  var other = arr
  other[0].items.setLen 1
  result = arr[0].items & arr[1].items & other[0].items

proc bagKeeper*(): seq[int] {.def.} =
  let k = Keeper()
  k.bag = mkBag(2)
  k.bag.items.add 5
  let copy = k.bag
  k.bag.items.setLen 0
  result = copy.items
  result.add k.bag.items.len

proc tupleSeq*(): (int, int) {.def.} =
  var t: (seq[int], int)
  t[0].add 4
  var u = t
  u[0].add 5
  (t[0].len, u[0].len)

proc bagReset*(): int {.def.} =
  var b: Bag
  b.items.add 1
  b = Bag()
  b.items.len

proc bagMitems*(): seq[int] {.def.} =
  var b = mkBag(3)
  for x in b.items.mitems: x += 1
  b.items

var modBag: Bag
proc bagModule*(): int {.def.} =
  modBag = mkBag(4)
  modBag.items.len

# A module's seq: its items the module's while it is loaded; a `seq` of
# strings too, its strings its own
var tally: seq[int]
var seeded = @[3, 1, 2]
let fixedSeq = @[10, 20, 30]
var heard: seq[string]

proc tallyAdd*(x: int) {.def.} = tally.add x

proc tallySeen*(): seq[int] {.def.} = tally

proc tallySum*(): int {.def.} =
  for c in tally: result += c
  for s in seeded: result += s
  result += fixedSeq[1] + fixedSeq.len

proc reseed*(): seq[int] {.def.} =
  var local = @[7, 8]
  seeded = local
  local.add 9
  seeded[0] = 5
  seeded & local

proc tallyClear*() {.def.} = tally.setLen 0

proc hear*(s: string): int {.def.} =
  heard.add s
  heard.len

# `mitems` and `mpairs` of a seq, each item changed in place; and a tuple
# of seqs whose items are spelled unalike (`float`, `float64`): one type
proc mutated*(): (seq[int], seq[string], seq[float]) {.def.} =
  var a = @[1, 2, 3]
  for x in a.mitems: x *= 10
  var s = @["a", "b"]
  for i, x in s.mpairs: x.add $i
  var f = @[1.5, 2.5]
  for i, x in mpairs(f): x += float(i)
  (a, s, f)

# `x in xs` of an array or a seq of C values: system's `contains`, and the
# `find` it calls, compiled from their Nim.
const systemNames = ["windows", "macosx", "linux"]
const smallPrimes = [3, 5, 7]

proc knownSystem*(os: string): bool {.def.} =
  os in systemNames

proc otherSystem*(os: string): bool {.def.} =
  os.len > 0 and os notin systemNames

proc isSmallPrime*(n: int): bool {.def.} =
  n in smallPrimes

proc inStrings*(s: string; xs: seq[string]): bool {.def.} =
  s in xs

proc inFloats*(x: float; xs: seq[float]): bool {.def.} =
  x in xs and 0.5 notin xs

proc whereIn*(s: string; xs: seq[string]): int {.def.} =
  find(xs, s)

proc inFixed*(s: string): bool {.def.} =
  var arr: array[2, string]
  arr[0] = "x"
  arr[1] = s
  "y" in arr

# A variable named `items` or `pairs`, which hides the iterator of that
# name where Nim looks it up: Nim's of what is Nim's (a string's bytes),
# Python's of an object.
proc namedItems*(items: seq[string]): int {.def.} =
  for item in items: result += item.len

proc namedItemsStr*(items: string): int {.def.} =
  for c in items: result += 1

proc namedItemsObj*(items: PyObject): PyObject {.def.} =
  result = []
  for item in items: result.append(item)

proc namedItemsPyStr*(items: PyStr): int {.def.} =
  for c in items: result += 1

proc namedPairs*(pairs: seq[int]): int {.def.} =
  for i, x in pairs: result += i * x

proc namedPairsObj*(pairs: PyObject): PyObject {.def.} =
  result = []
  for a, b in pairs: result.append(b)

# An `if` whose branch is an empty `{}` or `@[]`, which has its type from
# the other branch: Nim's own.
proc pickedColor*(n: int; extra: bool): bool {.def.} =
  let c = Color(n)
  c in {red} + (if extra: {green} else: {})

proc sizedIf*(extra: bool): int {.def.} =
  let xs = (if extra: @[1, 2] else: @[])
  xs.len

# A loop in parentheses, `(for x in xs: f(x))`: Nim's statement, no
# generator expression of Python's.
proc parenLoop*(n: int): int {.def.} =
  (for i in 0 ..< n: result += i)

proc parenBlock*(xs: seq[int]): bool {.def.} =
  (block: (var bare = true; (for x in xs:
    if x > 2: bare = false); bare))

proc parenCount*(k: int): int {.def.} =
  7 + (block: (var xs: seq[string]; (for i in 0 ..< k: xs.add "it" & $i); xs.len))

proc parenObjects*(xs: PyObject): PyObject {.def.} =
  result = []
  (for x in xs: result.append(x))
