import time
import nimstrings as m

# Its bytes, UTF-8: "é" is two
assert m.byteLen("é!") == 3
assert m.byteAt("é!", 0) == 0xC3 and m.byteAt("é!", 1) == 0xA9
assert m.lastByte("añ") == 0xB1
assert m.highOf("abc") == 2 and m.highOf("") == -1

assert m.edited("hello") == "Jello!?!", m.edited("hello")
assert m.grownTo(30) == 30 + ord("d")
assert m.zeros(3) == "012"

# add in a loop: Nim's, linear (a million in well under a second)
t = time.perf_counter()
assert m.grownTo(1_000_000) == 1_000_000 + ord("a") + (999_999 % 26)
assert time.perf_counter() - t < 0.5, time.perf_counter() - t

assert m.copies() == "abcd/abcx"
assert m.passed("a") == "a+>w>", m.passed("a")
assert m.cursorOf("abc") == 3 + 10

assert m.sliced("abcdef") == ("bcd", "bc", "cdef", "de", "abcdef", ""), m.sliced("abcdef")

assert m.compared("a", "b") == (False, True, True, True, False, False, -1)
assert m.compared("b", "b") == (True, False, False, True, False, True, 0)
assert m.compared("ab", "a") == (False, True, False, False, True, True, 1)
# (by bytes, unsigned: "é" (C3 A9) is after "z")
assert m.compared("é", "z") == (False, True, False, False, True, True, 1)

assert m.has("hello", ord("l"), "ell") == (True, True, True)
assert m.has("hello", ord("z"), "elo") == (False, False, False)
assert m.has("hello", ord("h"), "") == (True, True, True)

assert [m.caseOf(s) for s in ["one", "two", "deux", "three", ""]] == [1, 2, 2, 0, 0]
assert m.upperOf("aé z") == "Aé Z"

assert m.bytesOf("aé") == [0x61, 0xC3, 0xA9]
assert m.indexed("abxd") == 2 and m.indexed("ab") == -1

assert m.dollars(42, 200, True, ord("c")) == "42,200,true,c,-42"
assert m.dollars(-7, 0, False, ord("z")) == "-7,0,false,z,7"

assert m.viaC("héllo") == (6, "héllo")

assert m.echoed("x") == "x"
for bad in [None, 1, b"x"]:
    try:
        m.echoed(bad)
    except TypeError:
        pass
    else:
        raise AssertionError("no TypeError of " + repr(bad))

# Conversions: UTF-8, "surrogateescape" both ways
assert m.fromPy("ä", "b") == "b|ä"
try:
    m.fromPy(1, "b")
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert m.toPy("ab") == "ab!ab"
assert m.lenBoth("añ") == (3, 2)
raw = b"\xff\xfeok\x80"
odd = raw.decode("utf-8", "surrogateescape")
assert m.echoed(odd) == odd
assert m.byteLen(odd) == 5 and m.byteAt(odd, 0) == 0xFF
assert m.edited(odd).encode("utf-8", "surrogateescape") == b"J\xfeok\x80!?!"
assert m.zeros(0) == ""

# Python's containers: each item converted where it crosses
assert m.inList(["a", "é"]) == ["a.", "é.", "aé"], m.inList(["a", "é"])
assert m.inDict() == {"one": 1, "two": 2}
assert m.keyed({"k": 5}, "k") == 5
assert m.inTuple("ab") == ("ab!", 2, "ab!x"), m.inTuple("ab")

n = m.newNamed("bob")
assert n.name == "bob" and n.tag == "bob#"
n.rename("by")
assert n.name == "bobby" and n.tag == "bobby#" and n.nameLen() == 5
n.name = "é"
assert n.nameLen() == 2 and n.name == "é"
try:
    n.name = 3
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
del n

assert m.greet("you") == "hello, you"
assert m.counted(4) == "xxxx"

assert list(m.words("a bc  d")) == ["a", "bc", "", "d"]
g = m.words("x y")
assert next(g) == "x"
del g

# Out of bounds: IndexError, as Nim's
for f, args in [(m.at, ("ab", 2)), (m.at, ("", 0)), (m.at, ("ab", -1)),
                (m.setAt, ("ab", 5))]:
    try:
        f(*args)
    except IndexError:
        pass
    else:
        raise AssertionError("no IndexError: " + repr(args))
assert m.at("ab", 1) == ord("b")
assert m.setAt("abc", 1) == "a_c"
print("nimstrings: all checks passed")
