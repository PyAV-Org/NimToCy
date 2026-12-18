# A class's instance alone is no `bool`: Nim's checker says so
type Box = ref object of RootObj
  n: int

proc f(b: Box): int =
  if b:
    return 1
  let n = (if b: 5 else: 6)
  n

proc described(b: Box): PyStr =
  &"box {(if b: 1 else: 0)}"
