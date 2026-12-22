## A proc of Nim's library that nimext can't compile yet: said where the
## module uses it.

import std/hashes

proc hashed*(s: string): int {.def.} =
  var p: proc (x: int): int {.closure.}
  hash(p).int
