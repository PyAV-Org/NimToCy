## C's basic integer types need no import: each is cimported when used.

proc distance*(a, b: ptr cchar): ptrdiff_t {.raises: [].} =
  let first = cast[uintptr_t](a)
  let last = cast[uintptr_t](b)
  return ptrdiff_t(last - first)

proc widen*(x: int32_t): int64_t {.raises: [].} =
  return int64_t(x) * 2
