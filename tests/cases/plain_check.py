import plain as p

assert p.walk(0) == 0 and p.walk(4) == 16
assert p.callCount() == 2
assert p.countDown(3) == ((0 * 2 + 3) * 2 + 2) * 2 + 1
assert p.capped(4) == 4 and p.capped(40) == 10
assert [p.hue(c) for c in range(3)] == [0, 120, 240]
assert p.sumRow() == (0 + 0) + (1 + 1) + (2 + 4)
assert p.tableSum() == 10 + 31
assert p.divide(17, 5) == (3, 2) and p.divide(-7, 2) == (-3, -1)
assert p.swapped((1, 2.5)) == (2.5, 1)
compiled = not hasattr(p.swapped, "__code__")   # (Python checks no types)
for bad in [[1, 2.5], (1,), "ab"] if compiled else []:
    try:
        p.swapped(bad)
    except TypeError:
        pass
    else:
        raise AssertionError(bad)
assert p.pairSum() == 32
assert p.weighted() == 0 * 5 + 1 * 6 + 2 * 7
assert p.stepped(5) == 531 and p.stepped(0) == 0
assert p.first() == 5
print("plain: all checks passed")
