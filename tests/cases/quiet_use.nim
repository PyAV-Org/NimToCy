from quiet_base import Box, flagged, count, bump, link, linked, deep, checked

proc score(b: Box, by: int): int {.def.} =
  ## -1 is a result here, not an error.
  if b.flagged: return -1
  b.bump(by)
  b.count

proc minusOne(b: Box): int {.def.} =
  b.bump(-b.count - 1)
  b.count + b.deep - b.count

proc chain(a, b: Box): bool {.def.} =
  let before = a.linked
  link(a, b)
  not before and a.linked

proc strict(b: Box): int {.def.} =
  b.checked
