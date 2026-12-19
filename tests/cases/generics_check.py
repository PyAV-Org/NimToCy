import os
import re
import generics as m

assert m.unpack([1, 2, 3, 4, 5, 6], 3, 8) == [1, 4, 2, 5, 3, 6]
assert m.unpack([1, 2, 3, 4, 5, 6, 7, 8], 4, 16) == [1, 5, 2, 6, 3, 7, 4, 8]
assert m.unpack([70000, 2, 3, 4], 4, 32) == [70000, 2, 3, 4]
assert m.unpack([], 3, 8) == []
assert m.basics() == [42, 2.5, 144, -14, 4, 4.5, -4, 3.0, 2.0, 98, True, 2], m.basics()
assert m.places() == [303, 0.75, 300, 10, 4.0, 6, 1.5, 5, [10, 20, 30], 600, 8,
                      31, 1288, 123], m.places()
assert m.composed() == [8, 2.5, 1, 3628800, 120, 120.0, 3], m.composed()
assert m.checkedSum(1, 2.5) == 3.5
for a, b, msg in [(-1, 2.5, "negative: -1"), (1, -2.5, "negative: -2.5")]:
    try:
        m.checkedSum(a, b)
    except ValueError as e:
        assert str(e) == msg, str(e)
    else:
        raise AssertionError("no ValueError")
assert m.nested(3) == 33
assert not hasattr(m, "twice") and not hasattr(m, "packedRow")

# The C beside the module, where the build left it: an instance for each
# sample type, whose `noalias` pointers are `restrict`.
c = re.sub(r"(\.[^.\\/]*)?\.(so|pyd)$", ".c", m.__file__)
if c.endswith(".c") and os.path.exists(c):
    src = open(c, encoding="utf-8").read()
    for bits in (8, 16, 32):
        assert "_packedRow__u%d(" % bits in src, bits
        n = src.count("uint%d_t *__restrict v_" % bits)
        assert n == 10, (bits, n)   # (5 parameters, declared and defined)

assert m.libSeq() == [22, 243, 9, 1, 1, -1, 2, 13, 9, 3], m.libSeq()
assert m.libArray() == [4.5, 2.5, 0.5, 1.0, 2.5], m.libArray()
