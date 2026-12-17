## A class's `items` iterator: Python's `__iter__`, a generator.

var closed: cint = 0

type
  Shelf* = ref object of RootObj
    stock: PyList
    n {.readonly.}: cint

proc `=cinit`(self: Shelf) =
  self.stock = PyList()

proc put*(self: Shelf; x: PyObject) {.def.} =
  self.stock.add x
  self.n += 1

iterator items(self: Shelf): PyObject =
  for x in self.stock:
    if x == nil:
      continue
    yield x

type Counted* = ref object of RootObj
  upto: cint

proc `=init`(self: Counted; upto: cint) =
  self.upto = upto

iterator items(self: Counted): cint =
  var i: cint = 0
  try:
    while i < self.upto:
      if i == 13:
        raise ValueError("unlucky")
      yield i * i
      i += 1
    for j in 1 .. 2:
      yield cint(-j)
  finally:
    closed += 1

proc total*(c: Counted): int {.def.} =
  for x in c:
    result += x

proc firsts*(s: Shelf): PyList {.def.} =
  result = PyList()
  for x in s:
    result.add x

proc closings*(): cint {.def.} = closed

# a module's own iterator (not Python's to call): a generator, which a
# loop of the module's runs
iterator upTo(n: int): int =
  var i = 0
  while i < n:
    yield i
    inc i

proc upToSum*(n: int): int {.def.} =
  for x in upTo(n): result += x

# a named argument after one left out: the left-out one's default
proc scaled(a: int; b = 2; c = 3): int = a + b * c

proc skipped*(a: int): PyTuple {.def.} =
  (scaled(a), scaled(a, c = 1), scaled(a, b = 0))

# `let (q, r) = f()` of C values: typed as Nim types them
proc divm(a, b: int): (int, int) = (a div b, a mod b)

proc unpacked*(n: int): int {.def.} =
  let (q, r) = divm(n, 7)
  q * 10 + r + abs(q - 100)
