# A class's instance is no `bool` (one alone in a condition is Nim's error:
# see checkerrors/conditions.nim; a pointer is Nim's too: truth_ptr.nim)
type Box = ref object of RootObj
  n: int

type Bag = ref object of RootObj
  items: PyList

proc len(self: Bag): int = len(self.items)

proc instances(b: Box; bag: Bag; xs: PyList): int =
  if not xs or b:
    return 2
  while b and xs:
    return 3
  if bag and xs:
    return 4
  if b != nil and bag != nil and xs:
    return 5
  0
