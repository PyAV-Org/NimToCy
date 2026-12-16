# `block:`, `block name:` with `break name`, and a block as a value
proc a(n: cint): cint =
  block:
    let x = n + 1
    result = x
  block found:
    for i in 0 ..< n:
      for j in 0 ..< n:
        if i * j == 6:
          result = i
          break found
    result = -1

proc b(n: cint): cint =
  block early:
    if n == 0:
      break early
    result = n
  return result

proc c(n: cint): cint =
  result = 0
  for i in 0 ..< n:
    block step:
      if i == 2:
        continue
      if i == 5:
        break step
      block inner:
        if i == 7:
          break inner
        result += 1
      result += i
    result += 100

proc d(n: cint): cint =
  block:
    if n > 3:
      return 1
    2
proc e(n: cint): cint =
  let v = block:
    let t = n * 2
    t + 1
  var w: cint = 0
  w = block:
    let t = v + 1
    t * t
  let t = w
  return block:
    let u = t + v
    u

# a `while` inside a block that a `continue` passes
proc f(n: cint): cint =
  var i: cint = 0
  result = 0
  while i < n:
    i += 1
    block outer:
      block inner:
        if i == 3:
          continue
        if i == 4:
          break outer
        if i == 5:
          break inner
        result += 1
      result += 10
    result += 100

proc results*(n: cint): (cint, cint, cint, cint, cint, cint) {.def.} =
  (a(n), b(n), c(n), d(n), e(n), f(n))
