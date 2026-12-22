## `std/math`, compiled from its Nim: what each proc gives is what native
## Nim gives (see nimmath_check.py).

import std/math

proc basics*(x: float, n: int): seq[string] {.def.} =
  result.add $sin(x) & " " & $cos(x) & " " & $tan(x) & " " & $arcsin(0.5) & " " & $arccos(0.5) & " " & $arctan(x) & " " & $arctan2(x, 2.0)
  result.add $sinh(x) & " " & $cosh(x) & " " & $tanh(x) & " " & $arcsinh(x) & " " & $arccosh(x + 1) & " " & $arctanh(0.5)
  result.add $cot(x) & " " & $sec(x) & " " & $csc(x) & " " & $coth(x) & " " & $sech(x) & " " & $csch(x)
  result.add $arccot(x) & " " & $arcsec(x + 1) & " " & $arccsc(x + 1) & " " & $arccoth(x + 1) & " " & $arcsech(0.5) & " " & $arccsch(x)
  result.add $exp(x) & " " & $ln(x) & " " & $log10(x) & " " & $log2(x) & " " & $log(x, 3.0) & " " & $sqrt(x) & " " & $cbrt(x) & " " & $pow(x, 2.5) & " " & $hypot(x, 2.0)
  result.add $floor(x) & " " & $ceil(x) & " " & $trunc(-x) & " " & $round(x) & " " & $round(-x) & " " & $round(x, 1) & " " & $round(2.5) & " " & $round(-2.5)
  result.add $(x mod 1.0) & " " & $(-x mod 1.0) & " " & $splitDecimal(x) & " " & $splitDecimal(-x) & " " & $frexp(x) & " " & $copySign(x, -1.0)
  result.add $erf(x) & " " & $erfc(x) & " " & $gamma(x) & " " & $lgamma(x) & " " & $fac(5) & " " & $binom(6, 2)
  result.add $classify(x) & " " & $classify(0.0) & " " & $classify(Inf) & " " & $classify(NaN) & " " & $isNaN(NaN) & " " & $isNaN(x) & " " & $signbit(-x) & " " & $signbit(x)
  result.add $sgn(n) & " " & $sgn(-n) & " " & $sgn(0) & " " & $sgn(x) & " " & $sgn(-x) & " " & $almostEqual(x, x + 1e-17) & " " & $almostEqual(x, x + 1.0)
  result.add $gcd(n, 18) & " " & $lcm(n, 18) & " " & $gcd(@[n, 18, 30]) & " " & $lcm(@[n, 4]) & " " & $(n ^ 3) & " " & $(x ^ 2) & " " & $(2 ^ n)
  result.add $floorDiv(-n, 5) & " " & $floorMod(-n, 5) & " " & $euclDiv(-n, 5) & " " & $euclMod(-n, 5) & " " & $ceilDiv(n, 5) & " " & $floorMod(-x, 1.0) & " " & $euclMod(-x, 1.0)
  result.add $nextPowerOfTwo(n) & " " & $isPowerOfTwo(n) & " " & $isPowerOfTwo(16) & " " & $clamp(n, 0, 5) & " " & $clamp(x, 0.0, 1.0)
  result.add $sum(@[n, 2, 3]) & " " & $prod(@[n, 2, 3]) & " " & $sum(@[x, 1.0]) & " " & $prod(@[x, 2.0]) & " " & $cumsummed(@[n, 2, 3]) & " " & $cumproded(@[n, 2, 3])
  block:
    var a = @[n, 2, 3]
    a.cumsum()
    var b = @[x, 2.0]
    b.cumprod()
    result.add $a & $b
  result.add $degToRad(180.0) & " " & $radToDeg(PI) & " " & $PI & " " & $E & " " & $TAU & " " & $MaxFloat64Precision
  result.add $sqrt(2.0'f32) & " " & $sin(1.0'f32) & " " & $pow(2.0'f32, 0.5'f32) & " " & $floor(2.5'f32) & " " & $round(2.5'f32) & " " & $classify(1.0'f32)
  result.add $sqrt(-1.0).isNaN & " " & $ln(0.0) & " " & $(1.0 / 0.0) & " " & $round(1e20) & " " & $pow(0.0, 0.0) & " " & $floor(-0.5) & " " & $gcd(0, 5) & " " & $fac(0)
  result.add $(n mod 5) & " " & $(n div 5) & " " & $abs(-x) & " " & $abs(-n) & " " & $min(x, 2.0) & " " & $max(n, 3) & " " & $toInt(x) & " " & $toFloat(n)

proc bad*(n: int): int {.def.} =
  # (Nim's own checks: a `Defect`, Python's error)
  fac(n)
