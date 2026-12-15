import objects as o

assert o.greet("you") == "hello, you"
assert o.count([1, 2, 3]) == 3 and o.count([]) == 0
assert o.firstOr([], "d") == "d" and o.firstOr([7, 8], None) == 7
assert o.squares(4) == [0, 1, 4, 9] and o.squares(0) == []
assert o.lookup({"a": 1}, "a") == 1
assert o.tally(["a", "b", "a"]) == {"a": 2, "b": 1}
assert o.isNone(None) is True and o.isNone(0) is False
assert o.shout("hey") == "HEY!"
assert o.describe([1]) == "<[1]>" and o.describe(None) == "<None>"
assert o.safeLookup({"a": 1}, "a") == 1 and o.safeLookup({}, "a") is None

compiled = not hasattr(o.greet, "__code__")   # (Python checks no types)
try:
    o.lookup({}, "missing")
except KeyError as e:
    assert e.args == ("missing",)
else:
    raise AssertionError("no KeyError")
for bad in [lambda: o.greet(1), lambda: o.count("abc"), lambda: o.lookup([], "a")] \
        if compiled else []:
    try:
        bad()
    except TypeError:
        pass
    else:
        raise AssertionError(bad)
print("objects: all checks passed")
