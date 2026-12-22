"""`std/osproc` (and `std/streams`, `std/strtabs`) give what native Nim 2.4.4
gives: each row starts this Python as its child process."""
import json
import sys
import time

import nimosproc as m

# (what the same proc gives when Nim itself compiles it)
want = json.loads(r'''[
"5 0",
"err\nout\n2",
"out|0",
"FED IN|0",
"yes|0",
"true|0",
"['a b', 'c']",
"42",
"o|e",
"xxx 0 0",
"@[\"a\", \"b\", \"c\"]0",
"@[\"a\", \"b\"]4",
"cba0",
"OE0",
"E0",
"true-10falsetrue",
"true",
"true",
"true",
"trueq0",
"20",
"0",
"true0",
"oserror",
"3",
"true",
"@[\"line one\", \"line two\", \"\", \"last\"]true23",
"15bc**\u0000false",
"3 1.5 7 true 13",
"@[\"a\", \"b\", \"c\"]",
"first|second|true|true",
"@[\"a=1\", \"c=3\"]2truedflttrue1",
"v1121-2-$"
]''')
start = time.monotonic()
got = m.run(3, sys.executable)
assert len(got) == len(want), (len(got), len(want))
for i, (g, w) in enumerate(zip(got, want)):
    assert g == w, (i, g, w)
# (three rows start a child that sleeps for 30 seconds, and end it)
assert time.monotonic() - start < 25, time.monotonic() - start
print("ok", len(got))
