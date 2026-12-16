import pyclasses as m

p = m.Point(3, 4, "p")
assert p.x == 3.0 and type(p.x) is float and p.norm2() == 25.0
assert repr(p) == "Point(p)" and p.moved(1).x == 4.0 and p.moved(1).name == "p"
try:
    m.Point(1, 2, 3)
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert m.far(m.Point(10, 1, "f")) and not m.far(p)
p.extra = 1
assert p.extra == 1 and "x" in vars(p)

t = m.Tally()
assert m.twice(t) == 2 and t.count == 2 and m.Tally(5).bump() == 6

class Sub(m.Tally):
    def bump(self):
        return -1

assert m.twice(Sub()) == -1
assert m.isPoint(p) and not m.isPoint(t) and m.origin().name == "o"
assert m.Point.__module__ == "pyclasses" and m.Point.__qualname__ == "Point"
assert m.Tally.bump.__qualname__ == "Tally.bump"
assert m.check(3) == 3 and issubclass(m.Badge, ValueError)
try:
    m.check(12)
except ValueError as e:
    assert type(e) is m.Badge and e.code == 12
else:
    raise AssertionError("no Badge")
print("pyclasses: all checks passed")
