# C code of the module's own, in a push's `verbatim`: Cython's
# `cdef extern from *` with a string. What the push declares is that code's.
{.push importc, verbatim: """
    #include <stddef.h>
    #define NTC_VERB_SCALE 3
    typedef struct ntc_verb_pair { int a; int b; } ntc_verb_pair;
    typedef enum ntc_verb_mode { NTC_VERB_OFF, NTC_VERB_ON = 5 } ntc_verb_mode;
    static inline int ntc_verb_sum(ntc_verb_pair p) { return p.a + p.b; }
    static int ntc_verb_count = 7;
""".}

type ntc_verb_pair* = object
  a*, b*: cint

type ntc_verb_mode* = enum
  NTC_VERB_OFF
  NTC_VERB_ON

let NTC_VERB_SCALE*: cint
var ntc_verb_count: cint
proc ntc_verb_sum*(p: ntc_verb_pair): cint

{.pop.}

# With a header too: its code comes after the header.
{.push header: "<limits.h>", importc, verbatim: "#define NTC_VERB_BITS (CHAR_BIT * 2)\n".}
let NTC_VERB_BITS*: cint
{.pop.}

# (after a `pop`, a type is the module's own again)
type Plain = object
  a, b: cint

proc summed(a, b: cint): cint {.def.} =
  var p: ntc_verb_pair
  p.a = a
  p.b = b
  return ntc_verb_sum(p) * NTC_VERB_SCALE

proc mode(on: bool): cint {.def.} =
  let m = if on: NTC_VERB_ON else: NTC_VERB_OFF
  return cint(m)

proc counted(): cint {.def.} =
  ntc_verb_count += 1
  return ntc_verb_count

proc bits(): cint {.def.} =
  return NTC_VERB_BITS

proc plain(a, b: cint): cint {.def.} =
  let p = Plain(a: a, b: b)
  return p.a - p.b
