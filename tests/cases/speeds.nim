# `{.optimization: speed.}`, a statement of the module: its C file starts
# with the marker `/* nimtocy: optimization=speed */`, which tells the
# build to compile that file faster (`-O3` under GCC, `-O2` under clang).
# Only this module's: Nim's raises the whole build's.

{.optimization: speed.}

proc interleave(dst, a, b: ptr UncheckedArray[uint16]; n: int) =
  for i in 0 ..< n:
    dst[2*i] = a[i]
    dst[2*i+1] = b[i]

proc interleaved*(a, b: seq[int]): seq[int] {.def.} =
  let n = min(a.len, b.len)
  var x, y: seq[uint16]
  var d = newSeq[uint16](2 * n)
  for i in 0 ..< n:
    x.add uint16(a[i])
    y.add uint16(b[i])
  if n > 0:
    interleave(cast[ptr UncheckedArray[uint16]](addr d[0]),
      cast[ptr UncheckedArray[uint16]](addr x[0]),
      cast[ptr UncheckedArray[uint16]](addr y[0]), n)
  for v in d: result.add int(v)
