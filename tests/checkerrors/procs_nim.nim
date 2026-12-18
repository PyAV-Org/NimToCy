# What Nim's checker tells of a class's procs: a proc that takes no
# such argument, two procs of one name to Nim, pragmas Nim has not.
type Gadget = ref object of RootObj
  serial: cint

proc wipe(fd: cint) = discard

proc use(g: Gadget) =
  g.wipe()

type Twice = ref object of RootObj
  n: int

proc to_text(self: Twice): PyStr {.def.} = "t"
proc toText(self: Twice): PyStr {.def.} = "T"

type Opened = ref object of RootObj
method reset(self: Opened) {.cpdef, final.} = discard

type Kept = ref object of RootObj
proc make(_: typedesc[Kept]): Kept {.def, staticmethod.} = Kept()
