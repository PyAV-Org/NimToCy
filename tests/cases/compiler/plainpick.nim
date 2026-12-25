## A module that nimext leaves to Nim, as it does Nim's compiler's: none of
## prelude.nim's converters are its, so an `int32` is the wider integer's
## argument, never the float's.
proc pick(i: BiggestInt): int = 1
proc pick(f: BiggestFloat): int = 2
proc picked*(x: int32): int = pick(x)
