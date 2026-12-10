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
