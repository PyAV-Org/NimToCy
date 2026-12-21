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

# Nested array literals: each row its own braces in C's initializer.
proc grid*(): int {.def.} =
  let g = [[1, 2], [3, 4]]
  g[1][0] + g[0][1]

proc cube*(): int {.def.} =
  var c = [[[1, 2], [3, 4]], [[5, 6], [7, 8]]]
  c[1][0][1] = 60
  c[1][0][1] + c[0][1][0]

const gridTable = [[1.5, 2.5], [3.5, 4.5]]
proc fromGridTable*(i, j: int): float {.def.} = gridTable[i][j]

proc gridRows*(): seq[int] {.def.} =
  for r in [[1, 2], [3, 4]]:
    for x in r: result.add x

# An array sized by a member of C's enum: C's length, its value, not Nim's
# ordinal (here 0, of the one member Nim is told of; C's is 1)
type SendKind {.importc: "PySendResult", header: "Python.h".} = enum
  PYGEN_NEXT

type Sized = object
  items: array[PYGEN_NEXT, int64]
  tail: int64

proc sizedByC*(i: int): int64 {.def.} =
  var s = Sized(tail: 7)
  s.items[i] = 5
  s.tail

# `min`, `max` and `cmp` run their first argument before their second, as
# Nim does, where the second takes statements of its own
var mmCount: cint
proc mmBump(): cint =
  inc mmCount
  mmCount
proc mmSeen(o: PyObject): cint =
  discard len(o)
  mmCount
proc minMaxOrder*(o: PyObject): PyTuple {.def.} =
  mmCount = 0
  let lo = min(mmBump(), mmSeen(o))
  mmCount = 0
  let hi = max(mmBump(), mmSeen(o) * 10)
  mmCount = 0
  let c = cmp(mmBump(), mmSeen(o) + 1)
  (lo, hi, c)
proc minMaxOf*(a, b: float): PyTuple {.def.} =
  (min(a, b), min(b, a), max(a, b), max(b, a))
