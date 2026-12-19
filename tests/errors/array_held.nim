## An array of many objects: each is copied and released by itself.

proc many*(): int {.def.} =
  var xs: array[17, PyObject]
  xs.len
