# `auto` is Nim's: the type of the argument, or of what is first yielded.
type Bin* = ref object of RootObj
  n: cint
  held: auto

proc fill(self: Bin; with: auto = nil; n: cint = 0): cint {.def.} =
  return n + nosuch

iterator each(self: Bin): auto {.def.} =
  yield self
  yield self.n

proc same(a: auto; b: auto): PyBool {.def.} =
  return a == b
