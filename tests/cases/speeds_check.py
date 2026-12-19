import os
import re
import speeds as m

assert m.interleaved([1, 2, 3], [10, 20, 30]) == [1, 10, 2, 20, 3, 30]
assert m.interleaved([], [5]) == []

# The C beside the module, where the build left it: the marker.
c = re.sub(r"(\.[^.\\/]*)?\.(so|pyd)$", ".c", m.__file__)
if c.endswith(".c") and os.path.exists(c):
    lines = open(c, encoding="utf-8").read().splitlines()
    assert lines[1] == "/* nimtocy: optimization=speed */", lines[:2]
