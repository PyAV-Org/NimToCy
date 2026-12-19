## An instance of a generic proc whose type argument is a seq: of C
## values only, for now.

proc same[T](x: T): T = x

proc use*(xs: seq[int]): int {.def.} =
  same(xs).len
