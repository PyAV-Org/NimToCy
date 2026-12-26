## A module that nimext leaves to Nim, as it does Nim's compiler's: none of
## prelude.nim's converters are its, so an `int32` is the wider integer's
## argument, never the float's.
proc pick(i: BiggestInt): int = 1
proc pick(f: BiggestFloat): int = 2
proc picked*(x: int32): int = pick(x)

# Variables of its own that are given a value: what C's start as.
var pickStep* = 3
var pickOn = true
var pickScale = 1.5
var pickMark = 'm'

proc stepped*(k: int): int =
  ## `k` more steps taken, where it is on (and then off, at 10 or more).
  if pickOn: pickStep += k
  if pickStep >= 10: pickOn = false
  pickStep

proc scaled*(k: int): float = float(k) * pickScale
proc marked*(): char = pickMark
