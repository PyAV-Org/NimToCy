import arrays_out as m

assert m.summed(3) == 15, m.summed(3)
assert m.half(5) == 2.5
try:
    m.half(-1)
except ValueError as e:
    assert str(e) == "negative"
else:
    raise AssertionError
assert m.earlyOf(1) == 2 and m.earlyOf(0) == 7
assert m.paired(1.5) == 4.5
assert m.gridAt(9) == 9
assert m.nested(4) == 5
assert m.listed(2) == [2, 0, 4]
assert m.named() == "hi"
assert m.sidesOf(m.newShape(3)) == 6
print("arrays_out ok")
