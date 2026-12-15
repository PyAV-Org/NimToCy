## C's structs, enums and constants, and loops, called from Python.

type
  Pt* = object
    x, y: cint
  Color* = enum
    red, green, blue

const limit = 10
const scale: cint = 3

var calls: cint = 0

proc manhattan(a, b: Pt): cint {.raises: [].} =
  abs(a.x - b.x) + abs(a.y - b.y)

proc walk*(n: cint): cint {.def.} =
  ## The distance a walk of `n` steps covers, each to the next diagonal.
  var here = Pt(x: 0, y: 0)
  for i in 0 ..< n:
    let next = Pt(x: here.x + 1, y: here.y + scale)
    result += manhattan(here, next)
    here = next
  calls += 1

proc countDown*(n: cint): cint {.def.} =
  for i in countdown(n, 1):
    result = result * 2 + i

proc capped*(n: cint): cint {.def.} =
  if n > limit: limit else: n

proc hue*(c: cint): cint {.def.} =
  let color = Color(c)
  case color
  of red: 0
  of green: 120
  of blue: 240

proc callCount*(): cint {.def.} = calls

proc sumRow*(): cint {.def.} =
  var row: array[3, Pt]
  for i in 0 ..< 3:
    row[i].x = cint(i)
    row[i].y = cint(i * i)
  for p in row:
    result += p.x + p.y

var table: array[4, cint]
for i in 0 ..< 4:
  table[i] = cint(i * 10)
var total = table[3] + 1   # (after the loop, which it needs)

proc tableSum*(): cint {.def.} = table[1] + total

type div_t {.importc, header: "<stdlib.h>".} = object
  quot, rem: cint
proc c_div(a, b: cint): div_t {.importc: "div", header: "<stdlib.h>".}

proc divide*(a, b: cint): (cint, cint) {.def.} =
  let d = c_div(a, b)
  (d.quot, d.rem)

proc swapped*(p: (cint, float)): (float, cint) {.def.} = (p[1], p[0])

proc pairSum*(): cint {.def.} =
  let (q, r) = divide(17, 5)
  q * 10 + r

proc weighted*(): cint {.def.} =
  var w: array[3, cint] = [cint(5), 6, 7]
  for i, x in w:
    result += cint(i) * x

proc stepped*(n: cint): cint {.def.} =
  for i in range(n, 0, -2):
    result = result * 10 + i

when limit > 5:
  table[0] = 5
else:
  table[0] = 6

proc first*(): cint {.def.} = table[0]
