# A `var` parameter is the caller's variable: Python callers can't pass
# one, and nimext passes one of a Python type only to a module's proc (not
# through a method's vtable, nor to an iterator), and no C array.
proc fromPython(acc: var PyObject) {.def.} =
  acc = 1

proc fromPythonC(n: var cint) {.def.} =
  n = 1

proc fromCpdef(acc: var PyList) {.cpdef.} =
  acc = PyList()

type Box = ref object of RootObj
  v: PyObject

method put(self: Box; acc: var PyObject) {.base.} =
  acc = self.v

iterator each(acc: var PyObject): int =
  acc = 1
  yield 1

proc arr(a: var array[3, PyObject]) =
  a[1] = nil

# fine: a module's proc's, an inline or {.exceptval.} one's, and a method's
# of a C type
proc bump(acc: var PyObject; n: int): int =
  acc = acc + n
  n

proc inl(acc: var PyObject) {.inline.} =
  acc = 7

proc ev(acc: var PyObject): cint {.exceptval: -1.} =
  acc = 8
  0

method count(self: Box; n: var cint) {.base.} =
  inc n
