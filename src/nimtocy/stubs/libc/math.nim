## For `nimtocy --check` only: what Cython's `libc.math` declares, as the Nim
## checker needs it. Nothing here is translated.

const
  M_PI* = 3.141592653589793
  INFINITY* = Inf
  NAN* = NaN

proc sqrt*(x: cdouble): cdouble = discard
proc pow*(x, y: cdouble): cdouble = discard
proc exp*(x: cdouble): cdouble = discard
proc log*(x: cdouble): cdouble = discard
proc log2*(x: cdouble): cdouble = discard
proc log10*(x: cdouble): cdouble = discard
proc sin*(x: cdouble): cdouble = discard
proc cos*(x: cdouble): cdouble = discard
proc tan*(x: cdouble): cdouble = discard
proc atan2*(y, x: cdouble): cdouble = discard
proc floor*(x: cdouble): cdouble = discard
proc ceil*(x: cdouble): cdouble = discard
proc round*(x: cdouble): cdouble = discard
proc trunc*(x: cdouble): cdouble = discard
proc fabs*(x: cdouble): cdouble = discard
proc fmod*(x, y: cdouble): cdouble = discard
proc lround*(x: cdouble): clong = discard
proc llround*(x: cdouble): clonglong = discard
proc isnan*(x: cdouble): bool = discard
proc isinf*(x: cdouble): bool = discard
