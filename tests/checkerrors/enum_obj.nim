# `and`, `or` and `xor` of a Python object and an enum: Nim has none
type Props {.anonymous.} = enum
  PROP_A = 1
  PROP_B = 2

proc flags(xs: PyList): cint {.def.} =
  for x in xs:
    if PyBool(x and PROP_A): result += 1
    if PyBool(PROP_B or x): result += 2

proc declared(o: PyObject): PyObject {.def.} = o xor PROP_A
