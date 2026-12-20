import nimlits as m

assert m.nimLiterals() == ["a", "bb", "p-q", "z"], m.nimLiterals()
x, t, u = m.pyLiterals()
assert (x, t, u) == (["a", "bb"], (1, "z"), (1, 2))
assert type(x) is list and type(t) is tuple and type(u) is tuple
assert m.topLit() == ["m", "n"]
print("nimlits: all checks passed")
