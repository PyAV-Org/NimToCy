## A `for` over an array that a member of C's enum sizes: only C knows its
## length.

type SendKind {.importc: "PySendResult", header: "Python.h".} = enum
  PYGEN_NEXT

var counts: array[PYGEN_NEXT, int]

proc total*(): int {.def.} =
  for c in counts: result += c
