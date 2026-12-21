## Another module's procs, called as C functions, and its classes: their
## fields and methods, and a subclass of one here.
from mods_base import Counter, twice, label, mustBePositive, reset, limit, registry, Sealed, history, Span, span, widened, corners

type Stepper* = ref object of Counter
  step*: cint

proc `=init`(self: Stepper; step: cint) =
  self.n = 0
  self.step = step
  self.tag = nil

method bump*(self: Stepper; by: cint): cint =
  self.n += by * self.step
  self.n

method kind*(self: Stepper): PyStr {.cpdef.} = "stepper"

proc bumped*(c: Counter; by: cint): cint {.def.} = c.bump(by)

proc doubled*(x: cint): cint {.def.} = twice(x) + 1

proc labelled*(o: PyObject): PyStr {.def.} = label(o)

proc positive*(x: cint): cint {.def.} =
  mustBePositive(x)
  x

proc countOf*(c: Counter): cint {.def.} = c.n

proc tagged*(c: Counter; t: PyObject) {.def.} =
  c.tag = t

proc kindOf*(c: Counter): PyStr {.def.} = c.kind()

proc cleared*(c: Counter): cint {.def.} =
  c.reset()
  c.n

proc spanned*(): (int, PyStr, seq[int]) {.def.} =
  let s: Span = widened(span(1, 3), 2)
  (s.hi - s.lo, s.name, s.marks)

proc remember*(x: int): int {.def.} =
  ## another module's seq: its variable, shared
  history.add x
  history.len

proc limited*(x: cint): cint {.def.} =
  limit += 1
  min(x, limit)

proc registered*(k, v: PyObject): PyDict {.def.} =
  registry[k] = v
  registry

proc summed*(c: Counter; n: cint): cint {.def.} =
  for i in c.upTo(n): result += i

# `M.f(x)` through a module's name: the module's `f`, not `x`'s method
import mods_base as mb
proc labeled*(o: PyObject): PyStr {.def.} = mb.label(o)
proc retagged*(o: PyObject): PyTuple {.def.} =
  var x = o
  let n = mb.tagged(x, "a")
  discard mb.tagged(x, "bb")
  (n, x)

proc sealedHere*(n: int): Sealed {.def.} =
  ## (another module's `{.noPythonNew.}` class, made by `new`: its module
  ## exports its tp_new, which Python leaves out of the type)
  result = new(Sealed)
  result.n = n + 1

type SealedHere* = ref object of Sealed
  ## (a subclass of another module's `{.noPythonNew.}` class: its tp_new
  ## calls the base's, which that module exports)
  m* {.readonly.}: int

proc sealedSubHere*(): SealedHere {.def.} =
  result = new(SealedHere)
  result.m = 3

proc area*(w, h: int): int {.def.} = corners(w, h)[3] + corners(w, h)[1]

# `C(f: v)` of another module's class: made as `new(C)` makes it
proc counterMade*(n: cint; tag: PyObject): PyTuple {.def.} =
  let c = Counter(n: n, tag: tag)
  (c.n, c.tag)
