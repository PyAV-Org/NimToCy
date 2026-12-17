import asciicase as m

assert m.upper("abc xyz") == "ABC XYZ"
assert m.upper("ÄbçDé ßü") == "ÄBçDé ßü"   # (ASCII's only)
assert m.upper("") == ""
assert m.upper("A1@[`{") == "A1@[`{"
assert m.lower("ABC Xyz") == "abc xyz"
assert m.lower("ÄBÇ") == "ÄbÇ"
assert m.upper("a\ud800b") == "A\ud800B"   # (a lone surrogate, kept)
assert m.joinedLower("AB", "Cd") == "abcd"

assert m.upperChars("abc Āé") == "ABC Āé"
assert m.lowerFirst("Āb") == "Ā"
assert m.lowerFirst("Qb") == "q"
assert m.upperOrd() == ord("Q") + ord("q")
assert m.roundTrip("aBç") == "ABç"
