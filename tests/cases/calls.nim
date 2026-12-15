## Calls of def procs as Python makes them: defaults, keywords, keyword-only
## parameters, `*args` and `**kwargs`, taken and passed on; `+=` of objects.

proc scaled*(x: cint; by: cint = 2; offset: float = 0.5): float {.def.} =
  float(x * by) + offset

proc greet*(name: PyStr; greeting: PyStr = "hello"): PyStr {.def.} =
  greeting & ", " & name

proc speed*(mode: PyStr; _: KwOnly; scale: cint = 1): cint {.def.} =
  if mode == "fast":
    return 10 * scale
  scale

proc joined*(sep: PyStr; parts: varargs[PyObject]; kwargs: PyKwargs): PyStr {.def.} =
  var words = PyList()
  for p in parts:
    words.append(str(p))
  for k in kwargs:
    words.append(k & "=" & str(kwargs[k]))
  sep.join(words)

proc counted*(args: varargs[PyObject]): int {.def.} = len(args)

proc second*(args: varargs[PyObject]): PyObject {.def.} = args[1]

proc passed*(args: varargs[PyObject]; kwargs: PyKwargs): PyStr {.def.} =
  joined("-", *args, **kwargs)

proc total*(xs: PyObject): PyObject {.def.} =
  var acc: PyObject = 0
  for x in xs:
    acc += x
  acc

proc grown*(xs: PyObject; x: PyObject): PyObject {.def.} =
  var ys = xs
  ys += [x]
  ys *= 2
  ys
