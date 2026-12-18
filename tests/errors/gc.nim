type Inner = ref object of RootObj
  x: cint

type Holder = ref object of RootObj
  inner: Inner
  d: PyDict
  raw: ptr cint
  mode: cint

proc peek(h: Holder): cint = h.inner.x

proc `=destroy`(self: Holder) =
  if self.inner != nil:
    discard
  self.d = nil
  discard self.raw
  discard peek(self)
  discard self.d.len
  echo self
  if self.d == nil: return
  discard self.d.len   # tested: not None here

type Safe {.noGcClear.} = ref object of RootObj   # its fields are kept
  inner: Inner

proc `=destroy`(self: Safe) =
  echo self.inner.x

type Kid = ref object of Safe
  more: PyList

proc `=destroy`(self: Kid) =
  echo self.inner.x, self.more

type Point {.noGcClear.} = object
  x: cint

type Finalized = ref object of RootObj
  n: cint

proc `=del`(self: Finalized) =   # dropped from limited-API builds
  discard

type Plain {.pyclass.} = ref object
proc `=del`(self: Plain) = discard   # a Python class's __del__ always runs

type Tree = ref object of RootObj
  kids: PyList
  name: PyStr

method visit(t: Tree): int {.base.} = 0

type Leaf = ref object of Tree

method visit(t: Leaf): int = t.kids.len   # an override `=destroy` may run

proc `=destroy`(self: Tree) =
  if self.kids:
    discard self.kids.len   # tested: not None here
  if self.name != nil and self.kids != nil:
    discard self.name.len   # tested
  let k = self.kids
  discard self.visit()
