## Python's errors and forms in procs: raise, except ... as, finally,
## f-strings, with, attributes, calls with keywords, literals.
import py/os

proc checked*(x: cint): cint {.def.} =
  if x < 0:
    raise ValueError("negative: " & $x)
  x * 2

proc reason*(d: PyDict; key: PyStr): PyStr {.def.} =
  try:
    discard d[key]
    return "found"
  except KeyError as e:
    return "missing " & $e

proc steps*(log: PyObject; fail: bool): PyStr {.def.} =
  try:
    log.append("start")
    if fail:
      raise RuntimeError("stop")
    log.append("done")
  finally:
    log.append("cleanup")
  "ok"

proc wrapped*(key: PyStr): PyObject {.def.} =
  try:
    return {"a": 1}[key]
  except KeyError:
    raise LookupError(key) from nil

proc label*(name: PyStr; n: cint): PyStr {.def.} = f"{name}={n:>4}!"

proc joined*(parts: PyList): PyStr {.def.} = "-".join(parts)

proc pathOf*(parts: PyList): PyStr {.def.} = os.path.join(*parts)

proc pair*(a, b: PyObject): PyTuple {.def.} = (a, b)

proc listed*(a: PyObject): PyList {.def.} = [a, a, 3]

proc counted*(a: PyStr): PyDict {.def.} = {"name": a, "len": len(a)}

proc sorts*(xs: PyObject): PyObject {.def.} =
  xs.sort(reverse = true)
  xs

proc has*(xs: PyList; x: PyObject): bool {.def.} = x in xs

proc held*(lock: PyObject; log: PyObject) {.def.} =
  with lock:
    log.append("inside")

proc heldQuiet*(lock: PyObject; n: cint): cint {.def.} =
  ## (a body that can't fail: its error path goes, and the flag of whether
  ## `__exit__` swallowed an error with it)
  var k = n
  with lock:
    k = k * 2 + 1
  k

proc early*(log: PyObject; n: cint): cint {.def.} =
  for i in 0 ..< n:
    try:
      if i == 1: continue
      if i == 3: break
      log.append(i)
    finally:
      log.append(-i)
  try:
    return n
  finally:
    log.append("end")

proc layered*(log: PyObject; d: PyDict): PyObject {.def.} =
  try:
    try:
      return d["k"]
    except KeyError:
      log.append("no k")
      raise ValueError("bad")
    finally:
      log.append("inner")
  except ValueError as e:
    log.append($e)
  nil

proc firstHeld*(lock: PyObject; xs: PyList): PyObject {.def.} =
  with lock:
    for x in xs:
      return x
  nil

proc heldValue*(lock: PyObject; x: PyObject): PyObject {.def.} =
  with lock:
    if x == nil:
      raise ValueError("none")
    else:
      return x

# an exception's class and one made of it, as values in a tuple (as
# `sys.exc_info()` gives them)
proc excInfo*(why: PyStr): PyObject {.def.} =
  (RuntimeError, RuntimeError("clock: ", why), nil)

# Nim's other defects are Python's `Exception`, as `CatchableError` is
proc defective*() {.def.} =
  raise newException(FieldDefect, "no such field")

# `except (A, B)` and `except` of a Python module's class: those classes
# only, not every exception (in C, the classes the branch's body reads)
from py/decimal import InvalidOperation

proc whichError*(f: PyObject): PyStr {.def.} =
  try:
    discard f()
    return "none"
  except (KeyError, ValueError) as e:
    return "kv " & $e
  except InvalidOperation:
    return "decimal"
  except (LookupError, TypeError):
    return "lookup"
  except Exception:
    return "other"
