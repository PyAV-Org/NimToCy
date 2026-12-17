## `set[E]` of an enum: Nim's bit set, an unsigned integer; `$` and `echo`
## write its members' names, as Nim does.

type Perm* = enum Read, Write, Exec

proc perms*(): PyList {.def.} =
  result = PyList()
  var p: set[Perm] = {Read, Write}
  p.incl Exec               # add a flag
  p.excl Write              # remove a flag
  result.add Read in p      # test a flag
  result.add $(p + {Write}) # union
  result.add $(p * {Read, Exec})   # intersection
  result.add $(p - {Read})  # difference
  result.add $p
  echo p + {Write}

proc compared*(): PyList {.def.} =
  let p = {Read, Exec}
  var none: set[Perm] = {}
  result = PyList()
  result.add p == {Exec, Read}
  result.add {Read} <= p
  result.add {Write} <= p
  result.add card(p)
  result.add p.card
  result.add $none
  result.add p   # (as an object: its bits)

type Flag* {.size: sizeof(cint).} = enum
  fA, fB, fC              # bits 0, 1, 2

proc raw*(): cint {.def.} =
  let flags = {fA, fC}
  cast[cint](flags)       # == 0b101 == 5

# a member that is a variable: its bit, `1 shl k`
proc byIndex*(k: cint): PyTuple {.def.} =
  var s: set[Perm] = {}
  s.incl Perm(k)
  s.incl {Read}
  let had = Perm(k) in s
  s.excl Perm(k)
  (had, $s)

# Nim's shifts: `shr` of a signed integer keeps its sign, as `ashr` does
proc shifts*(x: cint; n: int): PyTuple {.def.} = (1 shl x, 256 shr x, n shr 1, ashr(n, 1))

# `$` of an enum is its field's name, or the string the field is given, as
# Nim writes it; `ord` is its value
type Shade* = enum
  dark = (2, "D"), mid, light = "L"

proc names*(k: cint): PyTuple {.def.} =
  let p = Perm(k)
  ($p, $Shade(k + 2), ord(p), ord(light))

proc echoed*(): PyStr {.def.} = $Exec & "/" & $mid
