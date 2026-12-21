import generics_base as b
import generics_use as m

assert b.own(42) == 10
n = b.callCount()
assert m.use(3) == [3, 2.5, 153, 0.5, 3, 2], m.use(3)
assert b.callCount() == n + 8, b.callCount()   # (the same variable)
assert not hasattr(m, "clamped") and not hasattr(b, "clamped")

import sys
f = b.VideoFrame()
r = m.objUse(f, "s")
assert r[:2] == ("none", "s") and type(r[2]) is b.VideoFrame and r[2].pts == 7, r
assert r[3:5] == (("y", "x"), ["s", "s"]) and r[5].startswith("<generics_base.VideoFrame") and r[6] == 9, r
o = object()
assert b.localUse(["a", "b"], o) == ("a", o, [o, o]) and b.localUse([], None) == ("none", None, [None, None])
before = sys.getrefcount(o), sys.getrefcount(f)
for _ in range(1000):
    b.localUse(["a"], o)
    m.objUse(f, "s")
assert (sys.getrefcount(o), sys.getrefcount(f)) == before
print("generics: of Python objects checked")
assert b.sameOf(o, [1, 2]) == (o, 2)
assert m.procArgs([1, 2]) == ([2, 4], ["n1", "n2"], [2, 3], [1, 2], 3), m.procArgs([1, 2])
try:
    m.procArgs([1, -5])
except ValueError as e:
    assert str(e) == "negative: -5"
else:
    raise AssertionError("no ValueError")
for _ in range(100): m.procArgs([1, 2, 3])
blocks = sys.getallocatedblocks()
for _ in range(2000): m.procArgs([1, 2, 3])
assert sys.getallocatedblocks() - blocks < 200, sys.getallocatedblocks() - blocks
print("generics: procs as closures checked")
