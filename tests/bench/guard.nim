## What `nimble test` times, built by the C backend and by Cython, to
## catch the C backend falling behind (see guard_run.py). Each proc is a
## path that was once slower than Cython's.

type Point* = ref object of RootObj
  x: float
  y: float
  label: PyObject

method norm2(self: Point): float {.cpdef, base.} =
  self.x * self.x + self.y * self.y
proc pyNorm2(self: Point): float {.def.} = self.x * self.x + self.y * self.y
proc scaled(self: Point; k: float): float {.def.} = self.x * k
proc norm2p(self: Point): float {.def, property.} =
  self.x * self.x + self.y * self.y

proc makePoint(x, y: float): Point {.def.} =
  result = Point()
  result.x = x
  result.y = y
  result.label = "p"

# A class with no Python objects, made and returned (PyAV's time_base)
type Ratio* = ref object of RootObj
  num, den: cint

proc makeRatio(num, den: cint): Ratio {.def.} =
  let r = Ratio()
  r.num = num
  r.den = den
  return r

# made without `=init`, and a time of C numbers (PyAV's from_avrational,
# Frame.time)
proc rawRatios(n: int): int {.def.} =
  for i in 0 ..< n:
    let r = Ratio.`=new`(Ratio)
    r.num = cint(i)
    result += r.num

proc seconds(self: Ratio): PyFloat {.def, property.} =
  PyFloat(self.num) * 1001 / self.den

# A base that takes any arguments, and a subclass (PyAV's VideoFrame)
type Frm* = ref object of RootObj
  w, h: cint

proc `=cinit`(self: Frm; args: varargs[PyObject]; kwargs: PyKwargs) =
  self.w = 0

type VFrm* = ref object of Frm
  fmt: PyObject

proc `=cinit`(self: VFrm; width, height: PyObject = 0;
    format: PyObject = "yuv420p") =
  self.w = cint(width)
  self.h = cint(height)
  self.fmt = format

# A field read through a field (PyAV's assertOpen)
type Holder* = ref object of RootObj
  point: OrNone[Point]

proc makeHolder(p: Point): Holder {.def.} =
  result = Holder()
  result.point = p

proc fieldOfField(h: Holder; n: int): float {.def.} =
  for i in 0 ..< n:
    if h.point == nil or h.point.label == nil:
      return -1.0
    result += h.point.x

proc intLoop(n: int): int {.def.} =
  for i in 0 ..< n:
    result += i * 3 mod 7

proc listBuild(n: int): PyList {.def.} =
  result = PyList()
  for i in 0 ..< n:
    result.add i

proc dictContains(d: PyDict; n: int): int {.def.} =
  for i in 0 ..< n:
    if i in d: result += 1

proc cpdefCalls(p: Point; n: int): float {.def.} =
  for i in 0 ..< n:
    result += p.norm2()

proc defCalls(p: Point; n: int): float {.def.} =
  for i in 0 ..< n:
    result += p.pyNorm2()

proc propReads(p: Point; n: int): float {.def.} =
  for i in 0 ..< n:
    result += p.norm2p

proc objArith(n: int): PyObject {.def.} =
  var o: PyObject = 0
  for i in 0 ..< n:
    o = o + 1
  o

proc newPoints(n: int): float {.def.} =
  for i in 0 ..< n:
    let p = Point()
    p.x = float(i)
    result += p.x

proc constTuples(n: int): int {.def.} =
  for i in 0 ..< n:
    let t = ("gray", "rgb24", "yuv420p")
    result += len(t)

proc excLoop(n: int): int {.def.} =
  for i in 0 ..< n:
    try:
      if i mod 2 == 0:
        raise newException(ValueError, "x")
      result += 1
    except ValueError:
      result += 2

# (raised two procs down, and out of the `def` to Python: a traceback's
# entry for each)
proc failing(x: int): int =
  if x > 0: raise newException(ValueError, "x")
  x

proc failingOut(x: int): int {.def.} = failing(x) + 1

proc strFormat(n: int): int {.def.} =
  for i in 0 ..< n:
    let s = $i & "-" & $(i * 2)
    result += len(s)

proc cname(i: int): cstring =
  if i mod 3 == 0: nil else: "name"

proc cstrOr(n: int): int {.def.} =
  for i in 0 ..< n:
    let s: PyObject = cname(i) or PyBytes("")
    result += len(s)
