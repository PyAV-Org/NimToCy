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
var history*: seq[int] = @[1]

proc historyOf*(): seq[int] {.def.} = history

type Span* = object
  ## an object that another module's procs take and give: one C struct,
  ## named by this module, in both
  lo*, hi*: int
  name*: PyStr
  marks*: seq[int]

proc span*(lo, hi: int): Span = Span(lo: lo, hi: hi, name: "span", marks: @[lo])

proc widened*(s: Span; by: int): Span =
  result = s
  result.lo -= by
  result.hi += by
  result.marks.add by

iterator upTo*(self: Counter; n: cint): cint {.def.} =
  for i in 0 ..< n: yield i

proc tagged*(o: var PyObject; tag: PyStr): int =
  ## (a `var` parameter of a Python type: called as `mb.tagged(x, "t")` too)
  o = tag & ":" & $o
  len(tag)

# a class Python cannot make (`{.noPythonNew.}`), nor its subclass: this
# module makes them, and another module, by `new(C)`
type Sealed* {.noPythonNew.} = ref object of RootObj
  n* {.readonly.}: int

type SealedSub* = ref object of Sealed

proc sealed*(n: int): Sealed {.def.} =
  result = new(Sealed)
  result.n = n

proc sealedSub*(): SealedSub {.def.} =
  result = new(SealedSub)
  result.n = 2

proc sealedCalled*(): Sealed {.def.} = Sealed()

# A proc whose result is an array, which another module calls: C returns
# it in a struct, one of the same name in each
proc corners*(w, h: int): array[4, int] =
  [0, w, h, w * h]
