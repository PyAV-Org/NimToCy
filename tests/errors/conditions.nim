# A pointer or a class's instance is no `bool` (one alone in a condition
# is Nim's error: see checkerrors/conditions.nim)
type Box = ref object of RootObj
  n: int

type Bag = ref object of RootObj
  items: PyList

proc len(self: Bag): int = len(self.items)

proc pointers(p: ptr cint; b: Box; bag: Bag; xs: PyList): int =
  if p:
    return 1
  if not p or b:
    return 2
  while b and xs:
    return 3
  if bag and xs:
    return 4
  let n = (if p: 5 else: 6)
  if p != nil and b != nil and xs:
    return n
  0

proc described(p: ptr cint): PyStr =
  fmt"""
  ptr {(if p: 1 else: 2)}"""
