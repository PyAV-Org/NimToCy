## Special methods: Python's operators and builtins on a class.

type
  Bag* = ref object of RootObj
    items: PyList
    tag {.readonly.}: cint

proc `=cinit`(self: Bag) =
  self.items = PyList()

proc `=init`(self: Bag; tag: cint = 0) =
  self.tag = tag

proc `=repr`(self: Bag): PyStr = "Bag(" & $self.tag & ")"

proc `$`(self: Bag): PyStr = "bag of " & $len(self.items)

proc len(self: Bag): int = len(self.items)

proc `[]`(self: Bag; i: int): PyObject = self.items[i]

proc `[]=`(self: Bag; i: int; v: PyObject) =
  self.items[i] = v

proc `=del`(self: Bag; i: int) =
  discard self.items.pop(i)

proc contains(self: Bag; x: PyObject): bool = x in self.items

proc `=bool`(self: Bag): bool = self.tag != 0

proc `=eq`(self: Bag; other: Bag): bool = self.tag == other.tag

proc `=lt`(self: Bag; other: Bag): bool = self.tag < other.tag

proc `=hash`(self: Bag): int = int(self.tag) * 31

proc `=call`(self: Bag; x: PyObject): int =
  self.items.add x
  len(self)

proc `=neg`(self: Bag): Bag =
  result = Bag()
  result.tag = -self.tag

proc sizeOf*(b: Bag): int {.def.} = len(b)

type Tally* = ref object of Bag

proc `=lt`(self: Tally; other: Bag): bool = self.tag > other.tag

proc made*(t: cint): Bag {.def.} = Bag(t)

proc madeBy*(t: cint): Bag {.def.} = Bag(tag = t)

proc listOf*(b: Bag): PyList {.def.} = PyList(b)
