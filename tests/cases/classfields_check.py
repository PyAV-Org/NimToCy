import classfields as m

i = m.Inner()
b = m.Box(i)
b.inner = i
b.maybe = None
b.maybe = i
del b.maybe
assert b.inner is i and b.maybe is None
assert m.innerSize(b) == 0
for act in [lambda: setattr(b, "inner", None), lambda: delattr(b, "inner")]:
    try:
        act()
    except TypeError as e:
        assert str(e) == "Box.inner must not be None", e
    else:
        raise AssertionError("None accepted")
try:
    b.inner = 5
except TypeError:
    pass
else:
    raise AssertionError("an int accepted")
assert b.inner is i
print("classfields: all checks passed")
