## A seq of objects that hold Python objects: its items aren't owned yet.

type Named = object
  name: PyStr

proc names*(): int {.def.} =
  var ns = @[Named(name: "a")]
  ns.len
