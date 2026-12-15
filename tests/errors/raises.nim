type Box = ref object of RootObj
  n: int

proc parse(n: cint): cint {.raises: [ValueError].} =
  if n < 0:
    raise newException(ValueError, "negative")
  n

proc quiet(n: cint): cint {.raises: [].} =
  parse(n)

proc narrow(n: cint): cint {.raises: [KeyError].} =
  parse(n)

proc pythonCall(b: Box): cint {.raises: [].} =
  b.n = len(PyList())
  0

proc inferred(n: cint): cint =
  parse(n)

proc viaInferred(n: cint): cint {.raises: [].} =
  inferred(n)

proc reraised(n: cint): cint {.raises: [].} =
  try:
    result = parse(n)
  except ValueError:
    raise

proc wrongCatch(n: cint): cint {.raises: [].} =
  try:
    result = parse(n)
  except KeyError:
    result = 0

proc noexceptSpelling(): cint {.noexcept.} = 0

proc withErrorValue(): cint {.raises: [], exceptval: -1.} = 0

# Each of these may raise; the review found them passing.
type Holder = ref object of RootObj
  objects: PyDict
  level0: cint

proc pop(self: Holder; key: cint): PyObject = self.objects.pop(key)
proc quietPop(h: Holder): cint {.raises: [].} =
  discard h.pop(1)
  7

type Animal = ref object of RootObj
type Dog = ref object of Animal
method speak(self: Animal): cint {.base.} = 0
method speak(self: Dog): cint = raise newException(KeyError, "x")
proc dispatch(a: Animal): cint {.raises: [].} = a.speak()

proc tupleCatch(o: PyObject): cint {.raises: [].} =
  try:
    result = cint(len(o))
  except (KeyError, IndexError):
    result = -1

type Callback = proc (x: cint): cint {.cdecl.}
proc callIt(f: Callback): cint {.raises: [].} = f(1)

proc parenless(n: cint): cint {.raises: [].} = n.parse

proc unbox(o: PyObject): cint {.raises: [].} =
  let n: cint = o
  n

proc truth(o: PyObject): cint {.raises: [].} =
  if o:
    return 1
  0

proc unpack(o: PyObject): cint {.raises: [].} =
  let (a, b) = o
  0

proc listed(xs: PyList): cint {.raises: [].} =
  var ys = PyList()
  for x in xs: ys.add x
  0

proc level(self: Holder): cint {.def, property.} = self.level0
proc `level=`(self: Holder; value: cint) {.def.} =
  if value < 0:
    raise newException(ValueError, "negative")
  self.level0 = value
proc setLevel(h: Holder): cint {.raises: [].} =
  h.level = -1
  0

proc raiseArg(n: cint) {.raises: [KeyError].} =
  raise newException(KeyError, $parse(n))

proc override(self: Dog): cint {.raises: [ValueError].} = 0
method bark(self: Animal): cint {.base, raises: [KeyError].} = 0
method bark(self: Dog): cint {.raises: [ValueError].} = 0

# Found by a second review.
from py/config import LEVEL
proc pyName(): cint {.raises: [].} =
  let n: cint = LEVEL
  n

proc area(self: Holder): cint {.def, raises: [].} = 0
type Holder2 = ref object of Holder
proc area(self: Holder2): cint {.def.} = raise newException(ValueError, "x")

proc bumpLevel(h: Holder) {.raises: [].} =
  h.level += 1

type Narrow = proc (x: cint): cint {.cdecl, raises: [ValueError].}
proc keyed(x: cint): cint {.cdecl, raises: [KeyError].} = raise newException(KeyError, "k")
proc takeNarrow(f: Narrow): cint {.raises: [ValueError].} = f(1)
proc passKeyed(): cint {.raises: [ValueError].} = takeNarrow(keyed)

proc rangeOf(o: PyObject): cint {.raises: [].} =
  for i in 0 ..< o: result += 1

proc interrupted(): cint {.raises: [Exception].} =
  raise newException(KeyboardInterrupt, "")

proc callsDef(h: Holder): cint {.raises: [].} = h.size()
proc size(self: Holder): cint {.def.} = 0

proc cFail(x: cint): cint {.importc: "c_fail", header: "c.h", raises: [ValueError].}
