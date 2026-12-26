# What a native Nim 2.4.4 program gives of the same procs (64-bit): the
# tables' and sets' order too, which is that of Nim's hashes.
import gc, json, sys, weakref
import nimtables as m

expected = json.loads(r"""
{
"basic": [
"31",
"w14=2",
"w7=2",
"w21=2",
"w10=1",
"w30=1",
"w18=2",
"w0=2",
"w25=2",
"w22=1",
"w24=1",
"w8=1",
"w29=1",
"w17=1",
"w15=1",
"w3=1",
"w26=1",
"w19=1",
"w27=1",
"w23=1",
"w4=2",
"w2=1",
"w11=2",
"w20=1",
"w16=1",
"w1=1",
"w9=1",
"w6=1",
"w5=1",
"w12=1",
"w28=2",
"w13=1",
"truetruefalsetrue",
"2,0,-5",
"30",
"true2false",
"4040",
"42",
"truefalse9",
"w14",
"w21",
"w10",
"w30",
"w18",
"w25",
"w22",
"w24",
"w8",
"w29",
"w17",
"w15",
"w3",
"w26",
"w19",
"w27",
"w23",
"w4",
"new",
"w2",
"w11",
"newer",
"w20",
"w16",
"w1",
"w9",
"w6",
"w5",
"w12",
"w28",
"w13",
"2",
"2",
"1",
"1",
"2",
"2",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"2",
"42",
"1",
"2",
"9",
"1",
"1",
"1",
"1",
"1",
"1",
"1",
"2",
"1",
"{\"w14\": 21, \"w21\": 21, \"w10\": 11, \"w30\": 11, \"w18\": 21, \"w25\": 21, \"w22\": 11, \"w24\": 11, \"w8\": 11, \"w29\": 11, \"w17\": 11, \"w15\": 11, \"w3\": 11, \"w26\": 11, \"w19\": 11, \"w27\": 11, \"w23\": 11, \"w4\": 21, \"new\": 421, \"w2\": 11, \"w11\": 21, \"newer\": 91, \"w20\": 11, \"w16\": 11, \"w1\": 11, \"w9\": 11, \"w6\": 11, \"w5\": 11, \"w12\": 11, \"w28\": 21, \"w13\": 11}",
"0{:}"
],
"ints": [
"67:v10",
"100:v30",
"39:v42",
"3:v11",
"49:v45",
"70:v21",
"2:v41",
"26:v28",
"22:v47",
"29:v39",
"46:v34",
"19:v36",
"16:v25",
"76:v43",
"96:v49",
"6:v22",
"63:v29",
"47:v4",
"56:v37",
"12:v44",
"83:v35",
"30:v9",
"13:v14",
"80:v24",
"50:v15",
"43:v23",
"60:v18",
"20:v6",
"9:v33",
"59:v48",
"37:v1",
"77:v13",
"36:v31",
"33:v20",
"97:v19",
"74:v2",
"10:v3",
"0:v0",
"66:v40",
"86:v46",
"93:v38",
"90:v27",
"73:v32",
"23:v17",
"40:v12",
"57:v7",
"94:v8",
"87:v16",
"84:v5",
"53:v26",
"33/17",
"67:v10",
"3:v11",
"2:v41",
"26:v28",
"22:v47",
"46:v34",
"16:v25",
"76:v43",
"96:v49",
"6:v22",
"63:v29",
"47:v4",
"56:v37",
"12:v44",
"83:v35",
"13:v14",
"43:v23",
"37:v1",
"77:v13",
"36:v31",
"33:v20",
"97:v19",
"74:v2",
"66:v40",
"86:v46",
"93:v38",
"73:v32",
"23:v17",
"57:v7",
"94:v8",
"87:v16",
"84:v5",
"53:v26",
"falsetruefalse",
"true"
],
"lists": [
"k3=@[3, 7]",
"k2=@[2, 6, 10]",
"k1=@[1, 5, 9]",
"k0=@[0, 4, 8]",
"40"
],
"floats": [
"2.5b",
"-0.5c",
"1.5a",
"z3.0",
"y2.0",
"x1.0"
],
"tuples": [
"2,2=17",
"0,2=12",
"1,3=13",
"1,0=10",
"1,4=19",
"2,3=8",
"1,1=16",
"0,0=15",
"2,0=5",
"0,4=9",
"0,3=18",
"2,4=14",
"0,1=6",
"1,2=7",
"2,1=11",
"15false"
],
"counted": [
"1040",
" 5",
"d1",
"c1",
"s1",
" 5",
"a4",
"h3",
"t5",
"z3",
"n1",
"e2",
"52"
],
"ordered": [
"k9=0",
"k8=1",
"k7=2",
"k6=3",
"k5=4",
"k4=5",
"k2=7",
"k1=8",
"k3=-3",
"k3=-3",
"k9=0",
"k8=1",
"k7=2",
"k6=3",
"k5=4",
"k4=5",
"k2=7",
"k1=8",
"9true"
],
"handed": [
"2-1",
"625"
],
"uniq": [
"5truefalsefalsetrue",
"b",
"c",
"e",
"dd",
"a",
"new",
"b",
"a",
"drop",
"c",
"dd",
"e",
"175falsefalsefalse",
"3true"
],
"hs": [
"7707678244570155511",
"6943983985605799004",
"661948602591176288",
"-706881283353682893",
"4328536765788902069",
"-5436999610281751320",
"8641844181895329213",
"3931799222361509948",
"2008229447201158742",
"a",
"-8042410921291333870",
"-7855962892973491642",
"-7289413589633454718"
]
}
""")
args = dict(basic=(40,), ints=(50,), lists=(11,), floats=(), tuples=(20,),
            counted=("the cat and the hat sat",), ordered=(9,), handed=(6,),
            uniq=(["b", "a", "drop", "c", "a", "dd", "e"],), hs=())
