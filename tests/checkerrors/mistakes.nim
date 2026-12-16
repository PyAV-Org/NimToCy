## Mistakes the translator alone cannot see; `nim check` must catch them.

import py/math
from libav as lib import AVFilter, avfilter_filter_pad_count

type
  Counter = ref object of RootObj
    count: cint

proc bump(c: Counter; by: cint) =
  c.count = c.count + by

proc wrongArgType(c: Counter) {.def.} =
  c.bump("two")                       # string passed for cint

proc typo(c: Counter): cint {.def.} =
  result = c.cuont                    # misspelled field

proc padCount(f: ptr Const[AVFilter]): cuint {.nogil.} =
  result = avfilter_filter_pad_count(f)  # missing argument

proc undeclared(): cdouble {.def.} =
  math.sqrt(2.0) + missing            # unknown identifier

proc greater(c: Counter): bool {.def.} =
  result = c > 1                      # the class has no `__gt__`

proc atLeast(c: Counter): bool {.def.} =
  result = c >= 1                     # nor `__ge__`

# Note: write `result = ...` above. When an erroneous expression is a
# proc's implicit return value, Nim 2.4 reports it and then stops checking
# ("illformed AST"), which would hide the errors after it.
