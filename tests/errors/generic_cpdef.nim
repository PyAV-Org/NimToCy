## A generic `cpdef` proc: Python would call it too, and has no type
## arguments to give it.

proc ident*[T](x: T): T {.cpdef.} = x

proc use*(): int {.def.} =
  ident(3)
