from ring_a import Node, total

type Link* = ref object of RootObj
  target*: Node
  cost*: cint

proc weight*(l: Link): cint =
  if l.target == nil:
    return l.cost
  return l.cost + total(l.target)

# (see ring_a: a name that each module keeps to itself)
let ringTag: cint = 2

proc tagB(): cint {.def.} = ringTag
