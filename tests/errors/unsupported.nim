proc f(x: var cint) =
  block outer:
    break inner

iterator it(): int = yield 1
proc f(p: ptr cint): ptr cint {.cpdef.} = p

proc discarded(x: cint): auto =
  if x == 0: 1 else: nil

proc joined(a: PyStr; b: PyStr): PyStr =
  var s = a + b
  s += "!"
  return s

proc joinedBytes(a: bytearray; b: PyBytes): bytearray =
  var s = a + b
  s += a
  return s

proc walrus(x: cint): cint =
  if (y := x) > 0: return y
  return 0

proc noValue(x: cint): cint =
  if (var z = x) > 0: return z
  return 0

type Holder {.pyclass.} = ref object

proc owner(self: Holder): PyStr {.def, property.} =
  ## Who holds it.
  ##
  ## :type: str | None
  return "me"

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

type Shape = ref object of RootObj
  sides: cint

proc area(self: Shape): cint {.cpdef.} = self.sides

type Square = ref object of Shape

proc grow(self: Shape) = self.sides += 1
proc grow(self: Square) = self.sides += 2

type Ratio {.importc: "Ratio", header: "ratio.h".} = object
  num: cint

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
proc byRefPy(x: var PyObject) = discard
proc byRefDef(x: var cint) {.def.} = discard
proc byRefCalls(n: cint) =
  let k = n
  byRef(3)
  byRef(n)
  byRef(k)

template twiceOf(x: untyped): untyped = x * 2
