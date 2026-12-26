"""Behaviour checks for the compiled `features` module (see features.nim)."""

import features as f

sq = f.newSquare(3.0)
assert sq.name == "square" and sq.sides == 4, (sq.name, sq.sides)
assert sq.area() == 9.0
assert f.shapeArea(sq) == 9.0                 # cpdef override dispatch
assert f.newSquare(2.0, "sq2").name == "sq2"
try:
    sq.sides = 5
    raise SystemExit("readonly attribute was writable")
except AttributeError:
    pass

assert f.sumTo(100) == 5050
assert f.countdownList(3) == [3, 2, 1]
assert f.bits(6, 3) == (6 & 3) | ((6 ^ 3) << 1)
assert f.logic(True, True) is False and f.logic(True, False) is True
assert [f.classify(n) for n in (0, 2, 7, 42)] == ["zero", "small", "medium", "large"]
assert f.colorValue(0) == 0 and f.colorValue(5) == 50 and f.colorValue(6) == 60
assert f.pointDist(0, 0, 3, 4) == 5.0
assert f.firstPositive([-1, 0, 7, 9]) == 7 and f.firstPositive([-1]) is None
assert f.pointerWork() == 42
assert f.strings("nim") == "hello, nim! (11)"
assert f.slices([0, 1, 2, 3, 4]) == [4, [1, 2], [1], [1, 2, 3, 4]]
assert f.safeDiv(7, 2) == 3 and f.safeDiv(1, 0) == -1
assert f.mapping() == {"a": 10, "b": 20}
assert f.shadow(True) == 3 and f.shadow(False) == 5
assert f.shadowNamed() == 3
assert f.zeroed(3) == 0
assert f.whileLoop(4) == 4
assert [f.ternary(x) for x in (5, -5, 0)] == ["pos", "neg", "zero"]
print("features: all checks passed")

assert f.minusMax() == -32767
marker = f.Marker(1.0, 2.0, "m")
assert f.Marker.__module__ == "features"   # (its own, in a bundle too)
assert f.callBump(10**30, True, marker) == 10**30 + 1
assert f.callBump(5, False, marker) == 5

def documented(): pass
assert f.setDoc(documented, "hello") == "hello"
assert f.lookups(bool, documented) == (bool, int, object)
assert documented.__doc__ == "hello"
assert f.Widget().dirtied()
assert not f.Gadget().dirtied()
assert f.shadows(10, True) == 24
assert f.shadows(10, False) == 13
assert f.dirtyCount([f.Widget(), f.Gadget(), f.Widget()]) == 2
assert f.shelfCount([f.Widget(), f.Gadget()]) == 1
assert f.evens(7) == 12
assert f.swapped(1, 5) == (5, 3)
e = f.Tagged("x")
assert str(e) == "tagged: x" and e.tag == "x" and isinstance(e, ValueError)
assert f.Echo().spam == "spam!"
assert f.firstNegative([3, -2, -5]) == -2
try:
    f.firstNegative([1])
    assert False
except ValueError:
    pass
g = f.Guard()
assert f.guarded(g) == 1 and g.depth == 0
with g as inside:
    assert inside is g and g.depth == 1
assert g.depth == 0
k = f.knobOf(3)
assert int(k) == 3
k.level = 7
assert int(k) == 7 and f.Knob[int] is int
try:
    del f.newGauge().level   # (a property of no deleter: Python's error)
except AttributeError as e:
    assert "property 'level' of 'Gauge' object has no deleter" in str(e), str(e)
else:
    raise AssertionError
