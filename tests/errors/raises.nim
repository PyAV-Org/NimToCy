# What Python may raise, which Nim's checker does not see: a proc that
# lists what it raises, and not `Exception`, must catch it. (What Nim sees
# raised, its checker tells: see checkerrors/raises_nim.nim.)
type Box = ref object of RootObj
  n: int

proc parse(n: cint): cint {.raises: [ValueError].} =
  if n < 0:
    raise newException(ValueError, "negative")
  n

proc pythonCall(b: Box): cint {.raises: [].} =
  b.n = len(PyList())
  0

type Holder = ref object of RootObj
  objects: PyDict
  level0: cint

proc pop(self: Holder; key: cint): PyObject = self.objects.pop(key)
proc quietPop(h: Holder): cint {.raises: [].} =
  discard h.pop(1)
  7

proc tupleCatch(o: PyObject): cint {.raises: [].} =
  try:
    result = cint(len(o))
  except (KeyError, IndexError):
    result = -1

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
  for x in xs: discard x
  0

proc built(): cint {.raises: [].} =
  var ys = PyList()
  0

proc level(self: Holder): cint {.def, property.} = self.level0
proc `level=`(self: Holder; value: cint) {.def.} =
  self.level0 = cint(len(self.objects))
proc setLevel(h: Holder): cint {.raises: [].} =
  h.level = -1
  0

proc raiseArg(n: cint) {.raises: [KeyError, ValueError].} =
  raise newException(KeyError, $parse(n) & $n.toPy)

# (whatever the module's own procs call, however indirectly)
proc indirect(h: Holder): cint = quietPop(h) + h.pop(2).toCint
proc viaIndirect(h: Holder): cint {.raises: [ValueError].} = indirect(h)

import py/config
proc pyName(): cint {.raises: [].} =
  let n: cint = config.LEVEL
  n

proc rangeOf(o: PyObject): cint {.raises: [].} =
  for i in 0 ..< o: result += 1

# caught: none of these is told
proc caughtAll(o: PyObject): cint {.raises: [].} =
  try:
    result = cint(len(o))
  except CatchableError:
    result = -1
proc caughtBare(o: PyObject): cint {.raises: [].} =
  try:
    result = cint(len(o))
  except:
    result = -1
proc listsAll(o: PyObject): cint {.raises: [Exception].} = cint(len(o))
proc cOnly(n: cint): cint {.raises: [].} = abs(n * 2)

proc cFail(x: cint): cint {.importc: "c_fail", header: "c.h", raises: [ValueError].}
