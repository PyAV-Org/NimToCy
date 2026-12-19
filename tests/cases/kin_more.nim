## Another subclass of kin_base's, which kin_base imports at its end.
import kin_base

type More* = ref object of Base
  label*: PyStr

method kind*(self: More): PyStr {.cpdef.} = self.label

method size*(self: More): cint = self.n * 10