assert f.halves(8, 7, [1, 2, 3]) == (4, -1, 3)
assert f.ratios(1, 2) == 0.5
assert f.ratios(1, 0) == float("inf") and f.ratios(-1, 0) == float("-inf")
assert f.ratios(0, 0) != f.ratios(0, 0)
assert f.isGadget(f.Gadget()) and not f.isGadget(f.Widget())
assert f.isSequence([1]) and f.isSequence((1,)) and not f.isSequence(1)
assert f.spanned(1, 2, 3) == 9.0
assert f.hasTick(True) and not f.hasTick(False)
assert f.tierName() == "high"
assert f.rigged(1) == 4
import gc
kept = f.keeperCycle()
gc.collect()
assert kept == [], kept   # `=destroy` could still reach `items`
assert f.lastOf([1, 2, 3]) == 3 and f.lastTwo([1, 2, 3]) == [2, 3]
assert f.fromEnd(2) == 40 + 30
slots = [f.slotOf(n) for n in (5, 6, 7)]
assert f.slotSum(slots) == 0 * 5 + 1 * 6 + 2 * 7
assert f.rackSum(f.rackOf(slots)) == 2 * (6 + 14)
assert f.charIndexes("abc", (9, 9)) == 3 + 1
assert f.dictPairs({"ab": 2, "c": 3}) == 4 + 3
assert f.arraySum(1) == (0 + 2 + 6) + (1 + 2 + 3)
assert f.invertedPairs({"a": 1}) == {1: "a"} and f.afterFirst((7, 8, 9)) == [8, 9]
assert f.rackProducts(f.rackOf(slots)) == [0, 6, 14] and f.slotNs(slots) == [5, 6, 7]
assert f.dictKeys({"a": 1}) == ["a"]
assert f.kwargLengths(ab=1, c=234) == 21 + 13
assert f.tagKind(int.from_bytes(b"avc1", "little")) == 1
assert f.tagKind(int.from_bytes(b"hvc1", "little")) == 2 and f.tagKind(0) == 0
src, rows = [0], [[5]]
assert f.copiedList(src, rows) == [0, 1, 2] and src == [0, 1, 2] and rows == [[5, 3, 4]]
assert f.sameList(src) is src
assert f.copiedBytes(bytearray(b"x")) == bytearray(b"x")
src = [1]
shelf = f.shelved(src)
assert src == [1, 0] and shelf.held() == [9, 0]
assert shelf.held() is shelf.held() and shelf.heldCopy() is shelf.held()
shelf.hold(src)
assert src == [1, 0, 0] and shelf.held() is src
assert list(f.Countdown(3)) == [3, 2, 1]
assert f.Countdown(4)(2) == 8 and f.Countdown(7) // 2 == 3
assert format(f.Countdown(1), "x") == "countdown:x"
assert f.countdownName() == "Countdown"

# doctest finds the examples of a static method (which knows its module)
# itself, and of a property in the module's `__test__`, each once
import doctest
fresh = f.Dial.__dict__["fresh"]
assert type(fresh) is staticmethod and fresh.__func__.__module__ == "features"
assert sorted(k.split(" (line ")[0] for k in f.__test__) == ["Dial.turned.__get__"]
r = doctest.testmod(f)
assert r.failed == 0 and r.attempted == 2, r

class Knurled(f.Dial):
    pass

assert f.Dial.kind() == "Dial" and Knurled.kind() == "Knurled"

assert f.built(3, "a") == "<aaa|>" and f.built(0, "a") == "<>"
assert f.counted("ab") == "abab4"
try:
    f.builtThenRaised(3)
    raise AssertionError("no error")
except ValueError as e:
    assert str(e) == "xxx"
assert f.builtThenRaised(2) == "xx"

assert f.charsOf("banana e") == ["b", "a", "n", "a", "n", "a", " ", "e", 4]
assert f.charsOf("") == [0]
assert f.swappedPair(1, 2) == (2, 1)
assert f.grown(3) == 8.0
assert f.doubledTo(4) == [0, 2, 4, 6]


class Defaulting(dict):
    def __missing__(self, k):
        return k * 2


assert f.lookedUp({1: "a"}, 1) == "a"
# (a dict's subclass is no dict to Cython, nor to the C backend)
try:
    f.lookedUp(Defaulting(), 21)
except TypeError as e:
    assert "expected dict, got Defaulting" in str(e), e
else:
    raise AssertionError("a dict's subclass taken")
for d, k, exc in [({}, (1, 2), KeyError), ({}, [], TypeError), (None, 1, TypeError)]:
    try:
        f.lookedUp(d, k)
    except exc as e:
        assert exc is not KeyError or e.args == ((1, 2),), e.args
    else:
        raise AssertionError((d, k))
assert f.itemAt([1, 2, 3], -1) == 3
try:
    f.itemAt([1], 5)
except IndexError:
    pass
else:
    raise AssertionError


class Overriding(f.Square):
    def area(self):
        return 99.0


assert f.shapeArea(Overriding()) == 99.0   # a Python subclass's override


assert f.itemPairs({1: "a", 2: "b"}, None) == [(1, "a"), (2, "b")]
assert f.itemPairs({1: "a", 2: "b", 3: "c"}, 2) == [(1, "a")]
assert f.itemPairs({}, None) == []
try:
    f.growWhileWalking({1: 2})
