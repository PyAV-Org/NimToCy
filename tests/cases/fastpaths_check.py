import fastpaths as m


def raises(exc, f, *args):
    try:
        f(*args)
    except exc as e:
        return str(e)
    raise AssertionError("no " + exc.__name__)


assert m.counted([5, 6, 7]) == 0 * 5 + 2 * 7
assert m.counted([]) == 0
assert m.countedTuple((9, 9, 9)) == 3
assert m.grownWalk(5) == 1 + 2 + 3 + 4 + 5


class Sub(list):
    def __iter__(self):
        return iter(["sub"])


def gen():
    yield 1
    yield 2


assert m.walked(Sub([1, 2])) == ["sub"]
assert m.walked(gen()) == [1, 2]
assert m.walked((3, 4)) == [3, 4]

assert m.charAt("hello", 2) == 1 and m.charAt("hello", 0) == 0
assert m.charAt("hello", -2) == 1 and m.charAt("hello", -5) == 0
assert "out of range" in raises(IndexError, m.charAt, "hello", 5)
assert "out of range" in raises(IndexError, m.charAt, "hello", -6)
assert m.wideAt("hée", 2) and not m.wideAt("hée", 1)

assert m.byteAt(b"\x00\xff", 1) == 255 and m.byteAt(b"ab", -2) == 97
assert "out of range" in raises(IndexError, m.byteAt, b"ab", 2)
assert "out of range" in raises(IndexError, m.byteAt, b"", -1)
assert m.byteObj(b"abc", 1) == 98 and m.lastByte(b"xyz") == 122


raises(TypeError, m.byteAt, None, 0)   # (a def refuses None)


# (a subclass of a builtin is refused, as Cython refuses one; not an int's)
class B(bytes):
    pass


class L(list):
    pass


assert "expected bytes, got B" in raises(TypeError, m.byteAt, B(b"hi"), 0)
assert "expected list, got L" in raises(TypeError, m.counted, L([1]))
assert m.charAt("hello", True) == 0

assert m.strPart("hello", 1, 3) == "el"
assert m.strPart("hello", -3, -1) == "ll"
assert m.strPart("hello", 3, 1) == ""
assert m.strPart("hello", -99, 99) == "hello"
assert m.strTail("hello", 2) == "llo" and m.strTail("hello", -2) == "lo"
assert m.strTail("hello", 9) == ""
assert m.strInner("hello") == "ell" and m.strInner("h") == ""
assert m.listPart([1, 2, 3, 4], 1, 2) == [2, 3]
assert m.listPart([1, 2, 3, 4], -3, -2) == [2, 3]
assert m.listPart([1, 2], 5, 9) == []
assert m.tuplePart((1, 2, 3), 1) == (2, 3) and m.tuplePart((1, 2, 3), -1) == (3,)
assert m.bytesPart(b"hello", 1, 4) == b"ell" and m.bytesPart(b"hello", -2, 99) == b"lo"
raises(TypeError, m.strPart, None, 0, 1)


assert m.digits(-12, 2**64 - 1, -7) == "-12|18446744073709551615|-7|-12|-12"
assert m.digits(-2**63, 0, 0) == "-9223372036854775808|0|0|-9223372036854775808|-9223372036854775808"

assert m.lens([1], (1, 2), {}) == 120
raises(TypeError, m.lens, None, (), {})

assert m.summed(2, 3) == 11 and m.floats(1.5) == 2.0
assert m.among(3) and not m.among(4)
assert m.swapped(4) == m.swapped(4) and m.swapped(0) == 1002
a, b = 1, 2
for i in range(5):
    a, b = b, a + i
assert m.swapped(5) == a * 1000 + b
assert m.flagSet(5) is True and m.flagSet(3) is False
r = m.made(True, 2**40, -0.0)
assert r == (1, 2**40, float(2**40), False, True, -0.0), r
assert [type(v) for v in r] == [int, int, float, bool, bool, float]
assert m.made(False, 0, float("nan"))[3] is True   # (bool(nan))
try:
    m.intOf("x")
except ValueError as e:
    tb = e.__traceback__
    while tb.tb_next:
        tb = tb.tb_next
    if m.__file__.endswith(".abi3t.so"):
        assert tb.tb_lineno == 76, tb.tb_lineno
else:
    raise AssertionError("no ValueError")
