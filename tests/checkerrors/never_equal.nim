# Values that are never equal: Nim's checker says so too
type Color = enum
  RED
  GREEN

proc f(s: PyStr; n: PyInt; c: cint; b: PyBytes; a: Color; o: PyObject;
       t: PyStr): cint =
  if s == n: return 1
  if s != c: return 2
  if b == s: return 3
  if a == s: return 4
  # fine
  if s == o: return 5
  if s == t: return 6
  if o == 3: return 7
  if a == RED: return 8
  return 0
