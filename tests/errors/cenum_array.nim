## An array indexed by all of C's enum: its values are C's, not Nim's.

type SendKind {.importc: "PySendResult", header: "Python.h".} = enum
  PYGEN_RETURN
  PYGEN_NEXT

proc counts*(): int {.def.} =
  var c: array[SendKind, int]
  c[PYGEN_NEXT] = 1
  c[PYGEN_NEXT]
