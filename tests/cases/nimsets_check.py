"""`std/sets` gives what native Nim 2.4.4 gives."""
import json

import nimsets as m

# (what the same proc gives when Nim itself compiles it)
want = json.loads(r'''[
"3 3 true false true {3, 1, 180}",
"4 true true true {\"a\", \"Hello World\", \"b\", \"c\"}",
"{3, 1} 2",
"false true false true 0",
"6 {3, 4, 2, 7, 8, 1}",
"180 0",
"{\"Hello World\"} 1",
"5 {3, 4} {2, 1} {2, 5, 1} 5 2 2 3",
"true true false true false false true false true",
"3 true true",
"198 4",
"five,two,Hello World,three,one,four",
"67,100,3,70,26,29,46,19,16,6,63,47,56,83,30,13,80,50,43,60,20,9,37,77,36,33,97,74,10,0,93,90,73,23,40,57,94,87,84,53",
"500 true false true",
"-8381861817549304470 true 3252736469054232501",
"8 true false 2",
"2 true false",
"2 true",
"2 true false",
"{\"b\", \"a\", \"Hello World\"} 3 3 true false",
"{5, 3, 1, 180} 4 true false false true {3, 1, 180, 4}",
"z,y,Hello World,x,0z,1y,2Hello World,3x",
"false true false -8042410921291333870",
"{180, 1} 2",
"201 30300 300",
"{1} {\"a\"} {\"a\", \"b\"} {} {} {'c'}",
"2 3 false",
"1 {180, 1} true",
"@[1, 2, 3] @[3, 1, 2]",
"1 1 true true"
]''')
got = m.basics(0b10110100, "Hello World")
assert len(got) == len(want), (len(got), len(want))
for i, (g, w) in enumerate(zip(got, want)):
    assert g == w, (i, g, w)
print("ok", len(got))
