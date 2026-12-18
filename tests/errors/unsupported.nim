## What a proc that Python calls can't be: one of two of a name (Python has
## one function of each), or one with a `var` parameter (Python callers
## can't pass a variable by reference).

proc show*(x: int): int {.def.} = x
proc show*(x: float): float {.def.} = x

proc byRefDef(x: var cint) {.def.} = discard
