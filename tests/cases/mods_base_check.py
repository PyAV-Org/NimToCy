import mods_base

c = mods_base.Counter(2)
assert mods_base.nameOf(c) == "counter" and c.kind() == "counter"
for _f in (mods_base.Sealed, mods_base.SealedSub, mods_base.sealedCalled,
           lambda: object.__new__(mods_base.Sealed)):
    try:
        _f()
        raise AssertionError("made")
    except TypeError as _e:
        # (`object.__new__`'s says so its own way, before 3.13)
        assert "cannot create" in str(_e) or "not safe" in str(_e), _e
assert mods_base.sealed(4).n == 4
assert type(mods_base.sealedSub()) is mods_base.SealedSub and mods_base.sealedSub().n == 2
print("mods_base: all checks passed")
