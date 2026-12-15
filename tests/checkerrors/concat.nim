# `+` joins strings in Python, not in Nim: Nim's checker says so too
proc f(s: PyStr; b: PyBytes; n: cint): PyStr =
  var x = s + s
  x += "!"
  var y = b + b
  y += b
  result = n + s
  result = $n + "th"
  # fine
  var z = s & s
  z &= "!"
  var w = b & b
  w &= b
  result = x & z
