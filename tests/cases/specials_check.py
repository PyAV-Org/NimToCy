import specials as m

b = m.Bag(3)
assert repr(b) == "Bag(3)" and str(b) == "bag of 0"
assert b(10) == 1 and b(20) == 2
assert len(b) == 2 and m.sizeOf(b) == 2 and b[0] == 10 and b[-1] == 20
assert 20 in b and 5 not in b
b[1] = 7
assert b[1] == 7
del b[0]
assert len(b) == 1 and b[0] == 7
assert bool(b) and not bool(m.Bag())
assert m.Bag(1) == m.Bag(1) and m.Bag(1) != m.Bag(2) and not m.Bag(1) != m.Bag(1)
assert m.Bag(1) < m.Bag(2) and m.Bag(2) > m.Bag(1) and not m.Bag(2) < m.Bag(1)
assert hash(m.Bag(2)) == 62 and hash(m.Bag()) == 0
assert (-b).tag == -3
for bad in [lambda: b["x"], lambda: b[5], lambda: b <= b]:
    try:
        bad()
    except (TypeError, IndexError):
        pass
    else:
        raise AssertionError("no error")
# (a typed `other`, checked as a def method's argument is)
try:
    m.Bag(1) == 5
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")

t = m.Tally(5)
assert t < m.Bag(1) and t == m.Tally(5) and len(t) == 0 and repr(t) == "Bag(5)"
# (a class that compares, but has no `__hash__` of its own, has none)
try:
    hash(t)
except TypeError:
    pass
else:
    raise AssertionError("a Tally hashed")

class Sub(m.Bag):
    def __len__(self):
        return 99

assert len(Sub()) == 99 and m.sizeOf(Sub()) == 99
assert m.made(4).tag == 4 and m.madeBy(6).tag == 6 and m.made(0).tag == 0
b3 = m.Bag(1)
b3(5)
b3(6)
assert m.listOf(b3) == [5, 6]
print("specials: all checks passed")
