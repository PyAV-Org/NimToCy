## Nor a loop's variable that is lent, an item of a seq (Nim's own error).

proc kept*(): int {.def.} =
  var fs: seq[proc(): int]
  let nums = @[1, 2]
  for it in nums:
    fs.add proc(): int = it
  fs.len
