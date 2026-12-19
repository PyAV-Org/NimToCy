# `b"..."` is Python's bytes literal, which Nim has not
proc tag(): PyBytes {.def.} =
  b"cuda"

proc key(): PyObject {.def.} =
  b"none"
