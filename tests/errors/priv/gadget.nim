type Gadget* = ref object of RootObj
  serial*: cint
  secret: cint
  label {.readonly.}: PyStr

proc polish(self: Gadget) =
  self.serial += 1

proc shine*(self: Gadget) =
  self.serial += 2
