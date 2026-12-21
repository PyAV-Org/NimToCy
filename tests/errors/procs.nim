# A class's procs, as Python has them: one attribute of a name, spelled as
# its base spells it, and no `__new__` of an extension type. (What Nim's
# checker tells: see checkerrors/procs_nim.nim; what nimext compiles that
# the translator refused: cases/leeway.nim.)
type Twice = ref object of RootObj
  n: int

proc size(self: Twice): int {.def.} = self.n
proc size(self: Twice; scale: int): int {.def.} = self.n * scale
proc toText(self: Twice): PyStr {.def.} = "T"
proc to_text(self: Twice; upper: bool): PyStr {.def.} = "t"
proc level(self: Twice): int {.def, property.} = self.n
proc `level=`(self: Twice; value: int) {.def.} = self.n = value
proc pages(self: Twice): int {.def, exportc: "pages1".} = 1
proc pages(self: Twice; x: int): int {.def, exportc: "pages2".} = 2
proc n(self: Twice): int {.def.} = 1
proc `[]`(self: Twice; i: int): int = 1
proc `[]`(self: Twice; i: PyStr): int = 2
method grow(self: Twice) {.base.} = discard
method grow(self: Twice; by: int) {.base.} = discard

type Shape2 = ref object of RootObj
type Square2 = ref object of Shape2
method to_text(self: Shape2): int {.base.} = 1
method toText(self: Square2): int = 2

# fine: a getter and its setter, an imported C function of a class
proc tell(self: Twice): int {.importc: "twice_tell", header: "twice.h".}

# `__new__` is a Python class's: an extension type has `=cinit`
type Kept = ref object of RootObj
proc `=new`(cls: typedesc[Kept]): Kept {.def, classmethod.} = Kept()
type Made = ref object of RootObj
proc `=new`(cls: typedesc[Made]; n: int): Made = Made()
