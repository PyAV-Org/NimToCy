import leeway as m

assert m.speakers() == [1, 2]

a, b = m.Shown(3), m.Shown2(3)
assert (repr(a), str(a), len(a)) == ("Shown", "shown", 3)
assert (repr(b), str(b), len(b)) == ("Shown2", "shown2", 31)
assert m.described(a) == "shown/3" and m.described(b) == "shown2/31"

box = m.Box()
box.depth = 4
assert box.held() == 4
try:
    box.depth
except AttributeError:
    pass
else:
    raise AssertionError("a property that can only be set was read")

before = m.kept_count()
class K(m.Kept):
    pass
assert m.kept_count() == before + 1
assert m.Kept().__frobnicate__() == 7

assert m.Made(5) == "made 5"
assert m.Made2(6) == "made2 6"

assert m.callsDef(m.Holder()) == 3
assert m.caught([1, 2]) == 2 and m.caught(5) == -1
assert m.quietly() == 5
try:
    m.interrupted()
except KeyboardInterrupt:
    pass
else:
    raise AssertionError("no KeyboardInterrupt")
assert m.widened() == 3
assert m.newQuad().corners() == 0
print("ok")
