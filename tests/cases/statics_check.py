import statics as m

d = m.Dial.fresh(3)
assert d.turns == 3 and m.made().turns == 1
assert m.Dial.kind() == "Dial" and m.kindVia() == "Dial"

class SubD(m.Dial):
    pass

assert SubD.kind() == "SubD"
assert m.Dial[int] is int
assert format(d, "z") == "dial:z" and m.formatted(d) == "dial:x"
assert list(m.Dial.fresh(3)) == [3, 2, 1]
s = m.sizedRaw(5)
assert m.rawSizes(5) == 6
assert m.sizedSize(s) == 5 and not m.sizedInited(s) and m.sizedInited(m.Sized(2))
assert m.dialName() == "Dial" and m.nameOf(d) == "Dial of statics"
assert m.nameOf(SubD()) == "SubD of " + __name__
print("statics: all checks passed")
