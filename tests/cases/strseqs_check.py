import tracemalloc
import strseqs as m

assert m.made() == ["x", "y", "y!?"], m.made()
assert m.sized(3) == ["q", "", "qr"], m.sized(3)
assert m.lit() == ["z", "a", "b", "c", "a", "b"], m.lit()
assert m.roundTrip(["a", "é"]) == ["a", "é", "end"]
assert m.lens(["ab", "é"]) == 4
assert m.shown(["a", 'q"\n', "é"]) == '@["a", "q\\"\\n", "é"]', m.shown(["a", 'q"\n', "é"])
assert m.popped() == ("bb", 1)
assert m.same(["a"], ["a"]) and not m.same(["a"], ["b"]) and m.same([], [])
assert m.sliced(["a", "b", "c"]) == ["b", "c", "a"]
assert m.cut(1) == ["a", "", "", ""]
assert m.nested() == [[1, 2], [1, 2], [7, 2]], m.nested()
assert m.nestedShown() == '@[@["a"], @[]]', m.nestedShown()
assert m.hear("a") == 1 and m.hear("b") == 2 and m.heardAll() == ["a", "b"]
try:
    m.roundTrip(["a", 1])
except TypeError:
    pass
else:
    raise AssertionError

assert m.bagged() == (2, ["a", "a2", "x", "z", "a2"]), m.bagged()
assert m.tupled() == (["p", "p", "q"], 1), m.tupled()
b = m.newBox()
m.push(b, "v")
assert m.boxWords(b) == ["w", "v"]
assert m.shout(["a", "b"]) == ["a!", "b!"]
assert m.viaOa(["xy", "z"]) == 6
assert m.indexed(["a", "b"]) == "0a1b"
assert m.joined(["a", "b"]) == "a, b"
assert m.joinedNone() == "|solo"
assert m.splitted("a,b,,c") == ["a", "b", "", "c"]
assert m.splitStr("a man a plan", "a ", -1) == ["", "man ", "plan"]
assert m.splitStr("x", "", -1) == ["x"]
assert m.splitStr("a b c", " ", 1) == ["a", "b c"]
assert m.splitStr("", "z", -1) == [""]
assert m.splitWs("a b\tc") == ["a", "b", "c"]
assert m.splitSet("a,b;c") == ["a", "b", "c"]


def rounds():
    m.made(); m.sized(5); m.lit(); m.roundTrip(["a"] * 20); m.shown(["x", "y"])
    m.popped(); m.sliced(["a", "b"]); m.cut(2); m.nested(); m.nestedShown()
    m.bagged(); m.tupled(); m.shout(["a"] * 5); m.joined(["a"] * 9)
    m.splitted("a,b,c,d"); m.splitWs(" a b "); m.splitSet("a;b"); m.viaOa(["a"])
    m.joinedNone()
    m.push(m.newBox(), "x")
    try:
        m.roundTrip(["a", 1])
    except TypeError:
        pass


# Each string is freed with its seq: no memory kept
for _ in range(100):
    rounds()
tracemalloc.start()
a = tracemalloc.get_traced_memory()[0]
for _ in range(2000):
    rounds()
c = tracemalloc.get_traced_memory()[0]
tracemalloc.stop()
assert c - a < 50000, c - a
print("strseqs ok")
