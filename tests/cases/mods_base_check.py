import mods_base

c = mods_base.Counter(2)
assert mods_base.nameOf(c) == "counter" and c.kind() == "counter"
print("mods_base: all checks passed")
