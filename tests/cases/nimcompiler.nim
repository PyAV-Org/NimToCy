## Modules of Nim's compiler, which nimext compiles from their Nim as it
## does Nim's library: by Nim's rules, with none of Python's.
import compiler/[int128, nodekinds, plainpick]

proc cube(x: int): PyStr {.def.} =
  ## A product past 64 bits, as text.
  let big = toInt128(x) * toInt128(1000000007) * toInt128(1000000007)
  $big & " " & $(big < toInt128(0)) & " " & $ord(nkIdent)

proc third(x: int): int {.def.} =
  toInt64(toInt128(x) div toInt128(3)).int

proc compared(a, b: int): int {.def.} =
  cmp(toInt128(a), toInt128(b))

proc pickedOf(x: int32): int {.def.} =
  ## (of compiler/plainpick.nim, beside this file: Nim's overload, the
  ## integer's)
  picked(x)

proc steppedBy(k: int): int {.def.} =
  ## (a variable of that module's, given a value there: this module's own)
  stepped(k)

proc scaledMark(k: int): string {.def.} =
  $scaled(k) & marked()
