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
  if bag:
    return 4
  let n = (if b: 5 else: 6)
  if p != nil and b != nil and xs:
    return n
  0

proc described(b: Box; p: ptr cint): PyStr =
  let line = &"box {(if b: 1 else: 0)}"
  line & fmt"""
  ptr {(if p: 1 else: 2)}"""
