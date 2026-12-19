## An instance of a generic proc of Python objects (a class's, a str's
## too), whose references nimc does not count in one yet.

proc same[T](x: T): T = x

proc use*(o: PyObject): PyObject {.def.} =
  same(o)
