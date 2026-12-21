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

# `C(f: v)`, Nim's: the object as `new(C)` makes it (no `=cinit`, no
# `=init`), then each field named, a base's too, in the order written
type
  Part* = ref object of RootObj
    size: cint
    label: PyStr
    extra: PyObject
    ratio: float
  Whole* {.noPythonNew.} = ref object of Part
    part: Part
    count: int
  Ran* = ref object of RootObj
    ran: bool
    n: cint

proc `=cinit`(self: Ran) = self.ran = true

proc partOf*(size: cint; label: PyStr): PyTuple {.def.} =
  let p = Part(size: size, label: label, ratio: 0.5)
  (p.size, p.label, p.extra, p.ratio)
proc wholeOf*(count: int): PyTuple {.def.} =
  let w = Whole(count: count, size: 2, label: "w", part: Part(size: 7, label: "in"))
  (w.count, w.size, w.label, w.part.size, w.part.label, w.extra)
proc wholeLater*(): PyTuple {.def.} =
  # (a field of a class that it does not name: assigned before any use)
  var w = Whole(count: 1, label: "x")
  w.part = Part(label: "late")
  (w.count, w.part.label)
proc ranOf*(): PyTuple {.def.} =
  let r = Ran(n: 3)
  (r.ran, r.n, new(Ran).ran, Ran().ran)
proc madePart*(label: PyStr): Part {.def.} = Part(label: label, extra: label)
proc labelOf*(p: Part): PyTuple {.def.} = (p.label, p.extra)
