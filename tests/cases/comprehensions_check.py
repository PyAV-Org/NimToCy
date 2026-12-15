import comprehensions as c

assert c.squares([1, 2, 3]) == [1, 4, 9]
assert c.squares(range(0)) == []
assert c.evens(range(7)) == [0, 2, 4, 6]
assert c.index("abc") == {"a": 0, "b": 1, "c": 2}
assert c.upper(["a", "b", "a"]) == {"A", "B"}
assert c.pairs([1, 2], "xy") == [(1, "x"), (1, "y"), (2, "x"), (2, "y")]
assert c.swapped({"a": 1, "b": 2}) == {1: "a", 2: "b"}
assert c.lengths([("a", 1), ["b", 2]]) == ["a=1", "b=2"]
for bad, err in (([("a", 1, 2)], ValueError), ([5], TypeError)):
    try:
        c.lengths(bad)
    except err:
        pass
    else:
        raise AssertionError("no " + err.__name__)
try:
    c.squares(["a"])
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
print("comprehensions: all checks passed")