except RuntimeError as e:
    assert "changed size" in str(e), e
else:
    raise AssertionError


class Reversed(dict):
    def items(self):
        return reversed(list(super().items()))


# (a subclass of a builtin is refused, as Cython refuses one)
def refused(fn, *args):
    try:
        fn(*args)
    except TypeError as e:
        assert "has incorrect type" in str(e), e
    else:
        raise AssertionError("a builtin's subclass taken")


refused(f.itemPairs, Reversed({1: "a", 2: "b"}), None)


assert f.digitsOf(0, 0, 0, 0) == "0,0,0,0"
assert f.digitsOf(-9223372036854775808, 18446744073709551615, -128, 4294967295) == \
    "-9223372036854775808,18446744073709551615,-128,4294967295"
assert f.digitsOf(9223372036854775807, 10, 127, 7) == "9223372036854775807,10,127,7"
assert f.lenOfJoined("ab", "çd€") == 5
try:
    f.lenOfJoined("ab", None)
except TypeError:
    pass
else:
    raise AssertionError


big = 2 ** 70
for o, c in [(5, 3), (3, 5), (-4, -4), (2 ** 62, 1), (-(2 ** 62), -1), (big, 1),
             (2 ** 63 - 1, -(2 ** 63)), (-(2 ** 63), 2 ** 63 - 1), (1.5, 2), (True, 1)]:
    assert f.plusMinus(o, c) == (o + c, o - c, c - o, o < c, c < o, o == c, c >= o), (o, c)
try:
    f.plusMinus("x", 1)
except TypeError:
    pass
else:
    raise AssertionError


class Shouty(str):
    def startswith(self, x):
        return "shout"

    def split(self, sep=None):
        return ["shout"]


assert f.strCalls("a,b,a", "a") == (True, False, 0, 4, 2, "-,b,-", "aab", ["a,b,a"], ["", ",b,", ""])
assert f.strCalls("", ",") == (False, False, -1, -1, 0, "", "a,b", [], [""])
refused(f.strCalls, Shouty("ab"), "a")
for bad in [(None, "a"), ("a", None)]:
    try:
        f.strCalls(*bad)
    except (AttributeError, TypeError):
        pass
    else:
        raise AssertionError(bad)
assert f.dictGets({1: 2}, 1) == (2, 2)
assert f.dictGets({1: 2}, 3) == (None, 7)
try:
    f.dictGets({}, [])
except TypeError:
    pass
else:
    raise AssertionError
assert f.mixedSeqs("o", 4) == (("o", 4, "o"), [4, "o", 5])


import io

buf = io.StringIO()
f.say(5, buf)
assert buf.getvalue() == "say 5\n", buf.getvalue()


def unbound(fn, *args):
    try:
        fn(*args)
    except UnboundLocalError:
        return True
    return False


assert f.unboundAfterDel(False) == 1 and unbound(f.unboundAfterDel, True)
assert f.delInLoop(1) == [0] and unbound(f.delInLoop, 2)
assert f.delInWhile(1) == 5 and unbound(f.delInWhile, 2)
assert f.reboundAfterIf(True) == 2
try:
    f.reboundAfterIf(False)
except ValueError:
    pass
else:
    raise AssertionError
assert f.delInTry(False) == 3 and unbound(f.delInTry, True)


class Indexed(list):
    def index(self, x):
        return "own"


assert f.indexOf([3, 4, 5], 5) == 2
refused(f.indexOf, Indexed([1]), 1)
try:
    f.indexOf([1], 9)
except ValueError:
    pass
else:
    raise AssertionError
try:
    f.noSuchMethod([1])
except AttributeError as e:
    assert "frobnicate" in str(e), e
else:
    raise AssertionError


assert bytes(f.viewOf(b"abc")) == b"abc"


assert f.viewLen(b"abcd") == 4
try:
    f.viewLen(b"a")
except ValueError as e:
    assert str(e) == "too short: 1", e
else:
    raise AssertionError
assert list(f.Walker().walk(f.Stepper(), f.Stepper())) == [1, 1]


assert f.namedLike("abc") is True
assert f.namedLike("x") is False
assert f.namedLike(b"abc") is False   # (a C string is a str)


assert f.truncated(-7, 2) == (-3, -1)
assert f.truncated(7, -2) == (-3, 1)
assert f.truncated(-7, -2) == (3, -1)
assert f.truncated64(-(2**40) - 1, 2**20) == (-(2**20), -1)


