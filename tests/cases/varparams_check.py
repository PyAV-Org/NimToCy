import varparams as m

assert m.inExpressions() == (10, 1, 23), m.inExpressions()
assert m.sameTwice() == 20, m.sameTwice()
assert m.changedLate() == (5, 2, 8, -2), m.changedLate()
assert m.kinds(False) == ("held", "y!", 8), m.kinds(False)
try:
    m.kinds(True)
except ValueError as e:
    assert str(e) == "failed"
else:
    raise AssertionError("no ValueError")
assert m.squares() == [1, 2, 5, 10, 6], m.squares()
print("varparams: all checks passed")
