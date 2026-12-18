# Expressions the old translator turned down, which Nim compiles as it
# reads them: `round`'s places as an expression, an `auto` proc's last
# literal, a declaration inside an expression of two names (or one the
# expression does not use), `when declared(...)` and `compiles(...)`, and
# a signed integer compared with an unsigned one or with an enum.
import std/math

type Color = enum
  Red, Green, Blue

proc roundTo*(x: float; n: int): float {.def.} = round(x, n + 1)

proc three(): auto = 3
proc callsThree*(): int {.def.} = three()

proc same*(x: PyObject): bool {.def.} = (var a, b = x; a == b)
proc seven*(x: PyObject): int {.def.} = (var y = x; 7)

proc helper(): int = 1
proc hasHelper*(): int {.def.} =
  when declared(helper): 1 else: 2
proc hasMissing*(): int {.def.} =
  when declared(missingName): 1 else: 2
proc adds*(): int {.def.} =
  when compiles(helper() + 1): 1 else: 2

proc below*(n: cint; u: cuint): bool {.def.} = n < u
proc atLeast*(z: csize_t; s: Py_ssize_t): bool {.def.} = z >= s
proc smaller*(n: cint; b: uint8): bool {.def.} = n < b
proc isGreen*(k: cint): bool {.def.} =
  let c = Green
  c == k
