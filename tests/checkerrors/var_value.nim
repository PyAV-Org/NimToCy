# A `var` parameter takes a variable, which the proc may change: as in Nim,
# not an item of a list, nor a value.
proc bump(acc: var PyObject; n: int): int =
  acc = acc + n
  n

proc twice(n: var cint) =
  n *= 2

proc misuse(xs: PyList): int {.def.} =
  discard bump(xs[0], 1)
  twice(cint(3))
  0
