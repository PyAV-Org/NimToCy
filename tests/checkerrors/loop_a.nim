## Mistakes in two modules that import each other.
from loop_b import Link, weight

type
  Node* = ref object of RootObj
    link*: Link
    value*: cint

proc total*(n: Node): cint =
  return n.value + weight(n.link, 1)

type Spare* = ref object of RootObj
  n*: cint
