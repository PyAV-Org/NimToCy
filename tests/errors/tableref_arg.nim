## Nim's `TableRef` is a box of nimext's runtime, no object Python can
## make: a proc that Python calls takes none.
import std/tables

proc size*(t: TableRef[string, int]): int {.def.} = t.len
