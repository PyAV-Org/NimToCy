## A method's default that needs the class itself can't be moved up to
## before the class, where Python evaluates it.
type Node* = ref object of RootObj
  n: cint

let sentinel = Node()

proc linked(self: Node; next: Node = sentinel): Node {.def.} = next