assert m.Pt(1).sum() == 8 and m.Pt(1, 2).sum() == 3 and m.Pt(y=3, x=4).sum() == 7
assert m.Pt3(1).sum() == 8 and m.Pt3(1).zOf() == 5 and m.made3(2) == 14
for args, kw in [((), {}), ((1, 2, 3), {}), ((1,), {"w": 2}), (("a",), {})]:
    try:
        m.Pt(*args, **kw)
    except TypeError:
        pass
    else:
        raise AssertionError((args, kw))
class Sub(m.Pt):
    def __init__(self, a, b, c):
        super().__init__(a + b, c)
s = Sub(1, 2, 3)
assert type(s) is Sub and s.sum() == 6
class Sub2(m.Pt):
    pass
assert Sub2(x=1).sum() == 8 and type(Sub2(1)) is Sub2
assert m.Bare().nOf() == 0 and m.Bare(1, k=2).nOf() == 0
assert m.Sized(3).nk() == 31 and m.Sized(3, k=4).nk() == 34
s2 = m.Sized2(3, 4)
assert s2.nk() == 34 and s2.mOf() == 107
for args, kw in [((), {}), ((1, 2, 3), {}), ((1,), {"w": 2}), (("a",), {})]:
    for cls in (m.Sized, m.Sized2):
        try:
            cls(*args, **kw)
        except TypeError:
            pass
        else:
            raise AssertionError((cls, args, kw))
class SubS(m.Sized2):
    def __init__(self, n, k):
        super().__init__(n, k)
        self.extra = 1
assert SubS(2, 3).mOf() == 105 and SubS(2, k=3).nk() == 23
import sys
assert "colorsys" not in sys.modules
assert m.colorsys() == 1.0 and "colorsys" in sys.modules and m.colorsys() == 1.0
assert m.joinedLists([1], [2, 3]) == ([1, 2, 3], 3, 4)
assert m.joinedTuplesDef((1,), (2,)) == (1, 2)
assert m.joinedBytes(b"ab", b"c") == (b"abc", 3)
assert m.joinedAny("a", "b") == "ab"
try:
    m.joinedAny(1, "b")
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert m.grown([1], b"a") == ([1, 1, 1], b"aa")
assert m.absOf(-4, -2.5) == (4, 2.5, 3)
assert m.setOf(10) == 4 and m.sortedOf([3, 1, 2]) == [1, 2, 3]
assert m.counted3([3, 1, 3]) == 2 and m.upperOf("ab") == "AB"
class L(list):
    def count(self, x):
        return 99
assert m.counted3o(lambda: [3]) == 1
try:   # (Cython refuses the subclass; nimext calls its own method)
    assert m.counted3o(lambda: L([3])) == 99
except TypeError:
    assert not m.__file__.endswith(".abi3t.so")
try:
    m.missing("x")
except AttributeError:
    pass
else:
    raise AssertionError("no AttributeError")
assert m.madeOf((1, 2, 2)) == ([1, 2, 2], (1, 2, 2), 2)
assert m.scaled(2) == 3.0 and m.scaled(2.0) == 3.0
assert m.splitOf("a b", None) == ["a", "b"] and m.splitOf("a,b", ",") == ["a", "b"]
assert m.startsHe("hello") and not m.startsHe("x")
for f, args in [(m.splitOf, (None, ",")), (m.startsHe, (None,))]:
    try:
        f(*args)
    except (AttributeError, TypeError):
        pass
    else:
        raise AssertionError(f)
nan = float("nan")
assert m.compared(nan, nan) == (False,) * 5
assert m.compared(1, 2) == (False, True, True, False, False)
assert m.compared(2**70, 2**70 + 1) == (False, True, True, False, False)
assert m.compared(-2**70, 3) == (False, True, True, False, False)
assert m.compared(2.5, 2.5) == (True, False, True, False, True)
assert m.compared(1, 1.5) == (False, True, True, False, False)
assert m.compared("a", "b") == (False, True, True, False, False)
class Never:
    def __eq__(self, other):
        return False
    __hash__ = object.__hash__
nv = Never()
assert m.sameEq(nv) is False and m.sameEq(nan) is False and m.sameEq(3)
assert m.hasLo("hello") and not m.hasLo("he")
def raises(exc, f, *args):
    try:
        f(*args)
    except exc as e:
        return e
    raise AssertionError((f, args))
raises(TypeError, m.hasLo, None)
assert "requires string as left operand" in str(raises(TypeError, m.hasAny, "abc", 1))
assert m.hasAny("abc", "b")
assert m.keyed({"k": 1}, "k") == 1 and m.keyedA({"a": 2}) == 2
assert raises(KeyError, m.keyed, {}, "x").args == ("x",)
assert raises(KeyError, m.keyed, {}, (1, 2)).args == ((1, 2),)
raises(TypeError, m.keyed, {}, [])
raises(TypeError, m.keyed, None, "x")
class Miss(dict):
    def __missing__(self, k):
        return k * 2