for name, want in expected.items():
    got = getattr(m, name)(*args[name])
    assert got == want, (name, got, want)

# a key that is not there: Nim's KeyError, Python's
try: m.missing("zz")
except KeyError as e: assert "zz" in str(e)
else: assert False
assert m.missing("a") == 1

# a class's tables
class O: pass
s = m.newStore()
for i in range(100): s.put("k%d" % i, i)
assert s.get("k42") == 42 and s.size() == 200
try: s.get("nope")
except KeyError: pass
else: assert False
o = O(); w = weakref.ref(o); r = sys.getrefcount(o)
s.keep("a", o); s.keep("b", o); s.keep("a", o)
assert sys.getrefcount(o) - r == 2 and s.kept("a") is o
s.drop("b")
assert sys.getrefcount(o) - r == 1
o.store = s   # (a cycle through the table, which the collector sees)
del o, s
gc.collect()
assert w() is None

# `TableRef` and a `CountTable`'s `sort`: native Nim's, again
more = json.loads(r"""
{
"refs": [
"77true17",
"k5=5",
"k3=3",
"extra=-1",
"k2=2",
"k1=1",
"k4=4",
"truefalse",
"3c",
"1a",
"22",
"22",
"{\"k5\": 5, \"k3\": 3, \"extra\": -1, \"k2\": 2, \"k1\": 1, \"k4\": 4}"
],
"sorts": [
"a7",
" 3",
"t3",
"r2",
"c2",
"b2",
"d1",
"s1",
"h1",
"e1",
"d1",
"s1",
"h1",
"e1",
"r2",
"c2",
"b2",
" 3",
"t3",
"a7",
"a7d1",
"i4",
"s4",
"p2",
"m1"
]
}
""")
assert m.refs(6) == more["refs"], m.refs(6)
assert m.sorts(9) == more["sorts"], m.sorts(9)

# a class's `TableRef`s
c = m.newCounted()
o = O(); w = weakref.ref(o); r = sys.getrefcount(o)
assert (c.tally("a", o), c.tally("a", o), c.tally("b", o)) == (2, 3, 3)
assert sys.getrefcount(o) - r == 2 and c.isSet()
o.c = c
del o, c
gc.collect()
assert w() is None

# a table's object value that holds a string, read many times
for _ in range(50):
    assert m.heldRuntime("x") and not m.heldRuntime("yy")
    assert m.heldArray("x") == "long enough to be allocated!"
    assert m.heldArray("yy") == "Q!" and m.heldArray("n") == "?"
print("nimtables: object values checked")

# a `try` that is an argument or an item's value; a `for` over an enum's type
for _ in range(100):
    assert m.enumNames() == "tcRed;tcGreen;tcBlue;024", m.enumNames()
    assert (m.enumCount(0), m.enumCount(5)) == (11, 21)
    assert (m.tryArg("7", "5"), m.tryArg("", "x"), m.tryArg("2", "")) == (775, 288, 318)
    assert m.tryLines("a\nb") == ["a", "b"] and m.tryLines("") == []
print("nimtables: try values checked")
