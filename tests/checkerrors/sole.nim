# A mistake in a body that is one expression does not hide the mistakes
# after it.
type Tile* = ref object of RootObj
  w: cint

proc area(side: cuint): cint =
  return cint(side * side)

proc size(self: Tile): cint {.def, property.} =
  area(self.w)

proc later(self: Tile): cint {.def.} =
  return self.nosuch
