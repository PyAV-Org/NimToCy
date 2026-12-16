import closures as m

assert list(m.countTo(4)) == [0, 1, 2, 3]
assert m.countTo.__doc__.strip() == "Counts from 0."
assert list(m.squares([1, 2, 3])) == [1, 4, 9]
assert list(m.both(2, [3])) == [0, 1, 9]
assert list(m.early(10)) == [0, 1, 2]
log = []
assert list(m.guarded([5, 0, 2], log)) == [2, "zero"] and log == ["done"]
g = m.guarded([1, 2], log)
assert next(g) == 10
g.close()
assert log == ["done", "done"]
assert m.sumGen(5) == 10
assert list(m.Walker(3).walk(10)) == [0, 3, 6, 9]
assert m.twiceVia(3, 1) == 7
assert m.scaled(3, 2) == 9
assert m.applied(4, 1) == 9
assert m.counted(5) == 10
assert m.collected(3) == [0, 1, 4]
assert m.lateRead() == 10
assert m.sharedText() == 3
assert m.checkedVia(3) == 3
try:
    m.checkedVia(9)
except ValueError as e:
    assert str(e) == "too big"
else:
    raise AssertionError("no ValueError")
print("closures: all checks passed")
