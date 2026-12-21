## What the translator refused, for Cython's sake, that nimext compiles with
## Nim's meaning: a class's proc of a method's name, special methods
## declared with `method`, a setter without its property, a class's
## `=init_subclass`, a special name of one's own, a Python class's `=new`
## of `{.classmethod.}`, and `{.raises.}` lists that Python's exceptions
## keep to.

type
  Animal* = ref object of RootObj
  Dog* = ref object of Animal

method speak(self: Animal): int {.base.} = 1
proc speak(self: Dog): int = 2   # (a proc of Dog's, no override)

proc speakers*(): PyList {.def.} =
  ## The method through the base, the proc through the subclass.
  let d = Dog()
  let a: Animal = d
  result = PyList()
  result.add a.speak()
  result.add d.speak()

# special methods as methods: Python's calls find the subclass's, and so
# do Nim's
type
  Shown* = ref object of RootObj
    n: int
  Shown2* = ref object of Shown

method `=init`(self: Shown; n: int) {.base.} = self.n = n
method `=repr`(self: Shown): PyStr {.base.} = "Shown"
method `$`(self: Shown): PyStr {.base.} = "shown"
method len(self: Shown): int {.base.} = self.n
method `=init`(self: Shown2; n: int) = self.n = n * 10
method `=repr`(self: Shown2): PyStr = "Shown2"
method `$`(self: Shown2): PyStr = "shown2"
method len(self: Shown2): int = self.n + 1

proc described*(s: Shown): PyStr {.def.} = $s & "/" & $len(s)

# a setter alone: Python's property that can only be set
type Box* = ref object of RootObj
  n: int

proc `depth=`(self: Box; v: int) {.def.} = self.n = v
proc held(self: Box): int {.def.} = self.n

# a class's `=init_subclass`, and a special name of the program's own
type Kept* = ref object of RootObj

var subclassed*: int
proc `=init_subclass`(cls: typedesc[Kept]) = subclassed += 1
proc `=frobnicate`(self: Kept): int = 7
proc kept_count*(): int {.def.} = subclassed

# a Python class's `__new__`, with or without `{.classmethod.}`
type
  Made* {.pyclass.} = ref object
    n: int
  Made2* {.pyclass.} = ref object
    n: int

proc `=new`(cls: typedesc[Made]; n: int): PyObject = PyStr("made " & $n)
proc `=new`(cls: typedesc[Made2]; n: int): PyObject {.classmethod.} =
  PyStr("made2 " & $n)

# `{.raises.}` kept: a `def` proc is called as Nim's, of its class; what
# Python raises is caught; a C error value says nothing when nothing is
# raised; `Exception` lists every exception
type Holder* = ref object of RootObj
  items: PyDict

proc size(self: Holder): cint {.def.} = 3
proc callsDef*(h: Holder): cint {.def, raises: [].} = h.size()

proc caught*(o: PyObject): cint {.def, raises: [].} =
  try:
    result = cint(len(o))
  except CatchableError:
    result = -1

proc quietValue(): cint {.raises: [], exceptval: -1.} = 5
proc quietly*(): cint {.def.} = quietValue()

proc interrupted*() {.def, raises: [Exception].} =
  raise newException(KeyboardInterrupt, "stop")

# Procs of one name for a class and its subclass, as Nim overloads them:
# the declared type of the argument picks one, not its class (only a
# `method` dispatches). A cpdef proc of a class is a method to Python.
type
  Polygon* = ref object of RootObj
    sides*: cint
  Quad* = ref object of Polygon

proc widen(self: Polygon) = self.sides += 1
proc widen(self: Quad) = self.sides += 2
proc corners*(self: Polygon): cint {.cpdef.} = self.sides * 2

proc widened*(): cint {.def.} =
  let q = Quad()
  widen(q)
  let p: Polygon = q
  widen(p)
  q.sides

proc newQuad*(): Quad {.def.} = Quad()
