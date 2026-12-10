## A second module with a `flush` (see `shapes_use`).

type Tile* = ref object of RootObj
  n*: cint

proc flush*(self: Tile) =
  self.n = 0

proc twice*(x: cint): cint = x * 2
