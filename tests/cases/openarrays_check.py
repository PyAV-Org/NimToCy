import openarrays as m

assert m.fromArray() == [10, 14, [3, 4, 6, -8], [1300, 1401, 1602, 203],
                         1300, 203, 0, 3], m.fromArray()
assert m.fromSeq() == [18, [11, 12, -14], [-47, 24, 28], 10.0, 0], m.fromSeq()
assert m.fromString("abca") == 200 + 20 + 1, m.fromString("abca")
assert m.fromString("a") == 100 + 20   # (`toOpenArray(1, 0)`: empty)
try:
    m.fromString("")   # (`toOpenArray(1, -1)`: not empty, and out of bounds)
except IndexError as e:
    assert str(e) == "index out of bounds: 1 .. -1 not in 0 .. -1", str(e)
else:
    raise AssertionError("no IndexError")
assert m.fromLiteral() == [6, 0.5, 9], m.fromLiteral()
assert m.slices() == [9, 70, 0, [1, 2, 3, 9, -10], [10, 20, -1, 40]], m.slices()
assert m.copies() == [[3, 4, 5, 6], [4, 5], [4, 5, 6], 15], m.copies()
assert m.itemTypes() == [2 * 2 + 4 * 4, 2, 3.75, 2, 10, 2 + 12], m.itemTypes()
assert m.nested(2) == 12 + 20
assert m.withVarargs() == 3006
assert m.cints() == 6

# Nim's bounds checks: an IndexError, as a seq's
assert m.readAt([5, 6], 1) == 6
assert m.readBack([5, 6], 2) == 5
assert m.writeAt([5, 6], 0) == [99, 6]
assert m.viewAt([1, 2, 3], 1, 2) == 5
assert m.viewAt([1, 2, 3], 2, 1) == 0   # (empty: `b == a - 1`)
assert m.viewAt([], 0, -1) == 0
assert m.sliceAt([1, 2, 3], 1, 2) == [2, 3]
assert m.sliceAt([1, 2, 3], 2, 0) == []
for f, args, msg in [
        (m.readAt, ([5, 6], 2), "index 2 not in 0 .. 1"),
        (m.readAt, ([5, 6], -1), "index -1 not in 0 .. 1"),
        (m.readAt, ([], 0), "index out of bounds, the container is empty"),
        (m.readBack, ([5, 6], 3), "index -1 not in 0 .. 1"),
        (m.readBack, ([5, 6], 0), "index 2 not in 0 .. 1"),
        (m.writeAt, ([5, 6], 2), "index 2 not in 0 .. 1"),
        (m.viewAt, ([1, 2, 3], 1, 3), "index out of bounds: 1 .. 3 not in 0 .. 2"),
        (m.viewAt, ([1, 2, 3], -1, 0), "index out of bounds: -1 .. 0 not in 0 .. 2"),
        (m.sliceAt, ([1, 2, 3], 1, 3), "index 3 not in 0 .. 2")]:
    try:
        f(*args)
    except IndexError as e:
        assert str(e) == msg, (f, args, str(e))
    else:
        raise AssertionError(f"no IndexError: {f} {args}")
assert m.runs() == 9 + 11100 + 120000, m.runs()
assert m.strViews() == ("a!-bc!-d!", "xy", 12, ["a!", "bc!", "d!"]), m.strViews()
print("openarrays: strings checked")
