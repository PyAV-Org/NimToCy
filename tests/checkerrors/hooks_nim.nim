# Nim's own hooks, of a class's `self`: Nim's checker tells their
# signatures.
type C* = ref object of RootObj
  n: cint

proc `=copy`(self: C) = discard
proc `=sink`(self: C) = discard
