## Python's objects in procs: str, list, dict and None, and their errors.

proc greet*(name: PyStr): PyStr {.def.} =
  "hello, " & name

proc count*(xs: PyList): int {.def.} = len(xs)

proc firstOr*(xs: PyList; default: PyObject): PyObject {.def.} =
  if len(xs) == 0:
    return default
  xs[0]

proc squares*(n: cint): PyList {.def.} =
  result = PyList()
  for i in 0 ..< n:
    result.append(i * i)

proc lookup*(d: PyDict; key: PyStr): PyObject {.def.} = d[key]

proc tally*(words: PyList): PyDict {.def.} =
  result = PyDict()
  for w in words:
    result[w] = result.get(w, 0) + 1

proc isNone*(x: PyObject): bool {.def.} = x == nil

proc shout*(s: PyStr): PyStr {.def.} = s.upper() & "!"

proc describe*(x: PyObject): PyStr {.def.} = "<" & $x & ">"

proc safeLookup*(d: PyDict; key: PyStr): PyObject {.def.} =
  try:
    return d[key]
  except KeyError:
    return nil
