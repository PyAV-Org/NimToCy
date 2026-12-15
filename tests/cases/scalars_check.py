import scalars as s

assert s.sumSquares(4) == 0 + 1 + 4 + 9
assert s.sumSquares(0) == 0
assert s.clampByte(-5) == 0 and s.clampByte(300) == 255
assert s.clampByte(7) == 7
assert s.mean(1.0, 2.0) == 1.5 and s.mean(1, 2) == 1.5
assert s.both(True, False) is False and s.both(1, 1) is True
assert s.scaled(5) == 15 and s.scaled(5, 2) == 10
assert s.scaled(x=5, k=4) == 20 and s.scaled(5, k=1) == 5
assert s.nothing(1) is None
for bad, exc in [(lambda: s.clampByte(2**40), OverflowError),
                 (lambda: s.sumSquares("x"), TypeError),
                 (lambda: s.scaled(), TypeError),
                 (lambda: s.scaled(1, 2, 3), TypeError),
                 (lambda: s.scaled(1, j=2), TypeError)]:
    try:
        bad()
    except exc:
        pass
    else:
        raise AssertionError(bad)
print("scalars: all checks passed")
