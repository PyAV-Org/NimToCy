# `=x` is Python's `__x__` for its special names only.
type C* = ref object of RootObj
  n: cint

proc `=copy`(self: C) = discard
proc `=sink`(self: C) = discard
proc `=classGetitem`(self: C) = discard
proc `=frobnicate`(self: C) = discard

# fine
proc `=next`(self: C): cint = self.n
proc same(a, b: cint): bool = a == b
