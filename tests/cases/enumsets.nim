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

# `{.size.}`: an enum kept in that many bytes, as Nim's C keeps it (a
# struct of one has C's layout: DLPack's `DLDataType`)
type Code* {.size: 1.} = enum
  cA = 0, cB = 1, cC = 7
type Wide* {.size: sizeof(int16).} = enum
  wA, wB
type DType* = object
  code*: Code
  bits*: uint8
  w*: Wide

proc isB(d: DType): bool = d.code == cB

proc sizes*(): PyTuple {.def.} = (sizeof(Code), sizeof(DType), sizeof(Wide))

proc dtype*(k: cint): PyTuple {.def.} =
  let c = if k == 1: cB elif k == 7: cC else: cA
  var d = DType(code: c, bits: 3, w: wB)
  (isB(d), $d.code, ord(d.code), int(d.bits), $d.w)

# `for x in s`: a set's members in order. As Nim's inlined `items`, the loop
# reads a variable (or a field of one) each time round, so it sees what its
# body does to the set; any other value is worked out once.
type
  Sub* = range[Write .. Exec]
  Kept* = object
    chars: set[char]

proc looped*(p: set[Perm]): PyList {.def.} =
  result = PyList()
  for x in p + {Read}: result.add $x
  for x in {Write .. Exec}: result.add ord(x)

proc loopedLive*(): PyTuple {.def.} =
  var cs: set[char] = {'a' .. 'd'}
  var seen = 0
  for x in cs:
    if x == 'b': continue
    cs.excl 'c'
    seen += ord(x)
  var k = Kept(chars: {'a' .. 'd'})
  var field = 0
  for x in k.chars:
    k.chars.excl 'c'
    field += ord(x)
  var small: set[range[0 .. 7]] = {1, 2, 3}
  var grown = 0
  for x in small:
    small.excl 3
    small.incl 5
    grown += x
  let snap = {1'u8, 2, 3}
  var copied = 0
  for x in snap + {4'u8}: copied += int(x)
  (seen, field, grown, copied)

# a set of a subrange with a literal of its base type, and a range in a
# literal: Nim's own set, of the subrange
proc ranged*(): PyTuple {.def.} =
  var a: set[Sub] = {Write, Exec}
  let b = a - {Exec}
  a = a * {low(Sub) .. high(Sub)}
  let all = {low(Perm) .. high(Perm)} - {Write}
  (card(a), card(b), Write in b, $all)

# a set as a parameter, and as a result: an int of its bits
proc flagged*(p: set[Perm] = {Write}): set[Perm] {.def.} = p + {Read}
