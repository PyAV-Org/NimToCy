## A proc whose result is an array of Python objects: their references
## aren't passed back yet.

proc objs(x: PyObject): array[2, PyObject] =
  result[0] = x

proc use*(x: PyObject): PyObject {.def.} = objs(x)[0]
