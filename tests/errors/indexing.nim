# Indexes out of bounds as written (`p[^1]` of a pointer is Nim's error:
# see checkerrors/indexing_ptr.nim)
proc f(xs: PyList; a: array[4, cint]; p: ptr cint; b: PyBytes; d: PyDict;
       s: ptr cchar; t: PyTuple; q: seq[cint]; name: PyStr) =
  discard xs[-1]
  discard a[-1]
  discard b[-2..^1]
  discard xs[^0]
  discard t[-1]
  discard q[-1]
  discard name[-1]
  discard xs[1..^0]
  xs[-1] = 3
  discard p[-1]   # C pointer arithmetic
  discard d[-1]   # a key
  discard s[0..^1]   # a C string, to its NUL
  discard xs[^1]
