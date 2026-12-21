"""Behaviour checks for tests/cases/classes.nim, run against the compiled module."""
import sys
from fractions import Fraction

import classes

assert classes.pick("fast") is classes.Mode.FAST
assert classes.pick("SLOW") is classes.Mode.SLOW
assert classes.half(Fraction(3, 4)) == Fraction(3, 8)
assert classes.kinds() == ("mode", classes.Mode, classes.Shape)
assert classes.isMode(classes.Mode.FAST) and classes.isMode(classes.make(3))
assert not classes.isMode(3)
assert classes.make(4).sides == 4
sq, sq2 = classes.newBlock(), classes.newBlock()
r = classes.converted(sq, sq2)
assert r[0] is sq and r[1] is sq2
assert classes.narrowed(sq) is sq and classes.noPiece() is None
try:
    classes.narrowed(classes.newPiece())
    raise SystemExit("no TypeError")
except TypeError as e:
    assert str(e) == "Cannot convert classes.Piece to classes.Block", e
assert classes.partOf(3, "a") == (3, "a", None, 0.5)
assert classes.wholeOf(5) == (5, 2, "w", 7, "in", None)
assert classes.wholeLater() == (1, "late")
assert classes.ranOf() == (False, 3, False, True)
lab = "".join(["la", "bel"])
held = sys.getrefcount(lab)
p = classes.madePart(lab)
assert type(p) is classes.Part and classes.labelOf(p) == (lab, lab)
assert sys.getrefcount(lab) == held + 2
del p
assert sys.getrefcount(lab) == held
print("classes ok")
