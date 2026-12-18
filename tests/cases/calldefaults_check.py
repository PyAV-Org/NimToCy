import calldefaults as m

assert m.counted() == 1
assert m.counted() == 2
assert m.counted(10) == 10
assert m.counted() == 3   # (made again at each call)
assert m.scaled() == 6 and m.scaled(1) == 1
a = m.make(1)
assert m.isSentinel(a.linked())
assert a.linked(a) is a
print("calldefaults: all checks passed")
