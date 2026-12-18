# `break` names a block that is not around it
proc f(n: cint): cint =
  block here:
    if n == 0:
      break there
  return n
