# C tuples of Python objects: a variable owns its items; a call's tuple is
# held until the statement ends; a literal lends what it reads
proc mk(s: PyObject): PyObject = [s, s]

proc t1*(s: PyObject): PyObject {.def.} =
  var x: PyObject = nil
  var y: PyObject = nil
  (x, y) = (mk(s), mk(s))
  return (x, y)

proc t2*(s: PyObject): PyObject {.def.} =
  let (x, y) = (mk(s), mk(s))
  return (x, y)

proc t3*(s: PyObject): PyObject {.def.} =
  let t = (mk(s), 3)
  return t[0]

proc pair(s: PyObject): (PyObject, int) =
  return (mk(s), 3)

proc t4*(s: PyObject): PyObject {.def.} =
  let (a, n) = pair(s)
  return (a, n)

proc t5*(s: PyObject): PyObject {.def.} =
  var t = pair(s)
  t = pair(s)
  t = (mk(s), 4)
  return t[0]

proc swapped*(a, b: PyObject): PyTuple {.def.} =
  var x = a
  var y = b
  (x, y) = (y, x)
  (x, y)

proc tupDef*(t: (PyObject, int)): PyObject {.def.} = t[0]

proc tupBack*(s: PyObject): (PyObject, int) {.def.} = (mk(s), 2)

proc nested(s: PyObject): ((PyObject, int), PyObject) = ((mk(s), 1), s)

proc t6*(s: PyObject): PyObject {.def.} =
  var t = nested(s)
  let inner = t[0]
  t = nested(s)
  discard nested(s)
  (inner[0], t[1])

proc pick(c: bool; s: PyObject): (PyObject, int) =
  if c: (mk(s), 1) else: (s, 2)

proc t7*(c: bool; s: PyObject): PyObject {.def.} =
  var r = (if c: pick(c, s) else: (s, 0))
  for i in 0 ..< 3:
    let k = pick(i mod 2 == 0, s)
    r = k
  r[0]

proc boom(s: PyObject): (PyObject, int) =
  result = (mk(s), 1)
  discard result[0][99]

proc t8*(s: PyObject): PyObject {.def.} =
  try:
    let t = boom(s)
    return t[0]
  except IndexError:
    return "caught"

proc t9*(xs: PyObject): PyObject {.def.} =
  var acc: PyObject = 0
  for item in xs:
    let (a, (b, c)) = item
    acc = acc + c
    discard (a, b)
  acc
