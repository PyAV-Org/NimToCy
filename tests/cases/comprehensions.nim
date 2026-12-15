## Loops that the translator makes comprehensions of, and loops over Python
## objects that unpack each item.

proc squares*(xs: PyObject): PyList {.def.} =
  var res = PyList()
  for x in xs:
    res.add x * x
  res

proc evens*(xs: PyObject): PyList {.def.} =
  var res = PyList()
  for x in xs:
    if x mod 2 == 0:
      res.add x
  res

proc index*(xs: PyObject): PyDict {.def.} =
  var res = PyDict()
  for i, x in enumerate(xs):
    res[x] = i
  res

proc upper*(words: PyObject): PySet {.def.} =
  var res = PySet()
  for w in words:
    res.add w.upper()
  res

proc pairs*(xs, ys: PyObject): PyList {.def.} =
  var res = PyList()
  for x in xs:
    for y in ys:
      res.add (x, y)
  res

proc swapped*(d: PyDict): PyDict {.def.} =
  var res = PyDict()
  for k, v in d.items():
    res[v] = k
  res

proc lengths*(rows: PyObject): PyList {.def.} =
  var lines = PyList()
  for name, n in rows:
    lines.append(name & "=" & $n)
  lines
