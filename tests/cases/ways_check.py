"""Behaviour checks for tests/cases/ways.nim, run against the compiled module."""
import ways

item = ways.Item()
assert repr(item) == "<Item none of 0>", repr(item)
assert item.describe() == "item: 0"
assert item.describe(name="box") == "box: 0"
assert ways.total([("a", (1, 4)), ("b", (2, 3))]) == 4 + 1 - 4
assert ways.kind(3) == "int" and ways.kind("3") == "other"
assert ways.truth(2) is True and ways.truth(0) is False
assert ways.areaOf(ways.Square(3)) == 9
assert ways.bigSquare(ways.Square(3)) is True
assert ways.bigSquare(ways.Square(2)) is False
assert ways.bigSquare(ways.Shape()) is False
assert ways.Item().unit() == "steps"
assert ways.Item().stepped() == 40
print("ways ok")
