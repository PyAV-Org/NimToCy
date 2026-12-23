## Only a Python object is a condition by its truth: what is Nim's or C's
## is one as in Nim, a `bool` (`x != 0`, `x != nil`, `x.len > 0`).

proc f*(x: ptr cint): int {.def.} =
  if x: return 1
  0
