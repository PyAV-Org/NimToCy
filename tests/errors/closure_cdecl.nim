## A proc of C's calling convention takes no env: it is no closure, and so
## uses nothing of the procs around it, nor a closure of theirs (Nim's own
## error, of its lambda lifting, which nimext does not run).

proc bad*(x: int): int {.def.} =
  var acc = x
  proc bump(by: int): int =
    acc += by
    acc
  proc viaCdecl(by: int): int {.cdecl.} = bump(by)
  viaCdecl(1)
