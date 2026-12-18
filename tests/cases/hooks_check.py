import gc
import weakref
import hooks as m

e = m.Echo()
assert e.foo == "foo!" and e.hits == 1
try:
    e.missing
except AttributeError:
    assert e.hits == 2
else:
    raise AssertionError("no AttributeError")
e.color = "red"
assert m.stored(e) == {"color": "red"}
del e.color
assert m.stored(e) == {}

class Host:
    d = m.Doubler()

    def __init__(self):
        self.base = 3

h = Host()
assert h.d == 6 and Host.__dict__["d"].seen == 1 and isinstance(Host.d, m.Doubler)
h.d = 5
assert h.raw == 5
del h.d
assert h.raw is None

n = m.Num(3)
assert n ** 2 == 9 and 2 ** n == 8 and 10 + n == 13
try:
    n + 1
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
n2 = n
n2 -= 1
assert n2 is n and n.v == 2

c = m.Cell()
c.value = 7
assert c.get() == 7
r = weakref.ref(c)
assert r() is c
del c
gc.collect()
assert r() is None
try:
    class Sub(m.Cell):
        pass
except TypeError:
    pass
else:
    raise AssertionError("a final class subclassed")

m.keeperCycle()
gc.collect()
assert m.drainedCount() == 2
m.kidKeeperCycle()
gc.collect()
assert m.drainedCount() == 5

b = m.Bytes4(10)
with memoryview(b) as mv:
    assert bytes(mv) == bytes([10, 11, 12, 13]) and mv.readonly and b.views == 1
assert b.views == 0
print("hooks: all checks passed")
