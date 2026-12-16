import gc
import pyextras as m

assert m.Shape.sides == 0 and m.Shape.label == "shape"
s = m.Shape()
assert s.made == 1 and s.describe() == "shape/0"
assert m.Shape.unit() == 1
n = m.Shape.named("named")
assert type(n) is m.Shape and n.label == "named"

sq = m.Square(3.0)
assert m.Square.sides == 0 and sq.made == 1
assert sq.area == 9.0 and m.squareArea(2.0) == 4.0
sq.area = 12.0
assert sq.side == 4.0
assert sq.describe() == "square shape/0" and sq.tagged() == "<mixed>"
assert isinstance(sq, m.Mixin) and isinstance(sq, m.Shape)
assert type(m.Square.named("q")) is m.Square

class Tri(m.Shape, sides=3):
    pass

assert Tri.sides == 3 and Tri().describe() == "shape/3"

b = m.Bag([1, 2, 3])
assert list(b) == [1, 2, 3] and m.bagTotal(b) == 6
before = m.freedCount()
del b
gc.collect()
assert m.freedCount() == before + 1

assert m.Ranked(1) < m.Ranked(2) and m.Ranked(3) >= m.Ranked(2)
assert m.Ranked(2) == m.Ranked(2)

o = m.Ordered()
o["b"] = 1
o["a"] = 2
assert o.firstKey() == "b" and m.Ordered().firstKey() is None
print("pyextras: all checks passed")
