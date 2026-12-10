proc f(xs: PyList; a: array[4, cint]; p: ptr cint; b: PyBytes; d: PyDict; s: ptr cchar) =
  discard xs[-1]
  discard a[-1]
  discard b[-2..^1]
  discard xs[^0]
  discard p[^1]
  discard p[-1]   # C pointer arithmetic
  discard d[-1]   # a key
  discard s[0..^1]   # a C string, to its NUL
