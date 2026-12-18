# A `when` condition that is no bool (a name that is not declared is Nim's
# error: see checkerrors/when_undeclared.nim)
const Limit = 3
const Name = "x"

proc f(): int {.def.} =
  when Limit + 1: 1 else: 2

when Limit:
  discard

when Name:
  discard

# fine
const Big = Limit > 2
when Big and Limit > 1:
  discard
