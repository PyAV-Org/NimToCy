from priv/gadget import Gadget

proc peek(g: Gadget): cint =
  discard g.label
  return g.serial + g.secret
