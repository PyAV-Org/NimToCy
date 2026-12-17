import gc
import iters as m

s = m.Shelf()
for x in [1, None, "a", None, 2.5]:
    s.put(x)
assert list(s) == [1, "a", 2.5] and m.firsts(s) == [1, "a", 2.5] and s.n == 5
assert list(m.Shelf()) == []
it = iter(s)
assert next(it) == 1
s.put(7)
assert list(it) == ["a", 2.5, 7]

c = m.Counted(4)
assert list(c) == [0, 1, 4, 9, -1, -2] and m.closings() == 1
assert m.total(c) == 11 and m.closings() == 2
g = iter(c)
assert next(g) == 0 and next(g) == 1
del g
gc.collect()
assert m.closings() == 3   # (closed: its `finally` ran)
try:
    list(m.Counted(20))
except ValueError as e:
    assert str(e) == "unlucky"
else:
    raise AssertionError("no ValueError")
assert m.closings() == 4

class Sub(m.Counted):
    def __iter__(self):
        yield 100

assert m.total(Sub(3)) == 100
assert m.upToSum(5) == 10 and m.upToSum(0) == 0
assert m.skipped(1) == (7, 3, 1), m.skipped(1)
assert m.unpacked(23) == 3 * 10 + 2 + 97, m.unpacked(23)
print("iters: all checks passed")
