## A proc of Nim's library that nimc can't compile yet: said where the
## module uses it.

import std/times

proc shown*(): string {.def.} =
  $getTime()
