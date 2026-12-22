import quiet_base as qb
import quiet_use as qu

a, b = qb.make(3, False), qb.make(5, True)
assert qu.score(a, 4) == 7
assert qu.score(b, 4) == -1
assert qb.both(b) == -1 and qb.both(a) == 7
assert qu.minusOne(a) == -1
assert qu.chain(a, b) is True
assert qu.chain(a, b) is False
assert qu.strict(b) == 5
try:
    qu.strict(a)
except ValueError as e:
    assert str(e) == "negative"
else:
    raise AssertionError("no error")
print("ok")
