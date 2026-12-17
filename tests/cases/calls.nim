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

# `type(x)`, Python's builtin of one argument: x's type at once, and
# `type(x) is C` a compare in C; any other builtin, taken as the module starts
proc bothInts*(a, b: PyObject): bool {.def.} =
  builtins.type(a) is PyInt and builtins.type(b) isnot PyFloat
proc typeName*(a: PyObject): PyStr {.def.} = builtins.type(a).`=name`
proc sized*(a: PyObject): int {.def.} = builtins.len(a)

# a `var` parameter of a Python type: the caller's variable, which the proc
# rebinds (in C a `PyObject **`; to Cython the proc gives its new value
# back, which the call stores)
type Holder* = ref object
  held*: PyObject

proc bumped(acc: var PyObject; n: int): int =
  acc = acc + n
  n * 2

proc swapPair(a, b: var PyObject) =
  (a, b) = (b, a)

proc stopEarly(acc: var PyObject; n: int): int =
  acc = n
  if n > 3:
    return -1
  acc = acc * 10
  result = n

proc rebound(acc: var PyObject; n: int): int =
  result = bumped(acc, n)   # (passed on: the caller's variable)
  inc result

proc varArgs*(): PyTuple {.def.} =
  var total: PyObject = 1
  let r = bumped(total, 5)
  var x: PyObject = PyList()
  var y: PyObject = "y"
  swapPair(x, y)
  let h = Holder()
  h.held = 7
  discard bumped(h.held, 1)
  var e: PyObject = nil
  let e1 = stopEarly(e, 5)
  var f: PyObject = nil
  let f1 = stopEarly(f, 2)
  var g: PyObject = 0
  let g1 = rebound(g, 4)
  (r, total, x, y, h.held, e1, e, f1, f, g1, g)
