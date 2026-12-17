## For `nimtocy --check` and nimc: `std/algorithm`'s procs of a Python
## object, which a module that imports `std/algorithm` has besides Nim's
## own of an `openArray` (a `seq` keeps those). Each has no body: nimc has
## its C, and the translator its Python (see `stdProcs` in translate.nim).
## A sequence is any of Python's (a list, a tuple, a str); `sorted` and
## `reversed` take any iterable, as Python's do, and give a list.

import std/algorithm

proc sorted*(a: PyObject; order = SortOrder.Ascending): PyList {.capi: "__ntc_sorted(#1, $2)".} =
  ## Python's `sorted(a)`, or `sorted(a, reverse=True)` of `Descending`.
  discard
proc reversed*(a: PyObject): PyList {.capi: "__ntc_reversed(#1)".} =
  ## A list of `a`'s items, the last first (Python's `list(reversed(a))`).
  discard
proc sort*(a: PyList; order = SortOrder.Ascending) {.capi: "__ntc_list_sort(#1, $2)".} =
  ## Python's `a.sort()`, or `a.sort(reverse=True)` of `Descending`.
  discard
proc reverse*(a: PyList) {.capi: "PyList_Reverse(#1)".} =
  ## Python's `a.reverse()`.
  discard
proc isSorted*(a: PyObject; order = SortOrder.Ascending): bool {.capi: "__ntc_is_sorted(#1, $2)".} =
  ## Whether each item of the sequence `a` is `<=` the next (`>=` of
  ## `Descending`).
  discard
proc lowerBound*(a: PyObject; key: auto): int {.capi: "__ntc_bound(#1, #2, 0)".} =
  ## The first index of the sorted sequence `a` whose item is not `< key`
  ## (Python's `bisect.bisect_left`).
  discard
proc upperBound*(a: PyObject; key: auto): int {.capi: "__ntc_bound(#1, #2, 1)".} =
  ## The first index of the sorted sequence `a` whose item is not `<= key`
  ## (Python's `bisect.bisect_right`).
  discard
proc binarySearch*(a: PyObject; key: auto): int {.capi: "__ntc_binary_search(#1, #2)".} =
  ## An index of the sorted sequence `a` whose item `== key` (the first), or
  ## -1.
  discard
