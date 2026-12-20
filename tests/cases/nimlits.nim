## Literals: outside a `{.def.}` proc, `[a, b]` and `(a, b)` are Nim's (a
## `let` of no type, a seq; a tuple, Nim's); in one, Python's list and tuple.
import std/strutils

proc nimSide(): seq[string] =
  let x = ["a", "bb"]
  when x isnot seq[string]: {.error: "not a seq".}
  result = x
  result.add "$1-$2" % ["p", "q"]
  let t = (1, "z")
  when t isnot (int, string): {.error: "not a Nim tuple".}
  result.add t[1]

proc nimLiterals(): seq[string] {.def.} = nimSide()

proc pyLiterals(): PyObject {.def.} =
  let x = ["a", "bb"]
  let t = (1, "z")
  let u = (1, 2)
  (x, t, u)

let top = ["m", "n"]
proc topLit(): seq[string] {.def.} = top
