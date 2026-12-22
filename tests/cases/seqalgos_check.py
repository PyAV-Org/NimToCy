import bisect
import math
import random
import tracemalloc
import seqalgos as m

assert m.ints() == [5, 7, 2, 9], m.ints()
assert m.strs() == ["d", "a", "x", "c"], m.strs()
assert m.inserted(1) == [1, 0]
for f, i in ((m.deleted, 2), (m.deleted, -1), (m.inserted, 2), (m.inserted, -1)):
    try:
        f(i)
    except IndexError:
        assert i >= 0
    except ValueError:
        assert i < 0   # (out of `Natural`'s range, as Nim's RangeDefect)
    else:
        raise AssertionError((f, i))

random.seed(7)
for _ in range(300):
    xs = [random.randrange(-50, 50) for _ in range(random.randrange(0, 70))]
    assert m.sortedInts(xs, False) == sorted(xs)
    assert m.sortedInts(xs, True) == sorted(xs, reverse=True)
    ss = [random.choice(["b", "a", "ab", "", "é", "z"]) for _ in range(random.randrange(0, 40))]
    assert m.sortedStrs(ss) == sorted(ss, key=lambda s: s.encode())
    s = sorted(xs)
    k = random.randrange(-50, 50)
    b, lo, hi, ordered = m.found(s, k)
    assert lo == bisect.bisect_left(s, k) and hi == bisect.bisect_right(s, k) and ordered
    assert (b == -1) == (k not in s) and (b == -1 or s[b] == k)
    u = sorted(set(ss))
    assert m.foundStr(u, "ab") == (u.index("ab") if "ab" in u else -1)

# As Nim's own sort leaves them (its `cmp` of NaN is no order)
got = m.nanSorted()
want = [3.0, "nan", 1.0, "nan", 12.0, 11.0, 10.0, 9.0, 8.0, 7.0, 6.0, 5.0, 2.5, 2.0, 1.0,
        0.5, 0.0, -3.0, "nan", 4.0]
assert all(math.isnan(g) if w == "nan" else g == w for g, w in zip(got, want)), got
assert m.rev(["a", "b", "c"]) == ["b", "c", "a"]
try:
    m.rev(["a"])
except IndexError:
    pass
else:
    raise AssertionError
assert m.revArr() == 4002
assert m.chars("hello") == "ehllo"

for _ in range(50):
    m.sortedStrs(["b", "a"] * 10); m.rev(["a", "b", "c"]); m.strs()
tracemalloc.start()
a = tracemalloc.get_traced_memory()[0]
for _ in range(3000):
    m.sortedStrs(["b", "a"] * 10); m.rev(["a", "b", "c"]); m.strs()
c = tracemalloc.get_traced_memory()[0]
tracemalloc.stop()
assert c - a < 20000, c - a
assert m.zipped([1, 2, 3], [0.5, 1.5]) == [(1, 0.5), (2, 1.5)]
assert m.dotted([1, 2, 3], [4, 5]) == 14 and m.dotted([], [1]) == 0
assert m.unzipped([1, 2, 3], [0.5, 1.5]) == ([1, 2], [0.5, 1.5])
print("seqalgos ok")

# `sort` and `sorted` by a `cmp`: what native Nim gives
assert m.sortedBy(9) == "c4 h4 e3 b2 g2 d1 i1 a0 f0 a e bb ff ccc dddd dddd ccc bb ff a e b a z m a2 b1 m3 z3 [5, 4, 1] ff e dddd ccc bb a @[9, 7, 12, 1, 30] 4".split(" ")[:29] + ["[5, 4, 1]", "ff", "e", "dddd", "ccc", "bb", "a", "@[9, 7, 12, 1, 30]", "4"], m.sortedBy(9)
items = ["d", "c", "boom", "b", "a", "e", "f"]
got = m.raising(items)
assert got[-1] == "raised" and sorted(got[:-1]) == sorted(items), got
assert m.raising(["b", "a"]) == ["a", "b"]
