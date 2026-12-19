# The subclasses' modules first: each imports kin_base as it starts, which
# imports them back before they have made their classes.
import kin_sub
import kin_more
import kin_base

s = kin_base.makeKin(1)
assert type(s) is kin_sub.Sub
assert s.kind() == "sub"
assert kin_base.sizeVia(s) == 3
assert kin_base.extraOf(s) == 0
assert kin_base.addExtra(s) == 1 and kin_base.sizeVia(s) == 4
m = kin_base.makeKin(2)
assert type(m) is kin_more.More and m.kind() == "more"
assert kin_base.sizeVia(m) == 30 and kin_base.extraOf(m) == -1
b = kin_base.makeKin(0)
assert type(b) is kin_base.Base and b.kind() == "base"
assert b.describe() == "a base of 3" and s.describe() == "a sub of 4"
assert kin_base.extraOf(b) == -1
print("kin_base: all checks passed")
