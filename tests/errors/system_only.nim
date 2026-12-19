## An error in one system's branch: said once, with the system it is for.

proc many*(): int {.def.} =
  when defined(windows):
    var xs: array[17, PyObject]
    xs.len
  else:
    0
