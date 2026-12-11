type Ratio* = ref object of RootObj
  num: cint

proc `=eq`(self: Ratio; other): bool {.def.} =
  return false

proc scale(self: Ratio; by, limit): cint {.def.} =
  return self.num
