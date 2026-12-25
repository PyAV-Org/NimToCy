## A constant tuple that holds a seq: what Nim makes of the seq when
## compiling is C's array of its items, which is no seq of the tuple's.

const one = ("a", @[1, 2])

proc summed*(): int {.def.} =
  let t = one
  for x in t[1]: result += x
