# `=x` is Python's `__x__` for its special names, which are spelled as
# Python spells them; Nim's own hooks have no runtime here. (Those of a
# class's `self`, Nim's checker tells: see checkerrors/hooks_nim.nim.)
type C* = ref object of RootObj
  n: cint

type Pair = object
  a: cint

proc `=copy`(x: var Pair; y: Pair) = x.a = y.a
proc `=sink`(x: var Pair; y: Pair) = x.a = y.a
proc `=dup`(x: Pair): Pair = Pair(a: x.a)
proc `=classGetitem`(self: C) = discard
proc `=lengthHint`(self: C): cint = 0

# fine
proc `=next`(self: C): cint = self.n
proc `=frobnicate`(self: C): cint = self.n
proc same(a, b: cint): bool = a == b
