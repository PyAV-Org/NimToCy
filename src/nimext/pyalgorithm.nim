## For Nim's checker and nimext: `std/algorithm`'s procs of a Python
## object, which a module that imports `std/algorithm` has besides Nim's
## own of an `openArray` (a `seq` keeps those). Each has no body: nimext has
## its C.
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

# Of a comparison, `cmp(x, y)`: below 0 where `x` goes first, as Nim's. A
# module's proc is a C function (`cdecl`); a lambda that reads the proc's
# variables, a closure.
type
  PyCmp* = proc (x, y: PyObject): int {.cdecl.}
  PyCmpClosure* = proc (x, y: PyObject): int {.closure.}

proc sorted*(a: PyObject; cmp: PyCmp; order = SortOrder.Ascending): PyList {.capi: "__ntc_sorted_cmp(#1, (void *)$2, NULL, $3)".} =
  ## Python's `sorted(a, key=functools.cmp_to_key(cmp))` (`reverse=True` of
  ## `Descending`).
  discard
proc sorted*(a: PyObject; cmp: PyCmpClosure; order = SortOrder.Ascending): PyList {.capi: "__ntc_sorted_cmp(#1, NULL, #2, $3)".} =
  discard
proc sort*(a: PyList; cmp: PyCmp; order = SortOrder.Ascending) {.capi: "__ntc_sort_cmp(#1, (void *)$2, NULL, $3)".} =
  ## Python's `a.sort(key=functools.cmp_to_key(cmp))`.
  discard
proc sort*(a: PyList; cmp: PyCmpClosure; order = SortOrder.Ascending) {.capi: "__ntc_sort_cmp(#1, NULL, #2, $3)".} =
  discard
proc isSorted*(a: PyObject; cmp: PyCmp; order = SortOrder.Ascending): bool {.capi: "__ntc_is_sorted_cmp(#1, (void *)$2, NULL, $3)".} =
  ## Whether `cmp` of each item and the next is not above 0 (below, of
  ## `Descending`).
  discard
proc isSorted*(a: PyObject; cmp: PyCmpClosure; order = SortOrder.Ascending): bool {.capi: "__ntc_is_sorted_cmp(#1, NULL, #2, $3)".} =
  discard
proc lowerBound*(a: PyObject; key: auto; cmp: PyCmp): int {.capi: "__ntc_bound_cmp(#1, #2, (void *)$3, NULL, 0)".} =
  ## The first index of `a` whose item's `cmp` with `key` is not below 0.
  discard
proc lowerBound*(a: PyObject; key: auto; cmp: PyCmpClosure): int {.capi: "__ntc_bound_cmp(#1, #2, NULL, #3, 0)".} =
  discard
proc upperBound*(a: PyObject; key: auto; cmp: PyCmp): int {.capi: "__ntc_bound_cmp(#1, #2, (void *)$3, NULL, 1)".} =
  ## The first index of `a` whose item's `cmp` with `key` is above 0.
  discard
proc upperBound*(a: PyObject; key: auto; cmp: PyCmpClosure): int {.capi: "__ntc_bound_cmp(#1, #2, NULL, #3, 1)".} =
  discard
proc binarySearch*(a: PyObject; key: auto; cmp: PyCmp): int {.capi: "__ntc_bsearch_cmp(#1, #2, (void *)$3, NULL)".} =
  ## An index of `a` whose item's `cmp` with `key` is 0 (the first), or -1.
  discard
proc binarySearch*(a: PyObject; key: auto; cmp: PyCmpClosure): int {.capi: "__ntc_bsearch_cmp(#1, #2, NULL, #3)".} =
  discard

# Of a seq (or an array, an openArray) and a `cmp` that is a proc of the
# module's, a C function: Nim's `sort` and `sorted`, which take a closure.
proc sort*[T](a: var openArray[T]; cmp: proc (x, y: T): int {.cdecl.};
              order = SortOrder.Ascending) =
  ## Nim's `sort(a, cmp, order)`: its merge sort, by `cmp`.
  discard
proc sorted*[T](a: openArray[T]; cmp: proc (x, y: T): int {.cdecl.};
                order = SortOrder.Ascending): seq[T] =
  ## Nim's `sorted(a, cmp, order)`.
  discard
