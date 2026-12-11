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

# a comparison of the two is as much a mismatch
proc same(a: cint, b: bool, flags: Flags): cint =
  if a == b:
    return 1
  if b >= a:
    return 2
  if flags != b:
    return 3
  if (a != 0) == b:
    return 4
  return 0

# a pointer compares with `nil`, not with an integer
proc held(at: ptr uint8): cint =
  if at == 0:
    return 1
  if at == nil:
    return 2
  return 0
