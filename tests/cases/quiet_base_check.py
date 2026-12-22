import quiet_base as qb

a, b = qb.make(3, False), qb.make(5, True)
assert qb.both(b) == -1 and qb.both(a) == 3
print("ok")
