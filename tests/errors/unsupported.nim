## The rules of procs, values and parameters that the translator's
## "unsupported" errors began with (the checker's own are in
## tests/checkerrors/statements.nim).

proc f(x: var cint) = x += 1
proc f(p: ptr cint): ptr cint {.cpdef.} = p

proc discarded(x: cint): auto =
  if x == 0: 1 else: nil

proc noValue(x: cint): cint =
  if (var z = x) > 0: return z
  return 0

type Shape = ref object of RootObj
  sides: cint

proc area(self: Shape): cint {.cpdef.} = self.sides

type Square = ref object of Shape

proc grow(self: Shape) = self.sides += 1
proc grow(self: Square) = self.sides += 2

proc byRefDef(x: var cint) {.def.} = discard
