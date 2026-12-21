# A field of a class type that is not `OrNone[T]` is never nil: storing
# nil there is an error, and so is a test of it for nil (but where
# `=destroy` may find it cleared by the GC).

type
  Inner* = ref object of RootObj
    n*: int
  Box* = ref object of RootObj
    inner* {.readonly.}: Inner   # (not OrNone[Inner]: a comment)
    maybe*: OrNone[Inner]
  Held* = ref object of RootObj
    inner: Inner

proc `=destroy`(self: Held) =
  if self.inner != nil: discard self.inner.n

proc clear*(b: Box) {.def.} =
  b.inner = nil
  b.maybe = nil
  b.inner = Inner()

proc tested*(b: Box): bool {.def.} =
  if b.maybe == nil: return false
  if b.inner != nil: return true
  b.inner.isNil
