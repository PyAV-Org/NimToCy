from loop_a import Node, total

type Link* = ref object of RootObj
  target*: Node
  cost*: cint

proc weight*(l: Link): cint =
  return l.cots + total(l.target)

proc spare*(x: PyObject): cint =
  # (`Spare` is a class of `loop_a`, which is not imported here)
  let s = cast[Spare](x)
  return s.n
