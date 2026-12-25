import decls as m

assert m.expanded(2, 5) == (4, 15, 5, 2), m.expanded(2, 5)
assert m.lensMatch([1], [2]) is True and m.lensMatch([1], []) is False
assert m.converted(True) == 11 and m.converted(False) == 10
assert m.paired(3, 1.5) == (8, 3.0), m.paired(3, 1.5)
assert m.local(4) == 15, m.local(4)
assert m.upper("abc") == "ABC"
assert m.pragmas(1) == 3
assert m.levels() == [False, True, 2, True, "{high}"], m.levels()
assert m.bumped(5) == [6, 17, 28], m.bumped(5)
assert m.grid(4) == [7, 4, 0, 8, 1, 2], m.grid(4)
assert list(m.rows(9)) == [0, 9, 3, 3], list(m.rows(9))
b = m.newBox()
assert b.name == "bx", b.name
print("decls ok")
