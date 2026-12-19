# kin_more alone first (see kin_base_check.py).
import kin_more
import kin_base

assert kin_base.makeKin(2).kind() == "more"
assert kin_base.makeKin(1).kind() == "sub"
print("kin_more: all checks passed")
