## A module with a mistake that Nim's check finds: what imports it fails
## too.

type Box*[T] = object
  item: T

proc made*(): cint = missing
