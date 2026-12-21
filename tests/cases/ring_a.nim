## Two modules that import each other: each one's class holds the other's.
from ring_b import Link, weight

type
  Node* = ref object of RootObj
    link*: OrNone[Link]
    value*: cint

proc total*(n: Node): cint =
  if n.link == nil:
    return n.value
  return n.value + weight(n.link)

# Each module of the cycle keeps a name of its own: the checker, which reads
# the two as one module, tells them apart.
let ringTag: cint = 1

proc tagA(): cint {.def.} = ringTag

proc tagOfA*(): cint = ringTag

# A module's `__getattr__` (PEP 562), and a def proc of one name, in each
# module of the cycle: each its own module's
proc `=getattr`(name: PyStr): PyObject {.def.} =
  if name == "lazyA": return 10
  raise AttributeError(&"module 'ring_a' has no attribute '{name}'")

proc which(): PyStr {.def.} = "a"

# a static method of one name in each module's class: its class's own
proc made(_: typedesc[Node]; v: cint): Node {.def.} =
  result = Node()
  result.value = v
