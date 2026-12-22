import threading, time
import idioms

b = idioms.Box()
assert idioms.ident(b) == id(b)
assert [idioms.locked(b) for _ in range(4)] == [1, 2, 3, -1]
assert type(idioms.sentinel()) is object
assert idioms.numeric(1) and idioms.numeric(2.5) and not idioms.numeric("x")
assert idioms.asBox(b) == 4 and idioms.asBox(3) == -1
assert not idioms.hasRaw(b)
assert idioms.labelOr(b) == "none" and idioms.labelOr(idioms.Box("x")) == "x"
assert idioms.cLength(b"abc") == 3 and idioms.cLength(bytearray(b"ab")) == 2
assert idioms.cLength("abc") == 3 and idioms.cLength("hé") == 3   # (a str's UTF-8)
try:
    idioms.cLength(5)
except TypeError:
    pass
else:
    raise AssertionError("no TypeError")
assert idioms.utf8Size("héllo") == 6
print("idioms: all checks passed")
assert idioms.magic() == b"cuda"
assert idioms.stored(b) == 8
assert idioms.firstSet(0, 3) == 3 and idioms.firstSet(2, 3) == 2
assert idioms.firstTrue("", "y") == "y" and idioms.firstTrue("x", "y") == "x"
assert idioms.limit() == 2**31 - 1
assert idioms.warm(0) and idioms.warm(1) and not idioms.warm(2)
assert idioms.masked(7, 2) == 5
print("idioms: more checks passed")
f = idioms.Flagged()
idioms.mark(f, 0); idioms.mark(f, 2); idioms.unmark(f, 0)
assert not idioms.marked(f, 0) and not idioms.marked(f, 1) and idioms.marked(f, 2)
assert idioms.split("a:b:c") == ("b:c", "a")
assert idioms.swapped([1, 2]) == (2, 1)
for wrong in ([1], [1, 2, 3], 5):
    try:
        idioms.swapped(wrong)
    except (ValueError, TypeError):
        pass
    else:
        raise AssertionError("unpacked")
assert idioms.tailOf([1, 2, 3]) == [2, 3] and idioms.headOf("abcd") == "ab"
assert idioms.lastOf((1, 2, 3)) == 3
l = [1, 2]; idioms.setFirst(l, 9); assert l == [9, 2]
assert idioms.isSlice(slice(1)) and not idioms.isSlice(3)
assert idioms.isOf(3, int) and not idioms.isOf("x", int)
assert idioms.nameOf() == b"abc"
assert idioms.listed() == [[0, 5]]
assert idioms.joined("ab", "cd") == "abcd"
assert idioms.warnClass() == [DeprecationWarning]
assert idioms.smaller(3, 7) == 3
e = idioms.bad()
assert isinstance(e, ValueError) and isinstance(e, idioms.BaseErr)
assert idioms.BaseErr.__module__ == "idioms"   # (its own, in a bundle too)
print("idioms: set, unpacking and index checks passed")
p = idioms.point()
assert (p.x, p.y) == (1, 2)
try:
    p.x = 5
except Exception:
    pass
else:
    raise AssertionError("not frozen")
assert idioms.callHeld(idioms.Holder(lambda v: v * 3), 4) == 12
assert idioms.gathered() == (1, {"b": 2, "c": 3})
assert idioms.total(b"\x01\x02\x03") == 6
buf = bytearray(b"abcd")
idioms.fill(buf, 33)
assert buf == bytearray(b"yzc!"), buf
assert idioms.flatten([("p", (1, 2)), ("q", (3, 4))]) == ["p", 3, "q", 7]
assert list(idioms.counting(3)) == [0, 1, 2]
class Keyed:
    def __getitem__(self, k):
        return k
assert idioms.corner(Keyed()) == (0, 2, slice(1, None))
assert idioms.checked(3) == 3
try:
    idioms.checked(0)
except AssertionError as e:
    assert str(e) == "n must be positive", str(e)
else:
    raise AssertionError("no AssertionError")
