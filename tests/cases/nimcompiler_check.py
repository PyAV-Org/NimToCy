import nimcompiler as m

assert m.cube(5) == f"{5 * 1000000007 * 1000000007} false 2", m.cube(5)
assert m.cube(-3) == f"{-3 * 1000000007 * 1000000007} true 2", m.cube(-3)
assert m.third(100) == 33 and m.third(-100) == -33
assert (m.compared(1, 2), m.compared(2, 2), m.compared(3, 2)) == (-1, 0, 1)
assert m.pickedOf(7) == 1
assert (m.steppedBy(2), m.steppedBy(6), m.steppedBy(5)) == (5, 11, 11)
assert m.scaledMark(3) == "4.5m", m.scaledMark(3)
print("ok")
