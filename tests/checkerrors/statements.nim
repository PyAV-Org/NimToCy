## Mistakes in statements, which the translator reported itself and Nim's
## check now finds: a label no block has, Python's `+` of strings and
## `:=`, a value thrown away, a name of a block that has ended, and a
## change of what is immutable.

proc labels(x: var cint) =
  block outer:
    break inner

proc joined(a: PyStr; b: PyStr): PyStr =
  var s = a + b
  s += "!"
  return s

proc joinedBytes(a: bytearray; b: PyBytes): bytearray =
  var s = a + b
  s += a

proc walrus(x: cint): cint =
  if (y := x) > 0: return y
  return 0

proc count(x: cint): cint = x + 1

proc bump(x: cint): cint {.discardable.} = x + 1

proc dropped(x: cint) =
  count(x)
  discard count(x)
  bump(x)
  x + 1

proc scoped(x: cint): cint =
  if x > 0:
    var y = x
  else:
    y = 0
  releaseGil:
    var z = x
  for i in 0 ..< 3:
    discard
  y + z + i

type Ratio {.importc: "Ratio", header: "ratio.h".} = object
  num: cint

type Shape = ref object of RootObj
  sides: cint

proc params(x: cint; r: Ratio; p: ptr Ratio; s: Shape; text: string): cint =
  x = 1
  x += 2
  inc x
  r.num = 3
  p.num = 4
  s.sides = 5
  text.add "!"
  var y = x
  y += 1
  return y

proc locals(a: cint): cint =
  let x = a + 1
  x = 3
  for i in 0 ..< 3:
    i += 1
  return x

proc byRef(x: var cint) = x += 1
proc byRefCalls(n: cint) =
  let k = n
  byRef(3)
  byRef(n)
  byRef(k)