assert idioms.stepped(b"AB") == 66
assert idioms.applied(21) == 42
assert idioms.nulAt(b"ab\x00c") == 2
assert idioms.castLen(b"abc") == 3
assert idioms.scaled(1.5, 3) == 4
import doctest
_names = sorted(t.name.split(".", 1)[1] for t in doctest.DocTestFinder().find(idioms) if t.examples)
assert "Tag.named" in _names and "doubled" in _names, _names
assert any(k.startswith("Tag.shout.__get__ (line ") for k in idioms.__test__), list(idioms.__test__)
assert not any(k.startswith("doubled (line ") for k in idioms.__test__), list(idioms.__test__)
_res = doctest.testmod(idioms, extraglobs={"Tag": idioms.Tag})
assert _res.failed == 0 and _res.attempted == 3, _res
assert idioms.tagNames(["a", "b"]) == "ab" and idioms.noTags() == ()
assert idioms.sameWidth(64, 64) and not idioms.sameWidth(64, 32) and not idioms.sameWidth(1, True + 1)
assert idioms.isFalse(False) and not idioms.isFalse(0) and not idioms.isFalse(None)
assert idioms.ownAbs(-2) == 2 and idioms.plainAbs(-3) == 3
import operator, builtins
_real_abs = operator.abs
operator.abs = lambda x: "operator's"
try:
    assert idioms.ownAbs(-2) == "operator's" and idioms.plainAbs(-3) == 3
finally:
    operator.abs = _real_abs
# (Nim's `char` is 0 .. 255, where C's may be signed)
assert idioms.charsAt(b"a\xe9", 0) == "97,233" and idioms.charsAt(b"ab", 1) == "98,0"
assert idioms.cutAt(b"abcd", 2) == b"ab"
assert idioms.itemsAt([1, 2, 3], slice(1, None)) == [2, 3] and idioms.itemsAt([1, 2], -1) == 2
assert idioms.sizeArg(lambda size: size, True, 4) == 4
assert idioms.sizeArg(lambda size: size, False, 4) is None
assert idioms.evens(-1) is None and idioms.evens(2) == [0, 2]
assert idioms.numberName(1) == "one" and idioms.numberName(2) is None
import types
ns = types.SimpleNamespace(name=1, other=2)
assert idioms.dropped({"a": 1, "b": 2}, "a", ns) == {"b": 2} and vars(ns) == {"other": 2}
assert idioms.droppedFirst([1, 2, 3, 4]) == [2, 3]
assert idioms.escaped() == b"a\x00\nA"
assert idioms.zeros(3) == [0, 0, 0]
assert idioms.negatedFirst((1, 2, 3)) == (-1, 2, 3)
assert idioms.nones(2) == [None, None] and idioms.nones(1) == [None]
assert idioms.picked([1, 2], "x") == [1, 2] and idioms.picked(3, "x") == [3]
assert idioms.Keeper().kept() == [1]
assert idioms.shadeAt(1) == "light" and idioms.shadeIndex("dark") == 0
assert idioms.lowBit(3) and not idioms.lowBit(2)
import types
assert idioms.typeNamed(types.SimpleNamespace(uint8="u8")) == "u8"
assert idioms.domName() == "xml.dom"
assert idioms.otherLabel(types.SimpleNamespace(label=7)) == 7
assert idioms.integral(3) and not idioms.integral(3.5)
import decimal
assert idioms.decimalSign(decimal.Decimal("0.5")) == 1
assert idioms.decimalSign(decimal.Decimal("-2")) == -1 and idioms.decimalSign(1) == 0
assert idioms.Shade.__args__ == ("dark", "light")
assert idioms.sameTag(idioms.Tag("a"), idioms.Tag("a"))
assert not idioms.sameTag(idioms.Tag("a"), idioms.Tag("b"))
assert [idioms.rank(i) for i in range(3)] == [1, 3, 3]
flag = bytearray(1)

def setLater():
    time.sleep(0.02)   # (waitedFree running by then)
    flag[0] = 1

setter = threading.Thread(target=setLater)
setter.start()
assert idioms.waitedFree(flag, 10**9), "the GIL kept in releaseGil"
setter.join()
assert idioms.gilTaken(3) == [6, 7]
assert [idioms.gilLeft(i) for i in (1, -1, 7)] == [11, -1, -1]
try:
    idioms.gilLeft(5)
except ValueError as e:
    assert str(e) == "five"
else:
    raise AssertionError("gilLeft(5)")
