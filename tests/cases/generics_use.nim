## Another module's generic procs, of this one's types: instances here.
import generics_base

type Level = enum low, mid, high

proc clampedLevel(x: int16): int16 = clamped(x, -5'i16, 5'i16)

proc use*(x: int): PyList {.def.} =
  result = PyList()
  result.add int(clampedLevel(int16(x)))
  result.add clamped(float(x), 0.0, 2.5)
  result.add total([150, x, 50])
  result.add total(@[0.5'f32, -1.0'f32])
  result.add clamped(x, 0, 10)
  result.add ord(max(low, high))

# (the base's generics of Python objects, strings and classes, instances
# here: of this module's class too)
type Sub = ref object of VideoFrame

proc objUse*(f: VideoFrame; s: PyStr): (string, PyStr, VideoFrame, (string, string), seq[PyStr], PyStr, int64) {.def.} =
  var a = "x"
  var b = "y"
  swapped(a, b)
  let sub = made(Sub, 9)
  (firstOr(newSeq[string](), "none"), firstOr(@[s], PyStr("")), made(VideoFrame, 7),
   (a, b), twice(@[s]), shown(f), sub.pts)

proc named(x: int): string = "n" & $x
proc boxed(x: int): PyObject = toPy(x + 1)
proc checked(x: int): int =
  if x < 0: raise newException(ValueError, "negative: " & $x)
  x
proc each(xs: seq[int]; f: proc (x: int)) =
  for x in xs: f(x)
var seen = 0
proc saw(x: int) = seen += x

proc procArgs*(xs: seq[int]): (seq[int], seq[string], seq[PyObject], seq[int], int) {.def.} =
  seen = 0
  each(xs, saw)
  (applied(xs, doubled), applied(xs, named), xs.applied(boxed), applied(xs, checked), seen)
