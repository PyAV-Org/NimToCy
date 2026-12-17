import calls as c

compiled = not hasattr(c.scaled, "__code__")
assert c.scaled(3) == 6.5
assert c.scaled(3, 3) == 9.5
assert c.scaled(3, offset=0.0) == 6.0
assert c.scaled(x=1, by=1, offset=1.0) == 2.0
assert c.greet("you") == "hello, you"
assert c.greet("you", greeting="hi") == "hi, you"
assert c.speed("fast") == 10 and c.speed("fast", scale=2) == 20
assert c.speed("slow", scale=3) == 3
try:
    c.speed("fast", 2)
except TypeError:
    pass
else:
    raise AssertionError("scale taken by position")
try:
    c.scaled(1, bogus=2)
except TypeError:
    pass
else:
    raise AssertionError("no TypeError for an unknown keyword")
try:
    c.scaled()
except TypeError:
    pass
else:
    raise AssertionError("no TypeError for a missing argument")
assert c.joined(", ") == ""
assert c.joined(", ", 1, "b", 2.5) == "1, b, 2.5"
assert c.joined("/", "a", x=1, y="z") == "a/x=1/y=z"
assert c.counted() == 0 and c.counted(1, 2, 3) == 3
assert c.second("a", "b", "c") == "b"
try:
    c.second("a")
except IndexError:
    pass
else:
    raise AssertionError("no IndexError")
assert c.passed(1, 2, last="x") == "1-2-last=x"
assert c.total([1, 2, 3]) == 6
try:
    c.total(["a", "b"])
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
xs = [1]
assert c.grown(xs, 2) == [1, 2, 1, 2] and xs == [1, 2, 1, 2]   # (in place)
try:
    c.grown((1,), 2)   # (a tuple and a list)
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert c.bothInts(1, 2) and not c.bothInts(True, 2) and not c.bothInts(1, 2.0)
class B(bytes):
    pass
assert c.typeName(b"x") == "bytes" and c.typeName(B(b"x")) == "B"
assert c.sized("abc") == 3
assert c.varArgs() == (10, 6, "y", [], 8, -1, 5, 2, 20, 9, 4), c.varArgs()
assert c.inOrder() == (123, 123, 123, 2, 0), c.inOrder()
print("calls: all checks passed")
