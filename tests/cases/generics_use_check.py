import generics_base as b
import generics_use as m

assert b.own(42) == 10
n = b.callCount()
assert m.use(3) == [3, 2.5, 153, 0.5, 3, 2], m.use(3)
assert b.callCount() == n + 8, b.callCount()   # (the same variable)
assert not hasattr(m, "clamped") and not hasattr(b, "clamped")
