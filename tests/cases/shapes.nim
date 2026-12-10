## Procs and methods on classes, called from another module (`shapes_use`).

type Shape* = ref object of RootObj
  sides*: cint

type Square* = ref object of Shape

method grow*(self: Shape) {.base.} =
  self.sides += 1

method grow*(self: Square) =
  self.sides += 2

proc area*(self: Shape): cint =
  return self.sides * 2

proc isEmpty*(self: Shape): bool =
  self.sides == 0

proc flush*(self: Shape) =
  self.sides = 0

template fourcc*(a, b, c, d: static[char]): cint =
  cast[cint]((a.uint32) or (b.uint32 shl 8) or (c.uint32 shl 16) or (d.uint32 shl 24))
