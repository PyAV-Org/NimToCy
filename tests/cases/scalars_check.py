import sys

import scalars as s

assert s.sumSquares(4) == 0 + 1 + 4 + 9
assert s.sumSquares(0) == 0
assert s.clampByte(-5) == 0 and s.clampByte(300) == 255
assert s.clampByte(7) == 7
assert s.mean(1.0, 2.0) == 1.5 and s.mean(1, 2) == 1.5
assert s.both(True, False) is False and s.both(1, 1) is True
assert s.counted(True, True) == 2 and s.counted(False, True) == 1
assert s.scaled(5) == 15 and s.scaled(5, 2) == 10
assert s.scaled(x=5, k=4) == 20 and s.scaled(5, k=1) == 5
assert s.nothing(1) is None
for bad, exc in [(lambda: s.clampByte(2**40), OverflowError),
                 (lambda: s.sumSquares("x"), TypeError),
                 (lambda: s.scaled(), TypeError),
                 (lambda: s.scaled(1, 2, 3), TypeError),
                 (lambda: s.scaled(1, j=2), TypeError)]:
    try:
        bad()
    except exc:
        pass
    else:
        raise AssertionError(bad)
assert s.widened(-7, 200, 4000000000, -3) == (4000000193, -3.5, -3.0, 196.5)
assert s.widened(2147483647, 255, 0, 32767) == (2147483902, 1073741823.5, 32767.0, 1073741823.5 + 255)
assert s.timeOf(90000, 1, 90000) == 1.0 and s.timeOf(-7, 1, 2) == -3.5
assert s.timeOf(2**53 + 1, 3, 7) == float(2**53 + 1) * 3 / 7
try:
    s.timeOf(1, 1, 0)
except ZeroDivisionError:
    pass
else:
    raise AssertionError("no ZeroDivisionError")
assert s.floatMix(1, 0.5, 2**60) == 1.0 + 0.5 - 2**60
assert type(s.floatMix(1, 0.5, 2)) is float
assert s.addI8(100, 100) == -56
assert s.mulU8(200, 3) == 88
assert s.wideU16(65535, 65535) == 1
assert s.notU8(1) == 254
assert s.negI8(-128) == -128
assert s.shlI16(255) == -256
assert s.bigShift(40) == 2**40 and s.bigShift64(40) == 2**40
assert s.allOnes() == 2**64 - 1
assert s.intLimits() == (2**63 - 1, -2**63)
assert s.fmodOf(-7.5, 2) == -1.5 and s.fmodOf(7.5, -2) == 1.5
assert s.zeroes() == [(0, 0.0, 0, 0, 0), (1, 0.0, 0, 1, 0), (2, 0.0, 0, 2, 0),
                     (3, 0.0)]
assert s.emptyStarts(False) == (None, "!", [1], [2])
assert s.emptyStarts(True) == ("set", "set!", [1], [2])
assert s.isBigEndian() == (sys.byteorder == "big")
import math
assert s.divided(1.0, 0.0, -1, 0) == (math.inf, -math.inf, math.inf)
assert all(math.isnan(v) for v in s.divided(0.0, 0.0, 0, 0))
assert s.divided(3.0, 2.0, 7, 2) == (1.5, 3.5, 1.5)
r = s.mathed(2.0, 2.0)
assert abs(r[0] - (math.sqrt(2) + math.log(2) + 4)) < 1e-12
assert abs(r[1] - (math.atan2(2, 1) + math.hypot(2, 2))) < 1e-12
assert abs(r[2] - math.sqrt(2) * math.sin(2)) < 1e-6
assert r[3] == -2.0 + 2.0 and abs(r[4] - 2.0) < 1e-6
assert s.rounded(2.5) == (3.0, 2.5) and s.rounded(-2.5) == (-3.0, -2.5)
assert s.rounded(2.675) == (3.0, 2.68) and s.rounded(0.5)[0] == 1.0
assert s.chars(65, 66) == (65, True, "ABBzB")
assert s.chars(200, 66) == (200, False, "\udcc8B\udcc9zB")
assert s.chars(200, 66)[2].encode("utf-8", "surrogateescape") == b"\xc8B\xc9zB"
g = s.glyph(200)
assert g.c == 200
g.c = 255
assert g.c == 255 and s.charOrd(g.c) == 255 and s.charOrd() == 250
for bad in (-1, 256):
    try:
        s.charOrd(bad)
        raise AssertionError(bad)
    except OverflowError:
        pass
assert s.charSeq() == [97, 200] and s.highChar(200) and not s.highChar(65)
print("scalars: all checks passed")
