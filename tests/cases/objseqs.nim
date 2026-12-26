## A `seq` of Python objects is Nim's: a length and a buffer of
## references, each the seq's own, copied with it; a list only where it
## meets Python.

type
  Node* = ref object of RootObj
    name {.public.}: string
    kids: seq[Node]
  Pair = object
    objs: seq[PyObject]
    n: int

proc made*(a, b: PyObject): seq[PyObject] {.def.} =
  result = @[a, b]
  result.add a
  result.insert(b, 0)

proc edited*(xs: seq[PyObject]): seq[PyObject] {.def.} =
  var ys = xs
  ys.delete(0)
  ys.del(0)
  ys[0] = "first"
  ys.add 7
  ys.setLen(ys.len + 1)
  ys

proc copied*(xs: seq[PyObject]): (seq[PyObject], seq[PyObject]) {.def.} =
  var a = xs
  let b = a
  a.add nil
  a[0] = 0
  (a, b)

proc walked*(xs: seq[PyObject]): (int, seq[PyObject], seq[PyObject]) {.def.} =
  var count = 0
  var odd: seq[PyObject]
  for i, x in xs:
    if i mod 2 == 1: odd.add x
    count += 1
  var ys = xs
  for y in ys.mitems: y = "m"
  (count, odd, ys)

proc sliced*(xs: seq[PyObject]): (seq[PyObject], seq[PyObject]) {.def.} =
  (xs[1 .. ^2], xs & xs[0 ..< 1])

proc compared*(xs, ys: seq[PyObject]; v: PyObject): (bool, bool, string) {.def.} =
  (xs == ys, v in xs, $xs)

proc fresh*(n: int): seq[PyObject] {.def.} =
  result = newSeq[PyObject](n)
  result[^1] = "end"

proc strs*(xs: seq[PyStr]): seq[PyStr] {.def.} =
  result = xs
  result.add "z"

proc nested*(xss: seq[seq[PyObject]]): seq[seq[PyObject]] {.def.} =
  result = xss
  result[0].add "in"
  var none: seq[PyObject]
  none.add nil
  result.add none

proc paired*(xs: seq[PyObject]): (seq[PyObject], int) {.def.} =
  var p = Pair(objs: xs, n: xs.len)
  let q = p
  p.objs.add "p"
  (q.objs & p.objs, q.n)

proc tree*(): Node {.def.} =
  result = Node()
  result.name = "root"
  let kid = Node()
  kid.name = "kid"
  result.kids.add kid
  kid.kids.add result   # a cycle, which the GC breaks

proc kidNames*(n: Node): seq[string] {.def.} =
  for k in n.kids: result.add k.name

proc plainSeq(x: PyObject): seq[PyObject] =
  result = @[x]
  result.add x

proc viaPlain*(x: PyObject): seq[PyObject] {.def.} = plainSeq(x)

proc asList*(x: PyObject): PyList {.def.} = @[x, x]

# an openArray of objects: a view of a seq's or an array's references
proc firstAndCount(xs: openArray[PyObject]): (PyObject, int) =
  var n = 0
  for x in xs:
    if x != nil: n += 1
  (xs[0], n)

proc blank(xs: var openArray[PyObject]) =
  for x in xs.mitems: x = nil
  xs[0] = "b"

proc viewed*(xs: seq[PyObject]): (PyObject, int, seq[PyObject], PyObject) {.def.} =
  let (f, n) = firstAndCount(xs)
  var ys = xs
  blank(ys)
  var arr: array[2, PyObject]
  arr[0] = "a"
  (f, n, ys, firstAndCount(arr.toOpenArray(1, 1))[0])

# a loop that unpacks each tuple: its fields, lent (nothing copied)
proc joined(xs: varargs[(string, PyObject)]): (string, seq[PyObject]) =
  for name, o in xs.items:
    result[0].add name
    result[1].add o

