# A default value that Python would make once, as the function is defined,
# where Nim makes it at each call.
var calls = 0
proc tick(): int =
  inc calls
  calls

proc counted*(n: int = tick()): int {.def.} = n
proc listed*(xs: PyList = PyList([])): PyList {.def.} = xs
proc converted*(n: cint = cint(3)): int {.def.} = int(n)   # (a conversion: fine)
