## `(for x in xs: e)` is Nim's, a loop in parentheses whose body is a
## statement: no generator expression of Python's, which Nim has not.
proc total(xs: PyList): PyObject {.def.} = sum((for x in xs: x))
