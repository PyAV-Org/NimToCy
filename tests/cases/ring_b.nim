from ring_a import Node, total

type Link* = ref object of RootObj
  target*: Node
  cost*: cint

proc weight*(l: Link): cint =
  if l.target == nil:
    return l.cost
  return l.cost + total(l.target)
