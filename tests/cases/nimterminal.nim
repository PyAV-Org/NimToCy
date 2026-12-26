## Nim's `std/terminal`, compiled from its Nim: `isatty` of a file, C's.
import std/terminal

proc ttyIn*(): bool {.def.} = isatty(stdin)
proc ttyOut*(): bool {.def.} = isatty(stdout)
proc ttyErr*(): bool {.def.} = stderr.isatty
