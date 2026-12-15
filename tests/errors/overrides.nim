## Nim dispatches a proc by its receiver's declared type: a subclass's proc
## or property named like its base's would never run through the base.
type Base* = ref object of RootObj
  n: cint

proc close(self: Base) {.def.} = discard
proc label(self: Base): PyStr {.def, property.} = "base"

type Sub* = ref object of Base

proc close(self: Sub) {.def.} = discard
proc label(self: Sub): PyStr {.def, property.} = "sub"
