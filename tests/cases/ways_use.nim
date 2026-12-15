## A class's methods are there for a module that has an instance, whether
## it imports them or not.
from ways import Item, Plain

proc summary(item: Item): PyStr {.def.} =
  return &"{item.label} ({item.size}) {item.describe()}"

# Another module's class's def proc: its cdef function, cimported, unless
# the call spreads `*args` or names an argument (the Python method's then)
proc grownBy(item: Item): cint {.def.} = item.grown(2)
proc grownSpread(item: Item; args: varargs[PyObject]): PyObject {.def.} =
  item.grown(*args)
proc grownNamed(item: Item): PyObject {.def.} = item.grown(by = 3)

# Named arguments in the parameters' order, a skipped one as its default
proc spannedNamed(item: Item): cint {.def.} = item.spanned(c = 5, a = 2)
proc spannedLast(item: Item): cint {.def.} = item.spanned(3, c = 7)
# (a default that names its module's constant: the Python method's call)
proc steppedExtra(item: Item): cint {.def.} = item.stepped(extra = 1)

# ...and a subclass in another module that holds one is.
type Holder* = ref object of Plain
  held*: PyObject

proc `=init`(self: Holder; n: cint = 0) {.def.} =
  self.n = n
  self.held = nil

proc holdItself(h: Holder) {.def.} =
  h.held = h

proc heldOf(h: Holder): PyObject {.def.} = h.held
proc plainN(p: Plain): cint {.def.} = p.n
