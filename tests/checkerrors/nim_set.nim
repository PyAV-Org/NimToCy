# Nim's own set, `set[T]`, is no Python object: nothing makes one a `PySet`
# or a `PyObject`, and its members are of its type alone.
type Flag = enum fA, fB, fC

proc held(o: PyObject): PyObject = o

proc asSet*(): PySet {.def.} =
  let s = {fA, fC}
  let p: PySet = s
  p

proc asObject*(): PyObject {.def.} =
  let s = {fA, fC}
  held(s)

proc ofAnother*(k: cint): bool {.def.} =
  k in {fA, fB}
