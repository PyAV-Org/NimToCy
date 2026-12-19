## An openArray of Python objects (or of a class's, or of Nim's `string`s,
## whose seqs are Python's lists in nimc), which is not a pointer and a
## length.

proc count(xs: openArray[PyObject]): int = xs.len

proc use(b: seq[PyObject]): int {.def.} = count(b)
