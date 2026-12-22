"""`std/colors` gives what native Nim 2.4.4 gives."""
import json

import nimcolors as m

# (what the same procs give when Nim itself compiles them)
want = json.loads(r'''[
"#010203#0A0B0C#FF0000#0000FF(r: 255, g: 215, b: 0)",
"#FF00FF#00FFFF#404040truefalsetrue",
"#F0F8FF240#01020316711680",
"unknown color: nope",
"#000012",
"#000080",
"#7F007F"
]''')
got = m.basics([1, 2, 3, 2], ["a", "bb", "a"])
got += [m.bad("nope"), m.bad("#12"), m.bad("Navy"), m.mixed()]
assert len(got) == len(want), (len(got), len(want))
for i, (g, w) in enumerate(zip(got, want)):
    assert g == w, (i, g, w)
