## A seq of arrays: C can't assign an array, as a seq's item would be.

proc rows*(): int {.def.} =
  var rs = @[[1, 2], [3, 4]]
  rs.len
