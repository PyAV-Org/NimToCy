## Python classes, further: class attributes, properties, several bases,
## `super()`, `=del`, a decorator, a base of Python's modules, static and
## class methods, an `items` iterator, and `=init_subclass`.
from py/collections import OrderedDict
from py/functools import total_ordering

type
  Shape* {.pyclass.} = ref object
    sides: PyInt = 0
    label: PyStr = "shape"
    made: PyInt = 0

proc `=init`(self: Shape) =
  self.made = 1

proc `=init_subclass`(cls: typedesc[Shape]; sides: PyInt = 0) =
  cls.sides = sides

proc describe(self: Shape): PyStr = self.label & "/" & $self.sides

proc unit(_: typedesc[Shape]): PyInt = 1

proc named(cls: typedesc[Shape]; label: PyStr): Shape {.classmethod.} =
  result = cls()
  result.label = label

type
  Mixin* {.pyclass.} = ref object
    tag: PyStr = "mixed"

proc tagged(self: Mixin): PyStr = "<" & self.tag & ">"

type
  Square* {.pyclass, bases: [Mixin].} = ref object of Shape
    side: cdouble

proc `=init`(self: Square; side: cdouble = 1.0) =
  discard super().`=init`()
  self.side = side

proc area(self: Square): cdouble {.property.} = self.side * self.side

proc `area=`(self: Square; v: cdouble) {.property.} =
  self.side = v / self.side

proc describe(self: Square): PyStr =
  "square " & super().describe()

type
  Bag* {.pyclass.} = ref object
    things: PyList

iterator items(self: Bag): PyObject =
  for x in self.things:
    yield x

var freed: int = 0

proc `=del`(self: Bag) =
  freed += 1

proc freedCount*(): int {.def.} = freed

type
  Ranked* {.pyclass, decorator: total_ordering.} = ref object
    rank: int

proc `=init`(self: Ranked; rank: int) =
  self.rank = rank

proc `=eq`(self: Ranked; other: Ranked): bool = self.rank == other.rank

proc `=lt`(self: Ranked; other: Ranked): bool = self.rank < other.rank

type
  Ordered* {.pyclass.} = ref object of OrderedDict

proc firstKey(self: Ordered): PyObject =
  for k in self.keys():
    return k
  return nil

proc squareArea*(side: cdouble): cdouble {.def.} = Square(side).area

proc bagTotal*(b: Bag): int {.def.} =
  for x in b:
    result += x