proc tripled(names: var string; objs: var seq[PyObject]; a: PyObject) =
  var triples: array[2, (int, string, PyObject)]
  triples[0] = (1, "a", nil)
  triples[1] = (2, "b", a)
  for i, s, o in triples.items:
    names.add $i & s
    if o != nil: objs.add o

proc unpacked*(a, b: PyObject): (string, seq[PyObject]) {.def.} =
  var (names, objs) = joined(("x", a), ("yz", b))
  tripled(names, objs, a)
  (names, objs)

# a slice of `*args`: a seq of its items
proc pairsOf*(nodes: varargs[PyObject]): seq[PyObject] {.def.} =
  let rest = nodes[1..^1]
  for i, b in rest:
    result.add nodes[i]
    result.add b

# A seq of objects that hold Python objects: each item's are the seq's
# own, copied and given back with it.
type Named = object
  name: PyStr

proc names*(): int {.def.} =
  var ns = @[Named(name: "a")]
  ns.len

proc keptName*(o: PyStr; n: int): PyStr {.def.} =
  var ns: seq[Named]
  for i in 0 ..< n: ns.add Named(name: o)
  var ms = ns
  ms.setLen(n div 2)
  ns.delete(0)
  ns[^1].name

type Counted = object
  n: int

proc bumped*(k: int): int {.def.} =
  ## `for (a, b) in s.mitems`, and `for (a, b) in s`: Nim's, of a seq of
  ## tuples, each item's fields named (and the first loop's, the items
  ## themselves).
  var cs = @[("a", Counted(n: 1)), ("bc", Counted(n: k))]
  for (name, c) in cs.mitems:
    c.n += name.len
  for (name, c) in cs:
    result += c.n * 10 + name.len
  for i, (name, c) in cs:
    result += i * 1000 + c.n
  for i, (name, c) in cs.mpairs:
    c.n += i
  result += cs[1][1].n * 100000

# `xs[^1]` of a seq of objects: the seq's own item, read and assigned (not
# of a list converted from it).
type
  BackNode = ref object
    n: int
  BackLeaf = ref object of RootObj
    n: int

proc lastTwo*(k: int): int {.def.} =
  var path: seq[BackNode]
  for i in 0 ..< k: path.add BackNode(n: i)
  path[^1].n * 10 + path[^2].n

proc lastLeaf*(k: int): int {.def.} =
  var path: seq[BackLeaf]
  for i in 0 ..< k: path.add BackLeaf(n: i)
  path[^1] = BackLeaf(n: 9)
  path[^2].n += 5
  path[^1].n * 10 + path[^2].n

proc lastOfParam(path: seq[BackNode]): int = path[^1].n
proc lastViaParam*(k: int): int {.def.} =
  var path: seq[BackNode]
  for i in 0 ..< k: path.add BackNode(n: i)
  lastOfParam(path)

proc swapEnds*(k: int): int {.def.} =
  var path: seq[BackLeaf]
  for i in 0 ..< k: path.add BackLeaf(n: i)
  let last = path[^1]
  path[^1] = path[0]
  path[0] = last
  path[0].n * 100 + path[^1].n * 10 + path.len

# A seq's literal of objects that hold strings and seqs: the seq's own
# copies of them, which it frees (and a variable's copy of an item, its).
type Plain = object
  name: string
  w: float
  tags: seq[string]

proc plains*(k: int): string {.def.} =
  var all = @[Plain(name: "c", w: float(k)),
              Plain(name: "r", w: 2.0, tags: @["a", "b"])]
  var copy = all[1]
  copy.tags.add "c"
  copy.name.add "2"
  all.add copy
  var s = ""
  for sh in all:
    s.add sh.name & ":" & $int(sh.w) & ":" & $sh.tags.len & ";"
  s

proc pairsLit*(k: int): string {.def.} =
  var all = @[("a", @[k]), ("b", @[k, k + 1])]
  all[0][0].add "!"
  all.add ("c", @[])
  var s = ""
  for (name, xs) in all: s.add name & $xs.len
  s
