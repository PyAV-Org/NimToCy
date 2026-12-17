import algorithms as m

assert m.ordered([3, 1, 2]) == [1, 2, 3]
assert m.ordered({"b": 1, "a": 2}) == ["a", "b"]
assert m.ordered((2, 1)) == [1, 2] and m.ordered("cab") == ["a", "b", "c"]
assert m.downward({5, 1, 3}) == [5, 3, 1]
# (Descending keeps equal items in their order, as Python's reverse=True)
pairs = [(1, "a"), (0, "b"), (1, "c")]
class K:
    def __init__(self, k, v): self.k, self.v = k, v
    def __lt__(self, o): return self.k < o.k
ks = [K(1, "a"), K(0, "b"), K(1, "c")]
assert [k.v for k in m.named(ks)] == ["a", "c", "b"]
assert m.backward(range(3)) == [2, 1, 0] and m.backward("ab") == ["b", "a"]
assert m.backwardList([1, 2, 3]) == [3, 2, 1]
xs = [2, 3, 1]
assert m.sortedIn(xs, False) == [1, 2, 3] and xs == [2, 3, 1]
assert m.sortedIn(xs, True) == [3, 2, 1]
assert m.sortedOwn(xs) is xs and xs == [1, 2, 3]
ks = [K(1, "a"), K(0, "b"), K(1, "c")]
assert [k.v for k in m.sortedIn(ks, True)] == ["a", "c", "b"]
assert m.reversedIn([1, 2]) == [2, 1]
assert m.ascends([1, 1, 2]) and not m.ascends([2, 1]) and m.ascends([])
assert m.ascends("abc") and m.ascends((1,))
assert m.descends([3, 3, 1]) and not m.descends([1, 2])
s = [1, 2, 2, 2, 5]
assert m.bounds(s, 2) == (1, 4, 1)
assert m.bounds(s, 3) == (4, 4, -1)
assert m.bounds(s, 0) == (0, 0, -1) and m.bounds(s, 9) == (5, 5, -1)
assert m.bounds([], 1) == (0, 0, -1)
assert m.bounds("acd", "b") == (1, 1, -1)
assert m.boundsOf([1, 3, 5], 5) == 202 and m.boundsOf([1, 3, 5], 4) == 199
try:
    m.ordered([1, "a"])
except TypeError:
    pass
else:
    raise AssertionError
try:
    m.bounds([1, "a"], 2)
except TypeError:
    pass
else:
    raise AssertionError
assert m.pyBackward([1, 2]) == [2, 1]
words = ["ccc", "a", "bb", "dd", "e"]
assert m.lenSorted(words) == ["a", "e", "bb", "dd", "ccc"]
assert m.lenSortedDown(words) == ["ccc", "bb", "dd", "a", "e"]
assert m.lambdaSorted(words) == ["ccc", "bb", "dd", "a", "e"]
assert m.scaledSorted(words, -1) == ["ccc", "bb", "dd", "a", "e"]
assert m.scaledSorted(iter(words), 1) == ["a", "e", "bb", "dd", "ccc"]
assert m.lenSortedIn(words) == ["ccc", "bb", "dd", "a", "e"] and words[0] == "ccc"
assert m.lenOrdered(["a", "bb", "cc"]) == (True, False)
assert m.lenOrdered(["ccc", "a", "b"]) == (False, True)
s = ["a", "bb", "cc", "ddd"]
assert m.lenBounds(s, "xx") == (1, 3, 1) and m.lenBounds(s, "xxxx") == (4, 4, -1)
for f, a in ((m.failSorted, ["a", "b"]), (m.failBound, ["a"])):
    try:
        f(a)
    except ValueError as e:
        assert str(e) == "no order"
    else:
        raise AssertionError
assert m.downSorted([2, 3, 1]) == [3, 2, 1]
assert m.cmpSorted(["b", "c", "a"]) == ["a", "b", "c"]
nan = float("nan")
assert m.cmps("a", "b", 2, 2, 1.5, 0.5) == (-1, 0, 1, 0)
assert m.cmps(3, 3, 1, 2, nan, nan) == (0, -1, 1, 1)   # (a NaN's 1, as Nim's)
try:
    m.cmps("a", 1, 0, 0, 0.0, 0.0)
except TypeError:
    pass
else:
    raise AssertionError
print("algorithms ok")
