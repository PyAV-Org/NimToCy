# A pointer has no end to count from
proc f(p: ptr cint) =
  discard p[^1]
