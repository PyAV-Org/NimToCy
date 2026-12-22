## An array of many objects: each is copied and released by itself.

proc many*(): int {.def.} =
  var xs: array[65, PyObject]
  xs.len
