# Another module's `verbatim` code: this module's too, where it uses what
# the push declares (here a type alone, a proc, a macro).
from verbatims import ntc_verb_pair, ntc_verb_sum, NTC_VERB_BITS

proc total(a, b: cint): cint {.def.} =
  var p: ntc_verb_pair
  p.a = a
  p.b = b
  return ntc_verb_sum(p)

proc swapped(a, b: cint): (cint, cint) {.def.} =
  var p = ntc_verb_pair(a: a, b: b)
  let q = addr p
  (q.a, q.b) = (q.b, q.a)
  return (p.a, p.b)

proc wide(): cint {.def.} =
  return NTC_VERB_BITS * 2
