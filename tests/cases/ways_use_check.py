import ways
import ways_use

item = ways.Item()
assert ways_use.grownBy(item) == 2
assert ways_use.grownSpread(item, 4) == 4
assert ways_use.grownNamed(item) == 3
print("ways_use: all checks passed")
