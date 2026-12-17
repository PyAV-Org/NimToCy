## A module whose procs and classes another one uses: its C functions,
## and its classes, which that one subclasses.
type Counter* = ref object of RootObj
  n*: cint
  tag*: PyObject

proc `=init`(self: Counter; n: cint = 0) =
  self.n = n
  self.tag = nil

method bump*(self: Counter; by: cint): cint {.base.} =
  self.n += by
  self.n

method kind*(self: Counter): PyStr {.cpdef, base.} = "counter"

method reset*(self: Counter) {.base.} =
  self.n = 0

proc twice*(x: cint): cint = x * 2

proc label*(o: PyObject): PyStr = &"<{o}>"

proc mustBePositive*(x: cint) =
  if x <= 0:
    raise ValueError("not positive: " & $x)

proc nameOf*(c: Counter): PyStr {.def.} = c.kind()

var limit*: cint = 7
var registry*: PyDict = {:}

iterator upTo*(self: Counter; n: cint): cint {.def.} =
  for i in 0 ..< n: yield i

proc tagged*(o: var PyObject; tag: PyStr): int =
  ## (a `var` parameter of a Python type: called as `mb.tagged(x, "t")` too)
  o = tag & ":" & $o
  len(tag)
