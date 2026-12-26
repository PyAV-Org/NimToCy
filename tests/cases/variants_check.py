import gc

import variants as m

for _ in range(200):
    assert m.treeTotal(5) == 29, m.treeTotal(5)
    assert m.treeText(5) == '[15, "abc!", none, (2 . [3, "xy"])]', m.treeText(5)
    assert m.treeLines(5) == 212
    assert m.shapes(4) == "c:48:0;r:8:2;r2:8:3;", m.shapes(4)
    assert m.kinds() == "kInt kStr kList kNone "
gc.collect()
print("ok")
