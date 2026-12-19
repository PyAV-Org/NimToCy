## Generic procs that another module uses: it writes their instances of
## its own (`generics_use`), which call this module's procs and read its
## variables, those it does not export too.

var calls = 0   # (not exported: an instance of another module's counts)
var weight: int = 1

proc noted(): int =
  inc calls
  calls

proc clamped*[T: SomeNumber](x, lo, hi: T): T =
  discard noted()
  if x < lo: lo elif x > hi: hi else: x

proc total*[T](xs: openArray[T]): T =
  for x in xs: result += clamped(x, T(0), T(100)) * T(weight)

proc callCount*(): int {.def.} = calls

proc own*(x: int): int {.def.} = clamped(x, 0, 10)
