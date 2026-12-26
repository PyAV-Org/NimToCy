import verbatims as m

assert m.summed(2, 5) == 21
assert m.mode(True) == 5 and m.mode(False) == 0
assert m.counted() == 8 and m.counted() == 9
assert m.bits() == 16
assert m.plain(9, 2) == 7
