## Two modules that import each other: each one's class holds the other's.
from ring_b import Link, weight

type
  Node* = ref object of RootObj
    link*: Link
    value*: cint

proc total*(n: Node): cint =
  if n.link == nil:
    return n.value
  return n.value + weight(n.link)
