import sys, objtuples
class K: pass
k = K()
def run():
    assert objtuples.t1(k) == ([k, k], [k, k])
    assert objtuples.t2(k) == ([k, k], [k, k])
    assert objtuples.t3(k) == [k, k]
    assert objtuples.t4(k) == ([k, k], 3)
    assert objtuples.t5(k) == [k, k]
    assert objtuples.swapped(k, "b") == ("b", k)
    assert objtuples.tupDef((k, 1)) is k
    assert objtuples.tupBack(k) == ([k, k], 2)
    assert objtuples.t6(k) == ([k, k], k)
    assert objtuples.t7(True, k) == [k, k] and objtuples.t7(False, k) == [k, k]
    assert objtuples.t9([(k, (k, 2)), ("a", ("b", 3))]) == 5
    assert objtuples.t8(k) == "caught"
    assert objtuples.o1(k) == (k, "a", None, "b", 1)
    assert objtuples.o2() == (None, "", "", "")
    assert objtuples.o3(k, "t") == (k, "t", "y", "w")
    assert objtuples.o4(k) == ("z", k, 5, k, None)
    assert objtuples.o5(k) == (k, "m", k, "", 3)
    assert objtuples.o6(k) is k
run()
before = sys.getrefcount(k)
for i in range(2000): run()
after = sys.getrefcount(k)
assert after == before, (before, after)
print("objtuples ok")

# `$` of a tuple and an object: what native Nim writes
assert objtuples.shown(3, [1]) == [
    "(key: 'a', val: 3)", "('x', \"s\\n\", 1.5, 3)", "(0,)",
    "(xs: @[\"a\", \"b\"], ok: false, t: (0, 9))", "([1], 0)",
    "(x: 1.0, y: 3.0, name: \"pt\")"], objtuples.shown(3, [1])
assert objtuples.shown(1, "q")[4] == "('q', 0)"

# `$` of a seq, an array, a slice and an openArray: native Nim's
assert objtuples.shownSeqs(3, [1]) == [
    "@[1, 2, 3]", "@[\"a\", \"b\\n\"]", "@[]", "@[1, 255]", "@[@[1], @[2, 3]]",
    "@['x', 'y']", "@[(1, \"a\")]", "[1.5, 2.0]", "@[true, false]",
    "@[[1], [1]]", "1 .. 3", "[1, 2]"], objtuples.shownSeqs(3, [1])

# unpacking the value of an `if`, a `case`, a block
import sys

assert (objtuples.viaIf(2), objtuples.viaIf(0), objtuples.viaIf(1)) == ("n2true", "false", "n1false")
assert [objtuples.viaCase(n, (1, 2), [5, 6]) for n in (0, 1, 9, 3)] == [3, 11, 3, 11]
assert objtuples.viaBlock((9, 4)) == 5


class Adds:
    def __add__(self, other):
        return 1


x, y = Adds(), Adds()
before = sys.getrefcount(x)
for n in (0, 1, 3, 9):
    for _ in range(50):
        objtuples.viaCase(n, (x, y), [x, y])
assert sys.getrefcount(x) == before, (sys.getrefcount(x), before)
try:
    objtuples.viaCase(0, (1, 2, 3), None)
except ValueError as e:
    assert "too many values to unpack" in str(e)
else:
    raise AssertionError("no ValueError")
print("objtuples: unpacked branches checked")
