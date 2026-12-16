import priv/gadget
from priv/gadget import Gadget

type Base = ref object of RootObj
method speak(self: Base) {.base.} = discard
type Sub = ref object of Base
proc speak(self: Sub) = discard

proc wipe(fd: cint) = discard

proc use(g: Gadget) =
  g.polish()
  g.wipe()

type Shown = ref object of RootObj
  n: int
method `=repr`(self: Shown): PyStr {.base.} = "Shown"
method `$`(self: Shown): PyStr {.base.} = "shown"
method len(self: Shown): int {.base.} = 0
method `=init`(self: Shown) {.base.} = discard

type Twice = ref object of RootObj
  n: int

proc size(self: Twice): int {.def.} = self.n
proc size(self: Twice; scale: int): int {.def.} = self.n * scale
proc to_text(self: Twice): PyStr {.def.} = "t"
proc toText(self: Twice): PyStr {.def.} = "T"
proc level(self: Twice): int {.def, property.} = self.n
proc `level=`(self: Twice; value: int) {.def.} = self.n = value
proc pages(self: Twice): int {.def, exportc: "pages1".} = 1
proc pages(self: Twice; x: int): int {.def, exportc: "pages2".} = 2
proc n(self: Twice): int {.def.} = 1
proc `depth=`(self: Twice; v: int) {.def.} = discard
proc `[]`(self: Twice; i: int): int = 1
proc `[]`(self: Twice; i: PyStr): int = 2

type Shape2 = ref object of RootObj
type Square2 = ref object of Shape2
method to_text(self: Shape2): int {.base.} = 1
method toText(self: Square2): int = 2

# fine: closures are no members, distinct exportc names, a getter and setter
proc counted(t: Twice): int =
  iterator walk(self: Twice): int =
    yield 1
  for x in walk(t): result += x
proc counted2(t: Twice): int =
  iterator walk(self: Twice): int =
    yield 2
  for x in walk(t): result += x
proc first(self: Twice): int {.def, exportc: "as_text".} = 1
proc second(self: Twice): int {.def, exportc: "asText".} = 2
proc tell(self: Twice): int {.importc: "twice_tell", header: "twice.h".}

# Cython allows a final cpdef method only in a final class.
type Opened = ref object of RootObj
method reset(self: Opened) {.cpdef, final.} = discard
type Closed {.final.} = ref object of RootObj
method reset(self: Closed) {.cpdef, final.} = discard
method rewind(self: Opened) {.final.} = discard

# a first parameter `typedesc[C]` makes a static method: no pragma for it
type Kept = ref object of RootObj
proc make(_: typedesc[Kept]): Kept {.def, staticmethod.} = Kept()
proc `=new`(cls: typedesc[Kept]): Kept {.def, classmethod.} = Kept()

# `__init_subclass__` is a Python class's: Cython has none for an extension type
proc `=init_subclass`(cls: typedesc[Kept]) = discard

# so is `__new__`: an extension type has `=cinit`
type Made = ref object of RootObj
proc `=new`(cls: typedesc[Made]; n: int): Made = Made()