try:   # (Cython refuses the subclass)
    assert m.keyedOf(lambda: Miss()) == "zzzz"
except TypeError:
    assert not m.__file__.endswith(".abi3t.so")
assert m.modeOf() == 2 and m.modeOf("w") == 1 and m.modeOf("".join(["r"])) == 2
assert m.modeOf("x") == 0 and m.modeOf(1) == 0 and m.modeOf(None) == 0
assert m.compared("a", "ab") == (False, True, True, False, False)
assert m.compared("é", "é") == (True, False, True, False, True)
class S(str):
    def __eq__(self, o):
        return True
    __hash__ = str.__hash__
assert m.modeOf(S("q")) == 1
t = m.tile(3.0)
assert t.area() == 9.0 and m.areaOf(t) == 9.0 and m.Plane().area() == 0.0
class Tile2(m.Tile):
    def area(self):
        return 7.0
assert m.areaOf(Tile2()) == 7.0
x1, x2 = 1.0, 1
assert m.maxMin(2, 5) == (5, 2) and m.maxMin("b", "a") == ("b", "a")
mx, mn = m.maxMin(x1, x2)
assert mx is x1 and mn is x1   # (the first of two equal ones, as Python's)
raises(TypeError, m.maxMin, 1, "a")
assert m.strCut("hello", 1, 4) == "ell" and m.strCut("hello", -3, 99) == "llo"
assert m.strCut("hello", 4, 1) == "" and m.strCut("héllo", -4, -1) == "éll"
raises(TypeError, m.strCut, None, 0, 1)
assert m.bytesCut(b"hello", 1, 4) == b"ell" and m.bytesCut(b"hello", -2, 10) == b"lo"
assert m.strRest("hello") == "ello"
class Attrs:
    a = 1
    @property
    def bad(self):
        raise KeyError("bad")
assert m.attrOr(Attrs(), "a", 0) == 1 and m.attrOr(Attrs(), "zz", 7) == 7
assert m.attrOr(Attrs(), "zz", None) is None
raises(KeyError, m.attrOr, Attrs(), "bad", 0)
assert m.withDefaults(1) == (1, 2, None) and m.withDefaults(1, 5) == (1, 5, None)
assert m.withDefaults(1, 5, "c") == (1, 5, "c") and m.withDefaults(1, c=3) == (1, 2, 3)
raises(TypeError, m.withDefaults)
raises(TypeError, m.withDefaults, 1, 2, 3, 4)
assert m.charUpper("abc") == "A" and m.charFmt("xyz", True) == "xDz"
assert m.charFmt("éy", False) == "é.y" and m.charList("abc") == ["b"]
assert m.charIs("abc", "a") and not m.charIs("abc", 97)
assert m.charA("abc") and not m.charA("bc") and not m.charA("abd")
assert m.bitsOf([0, 2, 3, 4]) == [False, 1, True, 3, True, 3, False, 5]
assert m.convAdd(2, 3) == 5 and m.convHalf(3) == 1.5 and m.convDiv(100) == 16
raises(OverflowError, m.convAdd, 2**70, 1)
assert m.implicitAdd(1, 2**70) == 2**70 + 1
assert m.reversedOf([1, 2, 3]) == [3, 2, 1]
assert m.valuesSum({"a": 1, "b": 2}) == 3 and m.keysOf({"a": 1, "b": 2}) == ["a", "b"]
class D(dict):
    def values(self):
        return [10, 20]
    def keys(self):
        return ["z"]
try:   # (Cython refuses the subclass)
    assert m.valuesOfMade(lambda: D(a=1)) == 30
except TypeError:
    assert not m.__file__.endswith(".abi3t.so")
