import dispatch as m

s = m.Shape()
sq = m.square(2.0)
assert m.shapeArea(s) == 0.0 and m.shapeArea(sq) == 4.0
assert sq.area() == 4.0 and s.area() == 0.0 and m.Shape.area(sq) == 0.0
assert m.grown(sq, 1) == 2 and sq.area() == 9.0
assert m.grown(s, 1) == 1
assert not hasattr(s, "grow")
assert s.label == "sides: 1" and sq.label == "sides: 2"
try:
    s.label = "x"
except AttributeError:
    pass
else:
    raise AssertionError("a property with no setter")

class Big(m.Square):
    def area(self):
        return 100.0
    def name(self):
        return "big"

class Plain(m.Square):
    pass

assert m.shapeArea(Big()) == 100.0 and Big().area() == 100.0
assert m.shapeName(Big()) == "big" and m.shapeName(sq) == "shape"
assert m.shapeArea(Plain()) == 0.0 and m.grown(Plain(), 2) == 4

class Wrong(m.Shape):
    def area(self):
        return "no"

try:
    m.shapeArea(Wrong())
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
sq2 = m.square(3.0)
assert sq2.factor == 1.0
sq2.factor = 2
assert sq2.factor == 2.0 and sq2.area() == 18.0
try:
    sq2.factor = -1.0
except ValueError:
    assert sq2.factor == 2.0
else:
    raise AssertionError("no ValueError")
try:
    sq2.factor = "x"
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
sq2.width = 1.5
assert sq2.width == 1.5 and sq2.area() == 4.5 and not hasattr(s, "width")
print("dispatch: all checks passed")
