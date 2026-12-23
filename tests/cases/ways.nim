## Python's ways that the checker reads as Python does: methods that are
## declared below their use or in another module, unpacking, truthiness.
type Item* = ref object of RootObj
  count: cint
  data: ptr uint8

proc `=repr`(self: Item): PyStr {.def.} =
  # (`label` and `size` are declared below: an f-string's names count)
  &"<Item {self.label} of {self.size}>"

proc size(self: Item): cint {.def, property.} =
  self.count

proc label(self: Item): PyStr {.def, property.} =
  if self.count != 0: "some" else: "none"

proc grown(self: Item; by: cint): cint {.def.} =
  self.count + by

proc spanned(self: Item; a: cint = 1; b: cint = 10; c: cint = 100): cint {.def.} =
  a * 10000 + b * 100 + c

# (Python creates the class, and its methods' defaults, where its type is:
# the values they name are moved up to before it.)
const defaultStep: cint = 4
let defaultUnit = "steps"

proc unit(self: Item; s: PyStr = defaultUnit): PyStr {.def.} = s

proc stepped(self: Item; by: cint = defaultStep; extra: cint = 0): cint {.def.} =
  by * 10 + extra

proc first(self: Item): uint8 =
  self.data[0]

proc describe(self: Item; kwargs: PyKwargs): PyStr {.def.} =
  let name = kwargs.get("name") or "item"
  &"{name}: {self.size}"

proc total(pairs: PyObject): PyObject {.def.} =
  var count: PyInt = 0
  var sum: PyObject = count
  for name, (low, high) in pairs:
    sum += high - low
  let (a, b) = pairs[0][1]
  return sum + a - b

proc kind(x: auto): PyStr {.def.} =
  if x of PyInt:
    return "int"
  return "other"

proc truth(n: cint): PyBool {.def.} =
  return PyBool(n)

# What only a subclass has is there for an instance that the class is
# declared for: Python looks when it runs.
type Shape* = ref object of RootObj

type Square* = ref object of Shape
  side: cint

proc `=init`(self: Square; side: cint) {.def.} =
  self.side = side

proc area(self: Square): cint {.def.} =
  self.side * self.side

proc areaOf(shape: Shape): PyObject {.def.} =
  return shape.area()

# A C field (Python can't see it) is read through the class it is of: on
# the right of `shape of Square and`, as in an `if shape of Square:`
# branch, `shape` is a `Square`
proc bigSquare(shape: Shape): bool {.def.} =
  shape of Square and shape.side > 2

# A class that holds no Python objects is not the garbage collector's.
type Plain* = ref object of RootObj
  n*: cint

proc `=init`(self: Plain; n: cint = 0) {.def.} =
  self.n = n
