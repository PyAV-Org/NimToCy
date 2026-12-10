from loop_a import Node, total

type Link* = ref object of RootObj
  target*: Node
  cost*: cint

proc weight*(l: Link): cint =
  return l.cots + total(l.target)
