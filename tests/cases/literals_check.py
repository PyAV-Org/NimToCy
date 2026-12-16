"""Behaviour checks for tests/cases/literals.nim, run against the compiled module."""
import warnings

import literals

shelf = literals.Shelf(extra=5)
shelf.add("a")
with warnings.catch_warnings(record=True) as caught:
    warnings.simplefilter("always")
    shelf.add("zebra")
assert len(caught) == 1
assert shelf.known() == ["a"]
assert shelf.lengths() == {"a": 1, "zebra": 5}
assert shelf.total() == 6
assert shelf.mixed() == [1, "two", 5, (3, "four")]
assert shelf.table() == {"count": 2, "extra": 5}
assert literals.same(None, None) and not literals.same(None, 1)
x = object()
assert literals.same(x, x) and not literals.same(x, object())
assert shelf.must("a") == "a"
try:
    shelf.must("b")
except KeyError as e:
    assert e.__suppress_context__
else:
    raise AssertionError("no KeyError")
assert literals.grid(2) == {(0, 0): 0, (0, 1): 1, (1, 0): 2, (1, 1): 3}
assert literals.backslashed() == b"abc\\"
print("literals ok")
