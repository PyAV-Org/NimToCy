import nimpairs as m

for _ in range(20):
    assert m.infoCount() == 5
    assert (m.infoOf("x"), m.infoOf("yy"), m.infoOf("zz")) == ("P", "Q", "?")
    assert m.infoTable("x") and not m.infoTable("yy") and not m.infoTable("n")
    assert m.inListed("p") and not m.inListed("q") and not m.inListed("n")
    assert m.localPairs(2) == 6
# (and Python's, where they can be)
assert m.pyNames() == {"a": 1, "b": 2}
assert m.pyDict(None) == {"a": None, "b": (1, "t"), "c": [1, 2]}
print("ok")
