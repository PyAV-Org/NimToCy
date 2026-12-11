## More of Python's forms that the checker reads as Python does: `*args`
## and `**kwargs` passed on, generators, `Literal`, `x == nil` of a `str`,
## an exception class that a module makes, `for k, v in d.items()`.
from py/typing import Iterator, Literal

let Mode = Literal["fast", "slow"]

let QuietError = builtins.`type`("QuietError", (ValueError,), {:})

proc join(sep: PyStr; parts: varargs[PyObject]; kwargs: PyKwargs): PyStr {.def.} =
  let last = kwargs.get("last")
  let text = sep.join(parts)
  if last == nil:
    return text
  return text & sep & last

proc dashed(args: varargs[PyObject]; kwargs: PyKwargs): PyStr {.def.} =
  return join("-", *args, **kwargs)

iterator evens(limit: cint): Iterator[PyInt] {.def.} =
  if limit <= 0:
    return
  for i in range(limit):
    if i mod 2 == 0:
      yield i

proc speed(mode: Mode; _: KwOnly; scale: cint = 1): cint {.def.} =
  if mode == "fast":
    return 10 * scale
  return scale

proc swapped(pairs: PyDict): PyDict {.def.} =
  let res = PyDict()
  for k, v in pairs.items():
    res[v] = k
  return res

proc quiet(x: PyObject): PyStr {.def.} =
  try:
    if x == nil:
      raise QuietError("nothing")
    return "something"
  except QuietError as e:
    return str(e)
