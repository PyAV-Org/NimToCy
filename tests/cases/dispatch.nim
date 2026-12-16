## Methods: a class's vtable, which a subclass overrides, and cpdef
## methods, which a Python subclass overrides too; properties.

type
  Shape* = ref object of RootObj
    sides {.readonly.}: cint
    scale: cdouble

  Square* = ref object of Shape
    side: cdouble

proc `=cinit`(self: Shape) =
  self.scale = 1.0

method area(self: Shape): cdouble {.cpdef, base.} = 0.0

method area(self: Square): cdouble {.cpdef.} = self.side * self.side * self.scale

method grow(self: Shape; by: cint) {.base.} =
  self.sides += by

method grow(self: Square; by: cint) =
  self.sides += 2 * by
  self.side += cdouble(by)

method name(self: Shape): PyStr {.cpdef, base.} = "shape"

proc shapeArea*(s: Shape): cdouble {.def.} = s.area()

proc shapeName*(s: Shape): PyStr {.def.} = s.name()

proc grown*(s: Shape; by: cint): cint {.def.} =
  s.grow(by)
  s.sides

proc square*(side: cdouble): Square {.def.} =
  result = Square()
  result.side = side

proc label*(self: Shape): PyStr {.def, property.} = "sides: " & $self.sides

proc factor*(self: Shape): cdouble {.def, property.} = self.scale

proc `factor=`*(self: Shape; v: cdouble) {.def.} =
  if v <= 0.0:
    raise ValueError("a factor is above 0")
  self.scale = v

proc width*(self: Square): cdouble {.def, property.} = self.side

proc `width=`*(self: Square; v: cdouble) {.def, property.} = self.side = v
