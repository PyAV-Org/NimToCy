import closures as m

assert list(m.countTo(4)) == [0, 1, 2, 3]
assert m.countTo.__doc__.strip() == "Counts from 0."
assert list(m.squares([1, 2, 3])) == [1, 4, 9]
assert list(m.both(2, [3])) == [0, 1, 9]
assert list(m.early(10)) == [0, 1, 2]
log = []
assert list(m.guarded([5, 0, 2], log)) == [2, "zero"] and log == ["done"]
g = m.guarded([1, 2], log)
assert next(g) == 10
g.close()
assert log == ["done", "done"]
assert m.sumGen(5) == 10
assert list(m.Walker(3).walk(10)) == [0, 3, 6, 9]
assert m.twiceVia(3, 1) == 7
assert m.scaled(3, 2) == 9
assert m.applied(4, 1) == 9
assert m.counted(5) == 10
assert m.collected(3) == [0, 1, 4]
assert m.lateRead() == 10
assert m.sharedText() == 3
assert m.checkedVia(3) == 3
try:
    m.checkedVia(9)
except ValueError as e:
    assert str(e) == "too big"
else:
    raise AssertionError("no ValueError")

# closures in closures
import gc
import sys

assert m.adderOf(5) == (5 + 20 + 1) * 1000 + (5 + 30 + 1), m.adderOf(5)
assert m.counters(3) == 14 * 10000 + 101 * 10 + (2 + 5), m.counters(3)
assert m.threeDeep(1) == 25 and m.passes(7) == 192 and m.sibling(1) == 7
assert m.texts("!") == "xa1,xb2,ya1,yb2!"
o = object()
before = sys.getrefcount(o)
assert m.held(o) == [o, 1, o, 2]
gc.collect()
assert sys.getrefcount(o) == before, (sys.getrefcount(o), before)
assert m.recursive(3) == 609, m.recursive(3)
assert m.guardedDeep(3) == 3 + 3 + 4 + 3
for bad in (5, 9):
    try:
        m.guardedDeep(bad)
    except ValueError as e:
        assert str(e) == "too deep"
    else:
        raise AssertionError("no ValueError")
assert m.Holder(1000).viaMethod(5) == (1000 + 10 + 1 + 5) + (1000 + 10 + 2 + 5)
assert m.generic(2) == 18
assert m.shadowed(1) == 1 + 10 + 101
s = "ab" * 30
before = sys.getrefcount(s)
assert m.paramsKept(2, s) == s + "x!!" + s + "y!!!"
gc.collect()
assert sys.getrefcount(s) == before

# nested procs that are no closures
assert m.viaSibling(1) == 35, m.viaSibling(1)
assert m.plainOnes(2) == 231, m.plainOnes(2)
assert m.plainWithInner(5) == 18, m.plainWithInner(5)
assert m.sortedBy([3, 1, 2]) == [3, 2, 1]
assert m.plainRaises(1) == 1
for bad in (5, 9):
    try:
        m.plainRaises(bad)
    except ValueError as e:
        assert str(e) == "plain too big"
    else:
        raise AssertionError("no ValueError")
assert m.closureResult(4) == 205

# a loop's variable that a closure shares
assert m.ranged() == [0, 10, 20, 20, 20, 20], m.ranged()
assert m.paired() == ["x0", "yy1", "zzz2", "zzz2", "zzz2", "zzz2"], m.paired()
assert m.tabled() == ["a1", "x!", "y!"], m.tabled()
a, b = object(), object()
ra, rb = sys.getrefcount(a), sys.getrefcount(b)
r = m.objects([a, b])
assert r == [a, b, b, b], r
del r
gc.collect()
assert (sys.getrefcount(a), sys.getrefcount(b)) == (ra, rb)
assert m.marked(["p", "q"]) == ["ap+bp", "aq+bq"], m.marked(["p", "q"])
assert m.heldByName(4) == 5
assert m.unpacked("o") == ["ab3", "o", 3]
assert m.unusedNested(3) == 7
print("closures: all checks passed")
