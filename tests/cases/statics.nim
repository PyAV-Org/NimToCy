## Class-level procs: static and class methods, `=new`, and Python's
## special names, of a class and of an object.

type
  Dial* = ref object of RootObj
    turns {.readonly.}: cint

proc fresh(cls: typedesc[Dial]; turns: cint): Dial {.def.} =
  result = Dial()
  result.turns = turns

proc kind(cls: typedesc[Dial]): PyObject {.def, classmethod.} =
  return cls.`=name`

proc `=class_getitem`(cls: typedesc[Dial]; item: PyObject): PyObject = item

proc `=format`(self: Dial; spec: PyStr): PyStr = "dial:" & spec

proc `=iter`(self: Dial): Dial = self

proc `=next`(self: Dial): cint =
  if self.turns <= 0:
    raise StopIteration()
  self.turns -= 1
  self.turns + 1

type Sized* = ref object of RootObj
  size: cint
  inited: bool

proc `=cinit`(self: Sized; size: cint = 0) =
  self.size = size

proc `=init`(self: Sized; size: cint = 0) =
  self.inited = true

proc sizedRaw*(n: cint): Sized {.def.} = Sized.`=new`(Sized, n)

proc sizedSize*(s: Sized): cint {.def.} = s.size

# what `=new` makes is a `Sized`: its C fields, of a `let` (not a Python
# object's attributes)
proc rawSizes*(n: cint): cint {.def.} =
  let s = Sized.`=new`(Sized, n)
  s.size += 1
  result = s.size + cint(s.inited)

proc sizedInited*(s: Sized): bool {.def.} = s.inited

proc made*(): Dial {.def.} = Dial.fresh(1)

proc dialName*(): PyObject {.def.} = Dial.`=qualname`

proc nameOf*(d: Dial): PyStr {.def.} = d.className & " of " & d.classModule

proc formatted*(d: Dial): PyStr {.def.} = d.`=format`("x")

proc kindVia*(): PyObject {.def.} = Dial.kind()
