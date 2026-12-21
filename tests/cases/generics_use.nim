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
