import ways
import ways_use

item = ways.Item()
assert ways_use.grownBy(item) == 2
assert ways_use.grownSpread(item, 4) == 4
assert ways_use.grownNamed(item) == 3
assert ways_use.spannedNamed(item) == 2 * 10000 + 10 * 100 + 5
assert ways_use.spannedLast(item) == 3 * 10000 + 10 * 100 + 7
assert ways_use.steppedExtra(item) == 41
import gc
h = ways_use.Holder(4)
ways_use.holdItself(h)
assert ways_use.heldOf(h) is h and ways_use.plainN(h) == 4
assert gc.is_tracked(h) and not gc.is_tracked(ways.Plain(3))
assert ways_use.plainN(ways.Plain(3)) == 3
del h
gc.collect()
print("ways_use: all checks passed")
