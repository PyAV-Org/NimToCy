"""`std/math` gives what native Nim 2.4.4 gives."""
import json
import math
import re

import nimmath as m

# (what the same proc gives when Nim itself compiles it)
want = json.loads(r'''[
"0.9839859468739369 -0.17824605564949209 -5.52037992250933 0.5235987755982988 1.0471975511965976 1.0516502125483735 0.7188299996216245",
"2.7904143662776426 2.9641883097280877 0.9413755384972874 1.3258977669011374 1.66991903058777 0.5493061443340549",
"-0.18114695257159807 -5.610222320803706 1.01627467666275 1.0622753185155995 0.33736048304290506 0.35836971457897854",
"0.5191461142465229 1.1986277928345705 0.37216853396032595 0.3810700260234484 1.3169578969248166 0.5441712343655167",
"5.754602676005731 0.5596157879354227 0.24303804868629444 0.8073549220576041 0.5093842420185073 1.3228756555322954 1.205071132087615 4.051306695067654 2.6575364531836625",
"1.0 2.0 -1.0 2.0 -2.0 1.8 3.0 -3.0",
"0.75 -0.75 (intpart: 1.0, floatpart: 0.75) (intpart: -1.0, floatpart: -0.75) (frac: 0.875, exp: 1) -1.75",
"0.9866716712191824 0.013328328780817557 0.9190625268488832 -0.08440112102048555 120 15",
"fcNormal fcZero fcInf fcNan true false true false",
"1 -1 0 1 -1 true false",
"6 36 6 12 1728 3.0625 4096",
"-3 3 -3 3 3 0.25 0.25",
"16 false true 5 1.0",
"17 72 2.75 3.5 @[12, 14, 17] @[12, 24, 72]",
"@[12, 14, 17]@[1.75, 3.5]",
"3.141592653589793 180.0 3.141592653589793 2.718281828459045 6.283185307179586 16",
"1.4142135 0.84147096 1.4142135 2.0 3.0 fcNormal",
"true -inf inf 1e+20 1.0 -1.0 5 1",
"2 2 1.75 12 1.75 12 2 12.0"
]''')
got = m.basics(1.75, 12)
assert len(got) == len(want), (len(got), len(want))
num = re.compile(r"-?\d+\.\d+(?:e[-+]?\d+)?")
for i, (g, w) in enumerate(zip(got, want)):
    # (the text but for its floats, and each float to what C's library is
    # good for: a system's `sin` may differ in the last digit)
    assert num.sub("#", g) == num.sub("#", w), (i, g, w)
    for a, b in zip(num.findall(g), num.findall(w)):
        assert math.isclose(float(a), float(b), rel_tol=1e-6 if i == 16 else 1e-12, abs_tol=1e-15), (i, a, b)

assert m.bad(5) == 120
try:
    m.bad(-1)
except Exception:
    pass
else:
    raise AssertionError("fac(-1) gave a value")
