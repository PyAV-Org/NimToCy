# `(a, b) = value` assigns variables that exist, as in Nim: one never
# declared is an error, not a new name as in Python
proc f(c: bool, t: PyTuple): PyObject {.def.} =
  var a: PyObject
  if c:
    (a, b) = t
  a
