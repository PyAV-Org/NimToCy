from ring_a import Node, total, tagOfA

type Link* = ref object of RootObj
  target*: OrNone[Node]
  cost*: cint

proc weight*(l: Link): cint =
  if l.target == nil:
    return l.cost
  return l.cost + total(l.target)

# (see ring_a: a name that each module keeps to itself)
let ringTag: cint = 2

proc tagB(): cint {.def.} = ringTag

# (each module calls the other's procs, and makes the other's class)
proc chain*(cost, value: cint): cint {.def.} =
  let n = Node()
  n.value = value
  let l = Link()
  l.cost = cost
  l.target = n
  weight(l) + tagOfA()

# (see ring_a: each module's own `__getattr__` and `which`)
proc `=getattr`(name: PyStr): PyObject {.def.} =
  if name == "lazyB": return 20
  raise AttributeError(&"module 'ring_b' has no attribute '{name}'")

proc which(): PyStr {.def.} = "b"

proc made(_: typedesc[Link]; c: cint): Link {.def.} =
  result = Link()
  result.cost = c
