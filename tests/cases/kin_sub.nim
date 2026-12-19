## A subclass of kin_base's, which kin_base makes (see there).
from kin_base import Base
import py/math

type Sub* = ref object of Base
  extra*: cint

method kind*(self: Sub): PyStr {.cpdef.} = "sub"

method size*(self: Sub): cint = self.n + self.extra

method describe*(self: Sub): PyStr {.def.} = "a sub of " & $self.size()

# (it loops over kin_base's iterator of the same name)
iterator parts*(self: Sub): cint {.def.} =
  for p in self.made().parts():
    yield p
  yield self.extra

proc tag(): cint = 2

proc subTag*(): cint {.def.} = tag()

proc kinFloor*(x: float): PyObject {.def.} = math.floor(x)

proc withExtra*(extra: cint): Sub {.def.} =
  result = Sub()
  result.extra = extra
