import gc
import counters as m

c = m.Counter()
assert c.count == 0 and c.step == 1.0 and c.label == "counter"
for name in ("hidden", "items"):
    assert not hasattr(c, name), name
try:
    c.count = 3
except AttributeError:
    pass
else:
    raise AssertionError("count is read-only")
c.step = 2.5
c.label = "mine"
assert c.tick(3) == 3 and c.tick() == 4
assert c.seen() == [1, 2, 3, 4]
assert c.scaled() == 10.0 and c.label == "mine"
f = m.fresh("x")
assert type(f) is m.Counter and f.label == "x" and f.count == 0
assert m.total([c, f]) == 4
try:
    m.total([c, 5])
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert m.isCounter(c) and not m.isCounter(5)
class Sub(m.Counter):
    pass
s = Sub()
assert s.tick(2) == 2 and m.isCounter(s)
assert m.Counter.__name__ == "Counter" and m.Counter.__module__ == "counters"
# a cycle through what the type holds is the collector's
before = m.lives()
cyc = m.Counter()
cyc.hold(cyc)
same = cyc.seen()
assert same is cyc.seen() and same == [cyc]   # (the list itself)
del cyc, same
gc.collect()
assert m.lives() == before, (m.lives(), before)
del c, f, s
gc.collect()
assert m.lives() == 0, m.lives()
print("counters: all checks passed")
