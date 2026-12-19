## A base class whose module makes its subclasses, of modules that import
## this one back: they need its class as they start, and it theirs only
## in its functions.
from kin_sub import Sub
import py/math

type Base* = ref object of RootObj
  n*: cint

method kind*(self: Base): PyStr {.cpdef, base.} = "base"

method size*(self: Base): cint {.base.} = self.n

method describe*(self: Base): PyStr {.def, base.} = "a base of " & $self.size()

proc makeKin*(which: cint): Base {.def.} =
  # (Nim's `new`: the class's own Nim type, no cast)
  if which == 1:
    result = new(Sub)
  elif which == 2:
    let m = new(More)
    m.label = "more"
    result = m
  else:
    result = new(Base)
  result.n = 3

proc extraOf*(b: Base): cint {.def.} =
  ## (a conversion to the other module's class, and its field)
  if b of Sub: Sub(b).extra else: -1

proc sizeVia*(b: Base): cint {.def.} = b.size()

iterator parts*(self: Base): cint {.def.} =
  yield self.n

proc made*(self: Base): Base = makeKin(0)

# (a proc that kin_sub has one of too, each its own)
proc tag(): cint = 1

proc baseTag*(): cint {.def.} = tag()

# (a Python module that kin_sub imports too: each has its own)
proc kinRoot*(x: float): PyObject {.def.} = math.sqrt(x)

proc addExtra*(s: Sub): cint {.def.} =
  s.extra += 1
  s.extra

# (an import at the end: the module's own names are made by then)
from kin_more import More