assert idioms.gilLeft(2) == 12
assert idioms.gilCalledBack(4) == 6
assert idioms.gilRaised(3) == 6
for _ in range(3):
    try:
        idioms.gilRaised(-1)
    except ValueError as e:
        assert str(e) == "negative"
    else:
        raise AssertionError("gilRaised(-1)")
assert len(idioms.Counted(4)) == 5
assert idioms.sortedThree(3, -1, 2) == (-1, 2, 3, True)
assert idioms.nestedOver() == [7, 34]
assert idioms.earlyOut() == 1
assert idioms.unsetMood() == 1
print("idioms: decorators, views and loops passed")
assert (idioms.whence(0), idioms.whence(1), idioms.whence(2)) == (0, 1, 2)

# `assert` is Python's, which `-O` turns off; `doAssert` is always on
import subprocess, sys
def failure(f, *args):
    try: f(*args)
    except AssertionError as e: return e.args
    return None
assert failure(idioms.checked, 0) == ("n must be positive",)
assert failure(idioms.firm, 0) == ("n must be positive",)
assert failure(idioms.firm, 200) == ()
assert idioms.firm(5) == 5
optimized = subprocess.run([sys.executable, "-O", "-c",
    "import idioms\n"
    "assert idioms.checked(0) == 0\n"
    "try: idioms.firm(0)\n"
    "except AssertionError: print('ok')\n"],
    capture_output=True, text=True)
assert optimized.stdout.strip() == "ok", (optimized.stdout, optimized.stderr)

# An imported function's object: new or borrowed, NULL an error
assert idioms.fsEncoded("abc") == b"abc"
import os
def fs(f, x):
    # (a lone surrogate: an error, NULL, where the file system's encoding
    # cannot take it; Windows's can)
    try: return f(x)
    except UnicodeEncodeError: return "raised"
assert fs(idioms.fsEncoded, "\ud800") == fs(os.fsencode, "\ud800")
for f, x in ((idioms.firstItem, ("q" * 50 + "1",)), (idioms.fsEncoded, "q" * 50 + "2")):
    held = x[0] if isinstance(x, tuple) else x
    before = sys.getrefcount(held)
    for _ in range(2000): f(x)
    assert sys.getrefcount(held) == before, (f, sys.getrefcount(held) - before)
try:
    idioms.firstItem(())
    raise AssertionError("no IndexError")
except IndexError:
    pass

# Python's `//`, `%`, `chr` and `ord`, as the translator writes them
assert (idioms.objDiv(3), idioms.objDiv(-3), idioms.objMod(-3)) == (3, -4, -2)
assert idioms.objDiv(4.0) == 2.0
try:
    idioms.objDiv(0)
    raise AssertionError("no ZeroDivisionError")
except ZeroDivisionError:
    pass
assert idioms.addChr("x", 200) == "x\xc8"
assert idioms.ordAt("h\u20acllo", 1) == 0x20ac
assert idioms.pairsSwapped([(1, 2), (3, 4)]) == [[2, 1], [4, 3]]
assert failure(idioms.present, None) == ("missing None",)
idioms.setTicks(5)
assert idioms.ticked() == 7 and idioms.ticks == 7
assert idioms.withEmpty(3) == (3, ())
_g = idioms.guarded(3)
assert (_g.n, _g.o, _g.s) == (3, None, ""), (_g.n, _g.o, _g.s)
_g = idioms.guardedSub()
assert type(_g) is idioms.GuardedSub and (_g.n, _g.m, _g.o) == (0, 1, None)
for _f in (lambda: idioms.Guarded(), lambda: idioms.GuardedSub(5)):
    try:
        _f()
        raise AssertionError("made")
    except RuntimeError as _e:
        assert str(_e) == "cannot make a Guarded", _e
assert idioms.structCasts(4, 9) == (4, 9)

import sys

i = int("-123456789012")   # (made here: no constant, which may be immortal)
before = sys.getrefcount(i)
for _ in range(5):
    assert idioms.wrapIndex(i, 10) == i + 10
    assert idioms.wrapIndex("s", 10) == "s"
    assert idioms.keptIndex(i) and not idioms.keptIndex(-i)
assert sys.getrefcount(i) == before, (sys.getrefcount(i), before)
print("idioms: copies of parameters passed")
