# Speed hints. `{.optimization: speed.}` does nothing (the build picks the
# C level). `{.noalias.}` is C's `restrict`, as Nim's C has it: a pointer
# parameter's or variable's, which lets a compiler vectorize (MSVC too).

{.optimization: speed.}

{.push optimization: speed.}
proc interleave(dst {.noalias.}, a {.noalias.}, b {.noalias.}: ptr UncheckedArray[uint16];
                n: int) =
  for i in 0 ..< n:
    dst[2*i] = a[i]
    dst[2*i+1] = b[i]
{.pop.}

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

proc summed*(xs: seq[int]): int {.def.} =
  var c: seq[cint]
  for x in xs: c.add cint(x)
  if c.len == 0: return 0
  let p {.noalias.} = cast[ptr UncheckedArray[cint]](addr c[0])
  var q {.noalias.}: ptr cint = nil   # (a `restrict` pointer that starts nil)
  q = addr c[^1]
  for i in 0 ..< c.len: result += int(p[i])
  result += 1000 * int(q[])
