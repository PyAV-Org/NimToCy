## Classes as values: to Python a class is called, read and passed around.
from py/`enum` import IntEnum
from py/fractions import Fraction

type Mode {.pyclass.} = ref object of IntEnum
  FAST = 1
  SLOW {.annotation: "takes its time".} = 2

type Shape {.pyclass.} = ref object
  sides: PyInt

proc half(x: Fraction): Fraction {.def.} =
  return Fraction(1, 2) * x

proc pick(name: PyStr): Mode {.def.} =
  if name == "fast":
    return Mode.FAST
  return Mode[name]

proc kinds(): PyTuple {.def.} =
  return ("mode", Mode, Shape)

proc isMode(x: PyObject): bool {.def.} =
  return isinstance(x, Mode) or x of Shape

proc make(sides: PyInt): Shape {.def.} =
  return Shape(sides)
