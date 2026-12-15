## Procs of C's numbers, called from Python.

proc square(x: cint): cint {.raises: [].} = x * x

proc sumSquares*(n: cint): int64 {.def.} =
  var i: cint = 0
  while i < n:
    result += int64(square(i))
    i += 1

proc clampByte*(x: cint): uint8 {.def.} =
  if x < 0:
    return 0
  elif x > 255:
    return 255
  return uint8(x)

proc mean*(a, b: float): float {.def.} = (a + b) / 2.0

proc both*(a, b: bool): bool {.def.} = a and b

proc scaled*(x: int64; k: cint = 3): int64 {.def.} = x * k

proc nothing*(x: cint) {.def.} = discard x
