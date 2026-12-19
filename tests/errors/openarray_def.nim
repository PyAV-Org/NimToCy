## A `def` proc's openArray parameter: Python calls it, and has no
## openArray (Nim's is a view of its caller's items).

proc total(xs: openArray[int]): int {.def.} =
  for x in xs: result += x
