import exprs as x

# (as native Nim gives them)
assert x.roundTo(2.675, 1) == 2.68
assert x.roundTo(1.23456, 2) == 1.235
assert x.callsThree() == 3
assert x.same(object()) is True
assert x.seven(None) == 7
assert x.hasHelper() == 1
assert x.hasMissing() == 2
assert x.adds() == 1
# (a negative value compares as itself, not as a huge unsigned one)
assert x.below(-1, 5) is True and x.below(7, 5) is False
assert x.atLeast(5, -1) is True and x.atLeast(0, 3) is False
assert x.smaller(-1, 200) is True and x.smaller(300, 200) is False
assert x.isGreen(1) is True and x.isGreen(-1) is False
print("exprs ok")

assert x.grid() == 5
assert x.cube() == 63
assert x.fromGridTable(1, 0) == 3.5
assert x.gridRows() == [1, 2, 3, 4]
assert x.sizedByC(0) == 7
assert x.minMaxOrder([]) == (1, 10, -1)
assert x.minMaxOf(1.5, 2.5) == (1.5, 1.5, 2.5, 2.5)
