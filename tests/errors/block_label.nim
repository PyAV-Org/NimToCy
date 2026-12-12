proc f(n: cint): cint =
  block here:
    if n == 0:
      break there
  let v = block:
    if n == 1:
      break
    n
  return v
