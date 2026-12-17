import cursors as m

assert m.seqs() == [6, 9, 1, 5, 114, 13, 1, 2], m.seqs()
x = m.nested(4)
assert x == [[[[[]]]]], x
assert m.depth(x) == 4
assert m.depth(m.nested(0)) == 0
assert m.fresh() == 2
ys = [1]
assert m.kept(ys) is ys
