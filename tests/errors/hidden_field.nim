from priv/gadget import Gadget

proc peek(g: Gadget): cint =
  return g.serial + g.secret
