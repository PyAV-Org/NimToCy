# `and` and `or` of an integer and a `bool`: one is bitwise, the other logical
proc pick(a: cint, b: bool): cint =
  if a and b:
    return 1
  if b or a:
    return 2
  if (a and 4) != 0 and b:
    return 3
  return 0

type Flags = enum
  FLAG_A = 1
  FLAG_B = 2

proc masked(flags: Flags, b: bool): cint =
  if b and (flags and FLAG_A):
    return 1
  if b and (flags and FLAG_B) != 0:
    return 2
  return 0
