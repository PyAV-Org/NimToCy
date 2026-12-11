# A C function's array parameter takes an array of any length or a pointer.
{.push header: "string.h", importc, nogil.}
proc memcmp(a, b: array[4, Const[uint8]]; n: csize_t): cint
{.pop.}

proc same(p: ptr uint8): bool =
  var four: array[4, uint8]
  var eight: array[8, uint8]
  return memcmp(four, eight, 4) == 0 and memcmp(p, four, 4) == 0
