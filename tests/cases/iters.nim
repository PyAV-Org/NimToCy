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
