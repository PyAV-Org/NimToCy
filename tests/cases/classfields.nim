## A `{.public.}` field of a class type: Python may not set it to None
## (nor delete it), unless it is declared `OrNone[T]`.

type
  Inner* = ref object of RootObj
    n*: int
  Box* = ref object of RootObj
    inner* {.public.}: Inner
    maybe* {.public.}: OrNone[Inner]

method size*(self: Inner): int {.base, cpdef.} = self.n

proc innerSize*(b: Box): int {.def.} = b.inner.size()
