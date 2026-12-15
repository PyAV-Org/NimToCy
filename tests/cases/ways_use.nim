## A class's methods are there for a module that has an instance, whether
## it imports them or not.
from ways import Item

proc summary(item: Item): PyStr {.def.} =
  return &"{item.label} ({item.size}) {item.describe()}"

# Another module's class's def proc: its cdef function, cimported, unless
# the call spreads `*args` or names an argument (the Python method's then)
proc grownBy(item: Item): cint {.def.} = item.grown(2)
proc grownSpread(item: Item; args: varargs[PyObject]): PyObject {.def.} =
  item.grown(*args)
proc grownNamed(item: Item): PyObject {.def.} = item.grown(by = 3)
