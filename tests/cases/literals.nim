## Python's literals and statements that the checker reads as Python does:
## lists, sets and dicts of any values, comprehensions, `is`, a call whose
## result is left unused, `raise ... from`, unions.
import py/warnings

type Shelf* = ref object of RootObj
  names: PyListOf[PyStr]
  extra: PyUnion[PyStr, PyInt, NoneType]

let KNOWN = {"a", "b", "c"}

proc `=init`(self: Shelf; extra: PyUnion[PyStr, PyInt, NoneType] = nil) {.def.} =
  self.names = []
  self.extra = extra

proc add(self: Shelf; name: PyStr) {.def.} =
  if name notin KNOWN:
    warnings.warn("unknown name")
  self.names.append(name)

proc known(self: Shelf): PyList {.def.} =
  var kept = PyList()
  for name in self.names:
    if name in KNOWN: kept.add name
  kept

proc lengths(self: Shelf): PyDict {.def.} =
  result = PyDict()
  for name in self.names: result[name] = len(name)

proc total(self: Shelf): PyObject {.def.} =
  var each = PyList()
  for name in self.names: each.add len(name)
  sum(each)

proc mixed(self: Shelf): PyList {.def.} =
  return [1, "two", self.extra, (3, "four")]

proc table(self: Shelf): PyDict {.def.} =
  return {"count": len(self.names), "extra": self.extra}

proc same(a: auto; b: auto): PyBool {.def.} =
  if a is nil:
    return b is nil
  return a is b and a isnot nil

proc must(self: Shelf; name: PyStr): PyStr {.def.} =
  try:
    return self.names[self.names.index(name)]
  except ValueError:
    raise KeyError(name) from nil

proc grid(n: cint): PyDict {.def.} =
  let cells = PyDict()
  for y in range(n):
    for x in range(n):
      cells[y, x] = y * n + x
  return cells

# a bytes literal that ends in a backslash: Nim's raw literal holds it
proc backslashed*(): PyBytes {.def.} =
  b"abc\"
