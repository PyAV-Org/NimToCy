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
run()
before = sys.getrefcount(k)
for i in range(2000): run()
after = sys.getrefcount(k)
assert after == before, (before, after)
print("objtuples ok")