assert f.divOfObjects(f.newCell(40), (9,)) == (2, 2, 6, 6)


class Loud(float):
    def __radd__(self, other):
        return 100.0

    def __rsub__(self, other):
        return other - float(self)


assert f.floatPlusObjects([1.0, 2, 4.0]) == 0.5 + 0.5 + 1 + 2.0
assert f.floatPlusObjects([Loud(3.0)]) == 100.0 - 1.5
try:
    f.floatPlusObjects(["x"])
except TypeError:
    pass
else:
    raise AssertionError


assert f.squaresTo(4) == [0, 1, 4, 9]
assert f.pairsTo(3) == [(0, 1), (0, 2), (1, 2)]
assert f.withLengths(["a", "b", "c"]) == [0, 1, 2]
assert f.untilBad(["5", "2", "x", "1"]) == ["5", "2"]
assert f.fromArray() == [1, 2, 3]
assert f.modsOf([-7, 7]) == [2, 1]
assert f.longLengths(["a", "bb", "ccc", "dd"]) == {2, 3}
assert f.joinedUpper(["a", "b"]) == "A-B"
assert f.tupleAndLen(["a", "b"]) == (("a", "b"), 2)
assert f.toggled({2, 3}) == {1, 3}
assert f.shortOnes(["ab", "abc", "x"]) == {"ab", "x"}
assert f.maybeSquares(-1) is None
assert f.maybeSquares(3) == [0, 1, 4]
assert f.newRoster(["a", "b"]).upperNames() == ("A", "B")
assert f.found(["a", "b", "c"], {"a": 1, "c": 3}) == [1, 3]
assert f.squaresOfFive == [0, 1, 4, 9, 16]


class LoudGreeter(f.Greeter):
    def greeting(self):
        return "HEY"


g = LoudGreeter()
assert g.greeting() == "HEY"
assert g.greetTwice() == "hello, hello", g.greetTwice()
assert f.newGreeter("bo").greeting() == "hello"


class FixedGauge(f.Gauge):
    @property
    def level(self):
        return 100


gg = FixedGauge()
assert gg.level == 100
assert f.bumped(gg) == 5, f.bumped(gg)
assert f.bumped(f.newGauge()) == 5

sz = f.sizedRaw(7)
assert type(sz) is f.Sized
assert f.sizedSize(sz) == 7 and not f.sizedInited(sz)
assert f.sizedInited(f.Sized(3)) and f.sizedSize(f.Sized(3)) == 3

assert f.base3Seen(f.Sub3(4)) == (1, [])
assert f.base3Seen(f.Sub3(4, name="x")) == (1, ["name"])
assert f.base3Seen(f.Sub3()) == (0, [])
assert f.quiet3Made(f.QuietSub3(2)) and f.quiet3Made(f.QuietSub3())

o = f.Outer4()
assert f.innerCount(o) == -1
f.setInner4(o, f.newInner4(7))
assert f.innerCount(o) == -1
f.setInner4(o, f.newInner4(7, "x"))
assert f.innerCount(o) == 7

assert f.strOr("") == "empty" and f.strOr("a") == "a"
assert not f.listTrue([]) and f.listTrue([0])
assert not f.tupleTrue(()) and f.tupleTrue((0,))
assert not f.dictTrue({}) and f.dictTrue({0: 0})
assert f.namesOr() == (b"none", "", "abc", "b", "a"), f.namesOr()

import sys
_o1, _o2 = object(), object()
_r1, _r2 = sys.getrefcount(_o1), sys.getrefcount(_o2)
for _ in range(100):
    assert f.pairSwap([_o1, _o2]) == (_o2, _o1)
    assert f.firstTwice((_o1, _o2)) is _o1
assert (sys.getrefcount(_o1), sys.getrefcount(_o2)) == (_r1, _r2)

# `getCurrentExceptionMsg()`
assert f.caughtMsg(0) == "caught zero" and f.caughtMsg(1) == "caught one"
assert f.caughtMsg(2) == "none"
assert f.nestedMsg() == "inner/outer", f.nestedMsg()
try:
    raise KeyError("held")
except KeyError:
    # (the caller's handled exception is not this proc's own to lose)
    assert f.caughtMsg(0) == "caught zero"
assert f.traced() == "No stack traceback available\n", f.traced()