raises(RuntimeError, m.valuesGrow, {1: 1})
assert m.numberish(1) and m.numberish(1.5) and m.numberish(True) and not m.numberish("1")
class F(float): pass
assert m.numberish(F(1)) and m.listish([]) and m.listish({}) and not m.listish(())
class L(list): pass
assert m.listish(L())
assert m.starred(1) == (1, ()) and m.starred(1, 2, 3) == (1, (2, 3))
assert m.starred(1, 2, 3, 4, 5, 6) == (1, (2, 3, 4, 5, 6))
raises(TypeError, m.starred)
raises(TypeError, lambda: m.starred(1, x=2))
for a in (17, -17, 0, 2**70, -2**70, 7.5, True):
    for c in (5, -5, 1, -1):
        assert m.divModBy(a, c) == (a // c, a % c), (a, c)
raises(ZeroDivisionError, m.divModBy, 5, 0)
assert m.divModBy(-2**63, -1) == (2**63, 0)
class I(int):
    def __floordiv__(self, o): return "fd"
    def __mod__(self, o): return "md"
assert m.divModBy(I(5), 2) == ("fd", "md")
xs = [1, 2]
assert m.sharedLen(xs) == 5 and xs == [1, 2]
assert m.changedCopy(xs) is xs and xs == [5, 2, 6]
xs = [1, 2]
assert m.storedCopy(xs, m.ListBox()) is xs and xs == [1, 2, 7]
rows = [[1], [2]]
assert m.itemChanged(rows) is rows and rows == [9, [2]]
assert m.byteSum(bytes([200, 3, 1])) == 204 and m.byteSum(b"") == 0
assert m.byteObjs(bytes([200, 3])) == [-1, 3]
assert m.byteLen(b"abc") == 3
assert m.arrAt(1) == 200 and m.arrAt(-1) == 9 and m.arrAt(-4) == 0
for bad in (4, -5, 1 << 40):
    try:
        m.arrAt(bad)
    except IndexError as e:
        assert str(e) == "bytearray index out of range", e
    else:
        raise AssertionError(bad)
assert m.arrSet(2, 255) == bytearray([1, 0, 255])
assert m.arrSet(-3, 7) == bytearray([8, 0, 0])
try:
    m.arrSet(3, 1)
except IndexError:
    pass
else:
    raise AssertionError
assert m.highChar() == [True, False, 200, 201], m.highChar()
import os, pathlib, threading, weakref
assert m.fsPath("a/b") == "a/b" and m.fsPath(b"a") == b"a"
assert m.fsPath(pathlib.Path("p")) == "p"
assert m.fsEncode("\udcff") == os.fsencode("\udcff") and m.fsEncode(b"r") == b"r"
assert m.fsEncode(pathlib.Path("q")) == b"q"
for f in (m.fsPath, m.fsEncode):
    try:
        f(3)
    except TypeError as e:
        assert "os.PathLike" in str(e)
    else:
        raise AssertionError
assert m.threadId() == threading.get_ident()
class Held:
    pass
held, log = Held(), []
assert m.weakTo(held)() is held and m.weakTo(held) is weakref.ref(held)
r = m.weakCalling(held, log.append)
assert r() is held and r is not weakref.ref(held)
del held
assert log == [r]
assert m.zeros(3) == bytearray(3) and m.zeros(0) == bytearray()
assert m.zerosWide(2) == bytearray(2)
try:
    m.zeros(-1)
except ValueError as e:
    assert str(e) == "negative count"
else:
    raise AssertionError
assert m.viewOf(b"ab").tobytes() == b"ab"
assert m.sortedItems("cab") == ["a", "b", "c"] and m.sortedItems((2, 1)) == [1, 2]
assert m.rgbLike("bgr24") and not m.rgbLike("gray") and not m.rgbLike(1)
assert m.notRgb("gray") and not m.notRgb("rgb24")
assert m.Shelf().get(1) == "shelf" and m.Drawer().get(1) == "drawer"
assert m.sizeOf("a") == (1, 2, "x") and m.sizeOf("b") == (None, None, None)
assert m.noneTuple("b") is m.noneTuple("c")
class Keys:
    def __getitem__(self, k):
        return k
k1, k2 = m.wholeAnd(Keys(), 2), m.wholeAnd(Keys(), 3)
assert k1 == (slice(None, None), 2) and k2[1] == 3 and k1[0] is k2[0]
assert m.slices([0, 1, 2, 3, 4]) == [[0, 1, 2, 3, 4], [1, 2], [3, 4], [1, 2], [2, 3], [1, 2, 3], [2, 3], [1, 2, 3]]
s1, s2 = m.slices(Keys()), m.slices(Keys())
assert all(a is b for a, b in zip(s1, s2))
assert m.intsIn(300) and m.intsIn(1.0) and m.intsIn(True) and not m.intsIn("1")
assert not m.intsNotIn(-4) and m.intsNotIn(4)
assert m.cIntsIn(1) and not m.cIntsIn(2) and not m.cIntsIn(5)
assert m.normalized("  GRAY16LE ") == "gray16" and m.fields(" a,b ") == ["a", "b"]
print("fastpaths ok")
