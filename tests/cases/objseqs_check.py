import gc
import sys

import objseqs as m

a, b = object(), object()
assert m.made(a, b) == [b, a, b, a]
assert m.edited([1, 2, 3, 4]) == ["first", 3, 7, None]
xs = [1, "two", 3.0]
assert m.copied(xs) == ([0, "two", 3.0, None], xs) and xs == [1, "two", 3.0]
assert m.walked(["a", "b", "c", "d"]) == (4, ["b", "d"], ["m"] * 4)
assert m.sliced([1, 2, 3, 4]) == ([2, 3], [1, 2, 3, 4, 1])
assert m.compared([1, 2], [1, 2], 2) == (True, True, "@[1, 2]")
assert m.compared([1, 2], [1, 3], 5) == (False, False, "@[1, 2]")
assert m.fresh(3) == [None, None, "end"]
assert m.strs(["x", "y"]) == ["x", "y", "z"]
try:
    m.strs(["x", 1])
    raise SystemExit("no TypeError")
except TypeError:
    pass
assert m.nested([[1], []]) == [[1, "in"], [], [None]]
assert m.paired([1]) == ([1, 1, "p"], 1)
assert m.kidNames(m.tree()) == ["kid"]
assert m.viaPlain("q") == ["q", "q"]
assert m.asList(1) == [1, 1] and type(m.asList(1)) is list

# each item's references are the seq's: none kept, none lost
o = object()
before = sys.getrefcount(o)
for _ in range(1000):
    m.made(o, o); m.edited([o, o, o, o]); m.copied([o]); m.walked([o, o])
    m.sliced([o, o, o]); m.compared([o], [o], o); m.nested([[o], [o]])
    m.paired([o]); m.viaPlain(o); m.asList(o)
assert sys.getrefcount(o) == before, (sys.getrefcount(o), before)

class Eq:
    def __eq__(self, other):
        raise ValueError("no ==")
try:
    m.compared([Eq()], [Eq()], 1)
    raise SystemExit("no ValueError")
except ValueError:
    pass

# a seq field's objects are the collector's: the cycle through them goes
gc.collect()
t = m.tree()
assert gc.is_tracked(t)
del t
assert gc.collect() >= 2
print("objseqs: all checks passed")
assert m.viewed([1, None, 3]) == (1, 2, ["b", None, None], None), m.viewed([1, None, 3])
o = object()
before = sys.getrefcount(o)
for _ in range(1000): m.viewed([o, o])
assert sys.getrefcount(o) == before
print("objseqs: openArrays checked")
assert m.unpacked(1, None) == ("xyz1a2b", [1, None, 1]), m.unpacked(1, None)
o = object()
before = sys.getrefcount(o)
for _ in range(1000): m.unpacked(o, o)
assert sys.getrefcount(o) == before
print("objseqs: unpacking checked")
assert m.pairsOf(1, "b", None) == [1, "b", "b", None]
assert m.pairsOf() == [] and m.pairsOf(1) == []
print("objseqs: args slices checked")

# a seq of objects that hold Python objects
import sys
assert m.names() == 1
held = "x" * 50
before = sys.getrefcount(held)
assert m.keptName(held, 9) is held
assert sys.getrefcount(held) == before
assert m.bumped(5) == (2 * 10 + 1) + (7 * 10 + 2) + 2 + (1000 + 7) + 800000, m.bumped(5)

# `xs[^1]` of a seq of objects
for _ in range(100):
    assert m.lastTwo(4) == 32 and m.lastLeaf(4) == 97
    assert m.lastViaParam(3) == 2 and m.swapEnds(3) == 203
print("objseqs: backwards indices checked")

# a seq's literal of objects and tuples that hold strings and seqs
for _ in range(100):
    assert m.plains(4) == "c:4:0;r:2:2;r2:2:3;", m.plains(4)
    assert m.pairsLit(1) == "a!1b2c0", m.pairsLit(1)
print("objseqs: literals of holders checked")
