import seqs as m

assert m.api(4) == [0, 1, 4, 9, 114, 5]
assert m.weighted([1.0, 2.5, 3.0]) == 2.5 + 6.0 + 1000
assert m.weighted((x / 2 for x in range(3))) == 0.5 + 2.0
assert m.lit() == [3, 1, 2]
assert m.ops() == [[1, 2, 3, 9, 1, 2, 3], [1, 2, 3, 4], 1, 4, True, True,
                   True, True, [2, 3], [1, 2, 3], [3, 9]], m.ops()
assert m.text() == "@[0, 1, 4] @[true, false] @[1.5, 2.0] @['a', 'b']", m.text()
assert m.byRef() == [7, 8, 9]
assert m.fromCalls() == 9 + 5 + 5
assert m.colorOrds() == [2, 0]
assert m.smalls([3, 4]) == [3, 4, 1]
assert m.fromArray() == [0.5, 0.25]
assert m.emptyOps() == 3
assert m.readAt([5, 6], 1) == 6
for bad, msg in [(2, "index 2 not in 0 .. 1"), (-1, "index -1 not in 0 .. 1")]:
    try:
        m.readAt([5, 6], bad)
    except IndexError as e:
        assert str(e) == msg, str(e)
    else:
        raise AssertionError("no IndexError")
try:
    m.readAt([], 0)
except IndexError as e:
    assert "empty" in str(e)
else:
    raise AssertionError("no IndexError")
try:
    m.popEmpty()
except IndexError:
    pass
else:
    raise AssertionError("no IndexError")
try:
    m.shrinking()
except IndexError:
    pass
else:
    raise AssertionError("no IndexError")
try:
    m.weighted(["x"])
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert m.keptEach([5, 6]) == [[0, 6], [1, 6], [2, 6], [0, 0], [0, 1], [0, 2]], m.keptEach([5, 6])
assert m.reused([7, 8, 9]) == [[7, 8, 0], [7, 8, 1], [7, 8, 2], [7, 8, 9]]
assert m.movedOut() == [[1, 2], [1, 2]], m.movedOut()
assert m.aliasCursor([1, 2, 3]) == 9
assert m.arrayCopies() == (1, 100, 0, 7)
assert m.branchCopy(True, [1], [2]) == ([1], [2], [1, 0])
assert m.branchCopy(False, [1], [2]) == ([1], [2], [2, 0])
assert m.tupleCopy([0]) == ([0], [0, 2])
assert m.inferredSeqs(True, [0], [[7], [8]]) == (
    [0], [0, 1], [0, 2], [[7], [8]], [7, 8], [[0, 4], [0]], [0, 5], [0, 6])
assert m.pointers(0) == -1 and m.pointers(3) == 6
assert list(m.marked(3)) == [0, 0, 1, 2, -2]
g = m.marked(1000); next(g); del g   # (dropped between yields: its seq freed)
assert m.defaulted() == (1, 7) and m.defaulted() == (1, 7)
assert m.defaulted([1, 2], [3]) == (3, 4)
assert m.unsignedText() == "@[1, 255] @[65535] @[4294967295]", m.unsignedText()

assert m.bumped(1) == [102, 103, 104]
assert m.paired() == [10, 21, 32]
assert m.movedPoints() == [3, 7]
assert m.bagCopy() == [9, 2, 1, 2, 3], m.bagCopy()
assert m.bagResults(5) == 20, m.bagResults(5)
assert m.shelfCopy() == [1.5, 1.5, 2.5, 23.0], m.shelfCopy()
assert m.bagArray() == [0, 10, 20, 0, 10, 20, 99, 0], m.bagArray()
assert m.bagKeeper() == [0, 10, 5, 0], m.bagKeeper()
assert m.tupleSeq() == (1, 2), m.tupleSeq()
assert m.bagReset() == 0
assert m.bagMitems() == [1, 11, 21], m.bagMitems()
assert m.bagModule() == 4
m.tallyAdd(4); m.tallyAdd(6)
assert m.tallySeen() == [4, 6]
assert m.tallySum() == 10 + 6 + 20 + 3, m.tallySum()
assert m.reseed() == [5, 8, 7, 8, 9], m.reseed()
m.tallyClear(); assert m.tallySeen() == []
assert m.hear("a") == 1 and m.hear("b") == 2
assert m.mutated() == ([10, 20, 30], ["a0", "b1"], [1.5, 3.5]), m.mutated()
print("seqs: mitems and mpairs checked")
assert m.knownSystem("linux") and not m.knownSystem("plan9") and not m.knownSystem("")
assert m.otherSystem("plan9") and not m.otherSystem("macosx") and not m.otherSystem("")
assert m.isSmallPrime(5) and not m.isSmallPrime(4)
assert m.inStrings("b", ["a", "b"]) and not m.inStrings("c", ["a", "b"])
assert not m.inStrings("c", [])
assert m.inFloats(1.5, [1.5, 2.0]) and not m.inFloats(1.5, [1.5, 0.5])
assert m.whereIn("b", ["a", "b", "b"]) == 1 and m.whereIn("z", ["a"]) == -1
assert m.inFixed("y") and not m.inFixed("z")
print("seqs: `in` of arrays and seqs checked")
assert m.namedItems(["ab", "c"]) == 3
assert m.namedItemsStr("h\u00e9llo") == 6 and m.namedItemsPyStr("h\u00e9llo") == 5
assert m.namedItemsObj((1, 2)) == [1, 2] and m.namedItemsObj("ab") == ["a", "b"]
assert m.namedPairs([5, 6, 7]) == 20
assert m.namedPairsObj([(1, 2), (3, 4)]) == [2, 4]
print("seqs: variables named `items` and `pairs` checked")
assert [m.pickedColor(0, False), m.pickedColor(1, False), m.pickedColor(1, True),
        m.pickedColor(2, True)] == [True, False, True, False]
assert m.sizedIf(True) == 2 and m.sizedIf(False) == 0
print("seqs: an empty branch of an `if` checked")
assert m.parenLoop(5) == 10 and m.parenLoop(0) == 0
assert m.parenBlock([1, 2]) and not m.parenBlock([1, 5])
assert m.parenCount(3) == 10 and m.parenCount(0) == 7
assert m.parenObjects((1, "a")) == [1, "a"]
print("seqs: loops in parentheses checked")
