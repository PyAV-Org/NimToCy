## `{.codegenDecl.}` is a proc's whole C header, as Nim's is: `$1` its
## result's type, `$2` its name, `$3` its parameters (or `$#` each in
## turn), its linkage too. A `when` on the system picks one per target.

when defined(windows):
  {.pragma: hot, codegenDecl: "static __inline $# $#$#".}
else:
  {.pragma: hot, codegenDecl: "static inline __attribute__((hot)) $1 $2$3".}

proc twice(x: int): int {.hot.} = 2 * x

# (its linkage is the pattern's: here none, an extern C function)
proc thrice(x: int): int {.codegenDecl: "$1 $2$3".} = 3 * x

proc interleave(dst, a, b: ptr UncheckedArray[uint8]; n: int) {.hot.} =
  for i in 0 ..< n:
    dst[2*i] = a[i]
    dst[2*i+1] = b[i]

proc check*(x: int): int {.def.} = twice(x) + thrice(x)

proc mixed*(): int {.def.} =
  var a = [1'u8, 3, 5]
  var b = [2'u8, 4, 6]
  var d: array[6, uint8]
  interleave(cast[ptr UncheckedArray[uint8]](addr d), cast[ptr UncheckedArray[uint8]](addr a),
    cast[ptr UncheckedArray[uint8]](addr b), 3)
  for x in d: result = result * 10 + int(x)
