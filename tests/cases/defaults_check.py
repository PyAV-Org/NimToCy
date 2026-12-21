import defaults as m

assert m.strLen() == 0
assert m.bytesLen() == 0
assert m.tupLen() == 0
assert m.typedTupLen() == 0
assert m.listLen() == 0
assert m.dictLen() == 0

assert m.noStr() == ""
assert m.noBytes() == b""
assert m.noTuple() == ()
assert m.noList() == []
assert m.noDict() == {}

# A fresh list each call: not one shared default.
a = m.appended(1)
b = m.appended(2)
assert a == [1] and b == [2], (a, b)

assert m.setFirst(True) == "yes1"
assert m.setFirst(False) == "no0"
print("all checks passed")
