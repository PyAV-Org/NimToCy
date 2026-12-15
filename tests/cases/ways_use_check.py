import ways
import ways_use

item = ways.Item()
assert ways_use.grownBy(item) == 2
assert ways_use.grownSpread(item, 4) == 4
assert ways_use.grownNamed(item) == 3
assert ways_use.spannedNamed(item) == 2 * 10000 + 10 * 100 + 5
assert ways_use.spannedLast(item) == 3 * 10000 + 10 * 100 + 7
assert ways_use.steppedExtra(item) == 41
print("ways_use: all checks passed")
