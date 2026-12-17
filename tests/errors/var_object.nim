# A `var` parameter of a Python type: a cdef proc's, given a variable or a
# field, in a call that is a statement or the whole value of one
proc bump(acc: var PyObject; n: int): int =
  acc = acc + n
  n

proc fromPython(acc: var PyObject) {.def.} =
  acc = 1

proc misuse(xs: PyList): int {.def.} =
  var total: PyObject = 0
  if bump(total, 1) > 0:
    result = 1
  result += bump(total, 2)
  discard bump(xs[0], 1)

proc both(a, b: var PyObject) =
  a = b

proc twice(): PyObject {.def.} =
  var x: PyObject = 1
  both(x, x)
  x

proc late(acc: var PyObject): int =
  try:
    acc = 1
    return 5
  finally:
    acc = 2
