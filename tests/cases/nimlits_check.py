import nimlits as m

assert m.nimLiterals() == ["a", "bb", "p-q", "z"], m.nimLiterals()
x, t, u = m.pyLiterals()
assert (x, t, u) == (["a", "bb"], (1, "z"), (1, 2))
assert type(x) is list and type(t) is tuple and type(u) is tuple
assert m.topLit() == ["m", "n"]
print("nimlits: all checks passed")
assert m.tupleStrings("ab") == ("abab!x", 2, "ab!"), m.tupleStrings("ab")
assert m.objectStrings("q") == ("qq?", 1), m.objectStrings("q")
assert m.roundTrip(("\udcc8é", 3)) == ("\udcc8é+", 3)
print("nimlits: tuples checked")
assert m.squares(4) == [0, 1, 4, 9] and m.squares(0) == []
assert [b and b.n for b in m.boxes(2)] == [7, None]
assert m.toNatural(4) == 5
for f in (m.squares, m.toNatural):
    try:
        f(-1)
        raise SystemExit("no ValueError")
    except ValueError as e:
        assert str(e) == "value out of range: -1 notin 0 .. 9223372036854775807", e
print("nimlits: newPyList checked")
assert m.lists("y") == (["y", "y"], 2, 3, 2, [None, "y", None]), m.lists("y")
print("nimlits: lists checked")
assert m.__all__ == ["squares", "lists"] and not hasattr(m, "PyDunderAll")
print("nimlits: __all__ checked")
sq = m.Square()
assert m.shapes(sq) == ([sq], [sq, None]), m.shapes(sq)
assert m.noShapes() == [None]
assert m.tails(sq) == (4, 1), m.tails(sq)
assert m.listArg(lambda xs, axis: (xs, axis)) == ([1, "x"], 2)
print("nimlits: lists where expected checked")
d = {}
assert m.empties(None, d) == ([], []) and d == {1: []}
assert m.empties((1, 2), d)[0] == [1, 2] and m.empties(None, d)[1] is d[1]
print("nimlits: empty lists checked")
