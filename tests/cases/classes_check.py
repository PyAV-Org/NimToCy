"""Behaviour checks for tests/cases/classes.nim, run against the compiled module."""
from fractions import Fraction

import classes

assert classes.pick("fast") is classes.Mode.FAST
assert classes.pick("SLOW") is classes.Mode.SLOW
assert classes.half(Fraction(3, 4)) == Fraction(3, 8)
assert classes.kinds() == ("mode", classes.Mode, classes.Shape)
assert classes.isMode(classes.Mode.FAST) and classes.isMode(classes.make(3))
assert not classes.isMode(3)
assert classes.make(4).sides == 4
print("classes ok")
