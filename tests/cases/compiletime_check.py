import compiletime as m

assert [m.primeAt(i) for i in range(4)] == [2, 3, 5, 7]
assert m.lastPrime() == 7 + 300 + 4000
assert m.primeSum() == 17 + (0 * 3 + 1 * 2 + 2 * 1) * 10
assert m.doubled() == 6
assert m.localSorted() == 30
assert [m.word(i) for i in range(3)] == ["apple", "fig", "pear"]
assert m.wordsLen() == 12
assert [m.letterAt(i) for i in range(3)] == [97, 98, 99]
assert m.shouted() == "AB!"
assert m.halved() == 3.5
print("compiletime ok")
