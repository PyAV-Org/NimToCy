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
  if self.count: "some" else: "none"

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
