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

# `Base(x)` and `Derived(x)` of a class: Nim's conversions, the object
# itself (checked going down; nil passes), not a call of the class
type
  Piece* = ref object of RootObj
    tag* {.public.}: PyObject
  Block* = ref object of Piece

proc newBlock*(): Block {.def.} = Block()
proc newPiece*(): Piece {.def.} = Piece()
proc converted*(s: Block; p: Piece): PyTuple {.def.} =
  var a: Piece = p
  var b: Block = s
  (a, b) = (Piece(b), Block(a))
  (a, b)
proc narrowed*(p: Piece): Block {.def.} = Block(p)
proc noPiece*(): OrNone[Block] {.def.} =
  let p: OrNone[Piece] = nil
  Block(p)
