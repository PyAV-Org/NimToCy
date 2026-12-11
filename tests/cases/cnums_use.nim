# A conversion to a type of an imported module, `lib.T(x)`, is a cast.
import cnums as lib

proc narrowed*(x: clong): cint =
  let n = lib.int_fast16_t(x)
  return cint(n)
