## A proc whose result is an array: C returns none.

proc arr(x: int): array[3, int] =
  result[0] = x

proc use*(x: int): int {.def.} = arr(x)[0]
