import idioms

b = idioms.Box()
assert idioms.ident(b) == id(b)
assert [idioms.locked(b) for _ in range(4)] == [1, 2, 3, -1]
assert type(idioms.sentinel()) is object
assert idioms.numeric(1) and idioms.numeric(2.5) and not idioms.numeric("x")
assert idioms.asBox(b) == 4 and idioms.asBox(3) == -1
assert not idioms.hasRaw(b)
assert idioms.labelOr(b) == "none" and idioms.labelOr(idioms.Box("x")) == "x"
assert idioms.cLength(b"abc") == 3 and idioms.cLength(bytearray(b"ab")) == 2
for wrong in (5, "abc"):   # (a str only under `c_string_encoding`)
    try:
        idioms.cLength(wrong)
    except TypeError:
        pass
    else:
        raise AssertionError("no TypeError")
assert idioms.utf8Size("héllo") == 6
print("idioms: all checks passed")
