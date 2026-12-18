## Default values as Nim makes them: at each call that leaves the argument
## out, a Python caller's too, not once as Python makes a function's (when
## it is defined). A method's default may name a module variable declared
## after its class, which is there by the time of any call.

var calls: cint = 0

proc tick(): cint {.raises: [].} =
  inc calls
  calls

proc counted*(n: cint = tick()): cint {.def.} = n

proc scaled*(n: cint = cint(3) * 2): cint {.def.} = n

type Node* = ref object of RootObj
  n*: cint

proc linked*(self: Node; next: Node = sentinel): Node {.def.} = next
proc isSentinel*(x: Node): bool {.def.} = x == sentinel

let sentinel = Node()

proc make*(n: cint): Node {.def.} =
  result = Node()
  result.n = n
