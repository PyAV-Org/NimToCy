## A generic iterator, which nimc makes no generator of.

iterator upto[T](n: T): T =
  var i = T(0)
  while i < n:
    yield i
    inc i

proc use*(n: int): int {.def.} =
  for i in upto(n): result += i
