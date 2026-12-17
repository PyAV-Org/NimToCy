## std/algorithm's procs of a Python object, which exist only where
## `std/algorithm` is imported, as in Nim (a `seq` keeps Nim's own), and
## Python's builtins, which a Nim file imports by name.
import std/algorithm
from py/builtins import reversed as pyReversed

proc ordered(xs: PyObject): PyList {.def.} = sorted(xs)
proc downward(xs: PyObject): PyList {.def.} = xs.sorted(Descending)
proc named(xs: PyObject): PyList {.def.} = sorted(xs, order = SortOrder.Descending)
proc backward(xs: PyObject): PyList {.def.} = reversed(xs)
proc backwardList(xs: PyList): PyList {.def.} = xs.reversed
proc sortedIn(xs: PyList; down: bool): PyList {.def.} =
  var ys = PyList(xs)   # (a copy: a `PyList` is a reference)
  if down: ys.sort(Descending) else: ys.sort()
  ys
proc sortedOwn(xs: PyList): PyList {.def.} =
  xs.sort()     # (the caller's list, sorted)
  xs
proc reversedIn(xs: PyList): PyList {.def.} =
  var ys = xs
  reverse(ys)
  ys
proc ascends(xs: PyObject): bool {.def.} = isSorted(xs)
proc descends(xs: PyObject): bool {.def.} = xs.isSorted(Descending)
proc bounds(xs: PyObject; key: PyObject): PyTuple {.def.} =
  (lowerBound(xs, key), xs.upperBound(key), binarySearch(xs, key))
proc boundsOf(xs: PyList; key: int): int {.def.} =
  lowerBound(xs, key) * 100 + binarySearch(xs, key)

# Python's builtin, imported: an iterator
proc pyBackward(xs: PyObject): PyList {.def.} =
  result = PyList()
  for x in pyReversed(xs): result.add x

# Of a comparison: a proc of the module, a `def` one, a lambda, a closure
proc byLen(a, b: PyObject): int = len(a) - len(b)
proc byLenDef(a, b: PyObject): int {.def.} = len(a) - len(b)
proc lenSorted(xs: PyObject): PyList {.def.} = sorted(xs, byLen)
proc lenSortedDown(xs: PyObject): PyList {.def.} = xs.sorted(byLenDef, Descending)
proc lambdaSorted(xs: PyObject): PyList {.def.} =
  sorted(xs, proc (a, b: PyObject): int = len(b) - len(a))
proc scaledSorted(xs: PyObject; k: int): PyList {.def.} =
  sorted(xs, proc (a, b: PyObject): int = (len(a) - len(b)) * k)
proc lenSortedIn(xs: PyList): PyList {.def.} =
  var ys = xs
  ys.sort(byLen, order = Descending)
  ys
proc lenOrdered(xs: PyObject): PyTuple {.def.} =
  (isSorted(xs, byLen), xs.isSorted(byLen, Descending))
proc lenBounds(xs: PyObject; key: PyObject): PyTuple {.def.} =
  (lowerBound(xs, key, byLen), xs.upperBound(key, byLenDef),
   binarySearch(xs, key, proc (a, b: PyObject): int = len(a) - len(b)))
proc failing(a, b: PyObject): int =
  raise newException(ValueError, "no order")
proc failSorted(xs: PyObject): PyList {.def.} = sorted(xs, failing)
proc failBound(xs: PyObject): int {.def.} = lowerBound(xs, xs, failing)

# Nim's own `cmp`: 0 where `a == b`, else -1 where `a < b`, else 1
proc downSorted(xs: PyObject): PyList {.def.} =
  sorted(xs, proc (a, b: PyObject): int = cmp(b, a))
proc cmpSorted(xs: PyObject): PyList {.def.} = sorted(xs, cmp)
proc cmps(a, b: PyObject; i, j: int; x, y: float): PyTuple {.def.} =
  (cmp(a, b), cmp(i, j), cmp(x, y), cmp(j, i))
