# A block that is a value can't be left by `break` (one named nowhere is
# Nim's error: see checkerrors/block_label.nim)
proc f(n: cint): cint =
  let v = block:
    if n == 1:
      break
    n
  return v

proc g(n: cint): cint =
  var w: cint = 0
  w = block here:
    if n == 1:
      break here
    n + 1
  return w

# fine: the break leaves the loop, not the block
proc h(n: cint): cint =
  let v = block:
    var k: cint = 0
    while true:
      if k > n: break
      inc k
    k
  return v
