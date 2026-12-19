# kin_base first, then its subclasses' modules (see kin_base_check.py).
import kin_base
import kin_sub

# (a subclass made first by its own module: kin_base finds its data then)
s = kin_sub.withExtra(5)
assert kin_base.extraOf(s) == 5 and kin_base.addExtra(s) == 6
assert kin_base.sizeVia(s) == 6 and s.describe() == "a sub of 6"
assert kin_base.makeKin(1).kind() == "sub"
assert list(s.parts()) == [3, 6] and list(kin_base.makeKin(0).parts()) == [3]
assert kin_base.baseTag() == 1 and kin_sub.subTag() == 2
assert kin_base.kinRoot(9.0) == 3.0 and kin_sub.kinFloor(2.5) == 2
assert kin_base.math is kin_sub.math
assert kin_base.makeKin(2).kind() == "more"
print("kin_sub: all checks passed")
