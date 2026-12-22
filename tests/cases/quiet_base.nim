## Procs that other modules call and that raise nothing: a caller in
## another module tests no error after them (see `cantRaise`).
type Box* = ref object
  flag*: bool
  n*: int
  other*: OrNone[Box]

proc make*(n: int, flag: bool): Box {.def.} =
  result = Box()
  result.n = n
  result.flag = flag

proc flagged*(b: Box): bool = b.flag
proc count*(b: Box): int = b.n
proc bump*(b: Box, by: int) =
  b.n = b.n + by
proc link*(a, b: Box) =
  a.other = b
proc linked*(b: Box): bool = b.other != nil
proc deep*(b: Box): int =
  if b.flagged: b.count * 2 else: b.count
proc positive*(n: int): int =
  if n < 0: raise ValueError("negative")
  n
proc checked*(b: Box): int = positive(b.count)

proc both(b: Box): int {.def.} =
  if b.flagged: return -1
  b.deep
