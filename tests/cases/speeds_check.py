import os
import re
import speeds as m

assert m.interleaved([1, 2, 3], [10, 20, 30]) == [1, 10, 2, 20, 3, 30]
assert m.interleaved([], [5]) == []
assert m.summed([1, 2, 3]) == 3006
assert m.summed([]) == 0

# The C beside the module, where the build left it: no marker for
# `optimization`, and `restrict` for `noalias`.
c = re.sub(r"(\.[^.\\/]*)?\.(so|pyd)$", ".c", m.__file__)
if c.endswith(".c") and os.path.exists(c):
    src = open(c, encoding="utf-8").read()
    assert "optimization" not in src.splitlines()[1]
    assert src.count("uint16_t *__restrict v_") == 6, src.count("uint16_t *__restrict v_")
    assert re.search(r"int \*__restrict v_p = ", src) and re.search(r"int \*__restrict v_q = ", src)
