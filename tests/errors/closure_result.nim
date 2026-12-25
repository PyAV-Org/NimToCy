## A closure takes no `result` of the proc around it (Nim's own error, of
## its lambda lifting, which nimext does not run).

proc summed*(): int {.def.} =
  result = 5
  let add = proc (k: int) = result += k
  add(3)
