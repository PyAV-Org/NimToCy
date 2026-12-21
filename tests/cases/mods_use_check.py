import gc
import mods_base
import mods_use

c = mods_base.Counter(3)
assert mods_use.bumped(c, 2) == 5 and mods_use.countOf(c) == 5
s = mods_use.Stepper(10)
assert isinstance(s, mods_base.Counter)
assert mods_use.bumped(s, 2) == 20 and mods_use.bumped(s, 1) == 30
assert mods_use.kindOf(c) == "counter" and mods_use.kindOf(s) == "stepper"
assert mods_base.nameOf(s) == "stepper" and s.kind() == "stepper"
assert mods_use.cleared(s) == 0 and mods_use.bumped(s, 1) == 10
assert mods_use.doubled(4) == 9
assert mods_use.labelled(5) == "<5>"
assert mods_use.positive(3) == 3
try:
    mods_use.positive(0)
except ValueError as e:
    assert str(e) == "not positive: 0"
else:
    raise AssertionError("no ValueError")
try:
    mods_use.countOf("x")
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
# (a subclass holds objects as its base does: the collector sees them)
mods_use.tagged(s, s)
assert gc.is_tracked(s)
del s
gc.collect()
assert mods_use.spanned() == (6, "span", [1, 2])
assert mods_use.remember(5) == 2 and mods_base.historyOf() == [1, 5]
assert mods_use.limited(100) == 8 and mods_use.limited(3) == 3
assert mods_use.registered("a", 1) == {"a": 1}
assert mods_use.summed(c, 4) == 6
class HasLabel:
    def label(self): return "its own"
    def __str__(self): return "h"
assert mods_use.labeled(HasLabel()) == "<h>"
assert mods_use.labeled(3) == "<3>"
assert mods_use.retagged(7) == (1, "bb:a:7")
_s = mods_use.sealedHere(4)
assert type(_s).__name__ == "Sealed" and _s.n == 5
_s = mods_use.sealedSubHere()
assert type(_s) is mods_use.SealedHere and (_s.n, _s.m) == (0, 3)
try:
    mods_use.SealedHere()
    raise AssertionError("made")
except TypeError:
    pass
assert mods_use.area(3, 4) == 15
assert mods_use.counterMade(4, "t") == (4, "t")
print("mods_use: all checks passed")
