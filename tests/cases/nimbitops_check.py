"""`std/bitops` gives what native Nim 2.4.4 gives."""
import json

import nimbitops as m

# (what the same proc gives when Nim itself compiles it)
want = json.loads(r'''[
"176 181 75 -181 48 439 183",
"4 4 0 56 2 3 7",
"4 15 3 0 9 16 1",
"180 210 2147483648 9223372036854775808 24173 1440",
"105 32768 2147483648 6917529027641081856",
"241 true false",
"327",
"435",
"947",
"176 52 183 183 4 4 75 187",
"13 13 6 28 255",
"139 true 128 116 8",
"59 179 0 65356 3 1",
"1440 22 4 181 75 -181 -23 64"
]''')
got = m.basics(0b10110100, 3)
assert len(got) == len(want), (len(got), len(want))
for i, (g, w) in enumerate(zip(got, want)):
    assert g == w, (i, g, w)
# (`fastLog2(0)` is -1, as Nim's `noUndefinedBitOpts` has it)
assert m.zeros() == [0, 0, 0, -1, 0, 0, 0], m.zeros()
