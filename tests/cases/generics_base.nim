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

# Generic procs of Python objects, strings and classes: an instance is a
# proc like another, of each list of type arguments
type
  Frame* = ref object of RootObj
    pts* {.public.}: int64
  VideoFrame* = ref object of Frame

proc firstOr*[T](xs: openArray[T]; default: T): T =
  discard noted()
  if xs.len > 0: xs[0] else: default

proc twice*[T](xs: seq[T]): seq[T] = xs & xs

proc swapped*[T](a, b: var T) =
  let t = a
  a = b
  b = t

proc made*[T: Frame](cls: typedesc[T]; pts: int64): T =
  result = T()
  result.pts = pts

proc shown*[T: PyObject](x: T): PyStr = PyStr($x)

proc localUse*(names: seq[string]; o: PyObject): (string, PyObject, seq[PyObject]) {.def.} =
  (firstOr(names, "none"), firstOr(@[o], nil), twice(@[o]))

proc same[T](x: T): T = x

proc sameOf*(o: PyObject; xs: seq[int]): (PyObject, int) {.def.} = (same(o), same(xs).len)

# A proc as a closure parameter's argument: the module's, or another's
proc applied*[T, R](xs: seq[T]; f: proc (x: T): R): seq[R] =
  for x in xs: result.add f(x)

proc doubled*(x: int): int = x * 2
