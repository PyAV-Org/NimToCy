## `std/strutils` and `std/parseutils`, compiled from their Nim: what each
## proc gives is what native Nim gives (see nimstrutils_check.py).

import std/[strutils, parseutils, sugar]

type SortOrder2 = enum soAsc, soDesc

proc a1*(s: string): seq[string] {.def.} =
  result.add $abbrev(s, @["apple", "apricot", "banana"])
  var t = "x"
  t.addf("$1-$2 $#", s, "q", "z")
  result.add t
  result.add "$1 and $2" % @[s, "b"]
  result.add "$name is $val" % @["name", s, "val", "3"]
  result.add "$# $#" % @[s, s] & " " & (s % "arg")
  result.add format("$1 $2 $1", s, 5)
  result.add $countLines("a\nb\r\nc\n") & $countLines(s)
  var d = "abcdefgh"
  d.delete(2 .. 4)
  result.add d
  result.add formatEng(12345.678) & " " & formatEng(0.00012, 2) & " " & formatEng(4100.0, siPrefix = true, unit = "V")
  result.add $fromBin[int]("1011") & $fromOct[int]("17") & $fromHex[int]("ff") & $fromHex[uint8]("1ff")
  result.add $indentation("  a\n    b\n  c") & $indentation("a")
  result.add intToStr(42, 5) & intToStr(-7, 3)
  result.add $isAlphaAscii('a') & $isAlphaNumeric('_') & $isDigit('5') & $isLowerAscii('A') & $isSpaceAscii('\t') & $isUpperAscii('Z')

proc a2*(s: string): seq[string] {.def.} =
  result.add $parseBiggestInt("-9000000000") & $parseBiggestUInt("18446744073709551615") & $parseBinInt("0b101") & $parseOctInt("0o17") & $parseUInt("42")
  result.add parseHexStr("48656c6c6f") & " " & toHex("Hi") & " " & toHex(255, 4) & toHex(-1'i8)
  var r = s
  r.removeSuffix("na")
  result.add r
  r.removeSuffix({'a', 'n'})
  result.add r
  result.add replaceWord("the cat catalog cat", "cat", "dog")
  result.add "[" & spaces(3) & "]"
  var l = "line\r\n"
  l.stripLineEnd
  result.add l & "|"
  for t in tokenize("a b,c  d", {' ', ','}): result.add t.token & $t.isSep
  result.add toLowerAscii("AbC") & toUpperAscii("AbC") & $toLowerAscii('Q') & $toUpperAscii('q')
  result.add toOctal('a') & " " & unindent("    a\n      b\n", 4) & "|" & unindent("  x\n   y")
  result.add $validIdentifier("abc_1") & $validIdentifier("1a") & $validIdentifier("")
  let st = initSkipTable("needle")
  result.add $st.find("haystack with needle inside", "needle") & $find(st, "nothing", "needle")
  for x in rsplit("a,b,c", ',', maxsplit = 1): result.add x
  for x in "a b  c".splitWhitespace(): result.add x
  for x in "a\nb".splitLines(keepEol = true): result.add x.escape
  result.add $s.contains({'a'..'c'}) & $s.contains("nan") & $("x" in s) & $s.count({'a', 'n'}) & $s.count("an", overlapping = true)
  result.add s.strip(chars = {'b', 'a'}) & " " & s.strip(leading = false, chars = {'a'}) & " " & " x ".strip()

proc a3*(s: string): seq[string] {.def.} =
  result.add s.align(8, '.') & s.alignLeft(8, '.') & s.center(9, '*')
  result.add s.replace('a', 'o') & s.replace("an", "AN") & s.multiReplace(("b", "B"), ("na", "NA"))
  result.add $s.find('n') & $s.find("na", 3) & $s.rfind('a') & $s.rfind("an") & $s.find({'n', 'x'}) & $s.find('a', 2, 3)
  result.add s.capitalizeAscii & s.normalize & nimIdentNormalize("Foo_Bar") & $cmpIgnoreCase("ABC", "abd") & $cmpIgnoreStyle("foo_bar", "FooBar")
  result.add $s.startsWith("ba") & $s.endsWith('a') & $s.continuesWith("nan", 2) & $s.startsWith('x')
  result.add s.repeat(2) & 'z'.repeat(3) & s.indent(2, "-") & s.insertSep('_', 2) & join(@[1, 2, 3], "+") & join(@["a", "b"])
  result.add formatFloat(3.14159, ffDecimal, 2) & " " & formatFloat(1e10, ffScientific, 3) & " " & formatFloat(0.5) & " " & formatBiggestFloat(2.0, ffDefault, -1) & " " & 1234567.89.formatFloat(ffDecimal, 1, decimalSep = ',')
  result.add formatSize(1536) & " " & formatSize(5_000_000, prefix = bpColloquial, includeSpace = true) & " " & formatSize(10, decimalSep = ',')
  result.add $parseFloat("1.5e3") & $parseInt("-42") & $parseBool("yes") & $parseHexInt("0xFF") & $parseEnum[SortOrder2]("soDesc") & $parseEnum("nope", soAsc)
  result.add toBin(5, 8) & toOct(64, 4) & toHex(4096) .strip(chars = {'0'}, trailing = false) & " " & "1.500".dup(trimZeros) & " " & escape("a\"b\n", "<", ">") & unescape("\"a\\x41\"")
  result.add s.split('n').join("|") & s.split("an", 1).join("|") & s.split({'a', 'n'}).join("|") & s.rsplit('n', 1).join("|") & "a  b".split().join("|")
  result.add $isEmptyOrWhitespace("  ") & $allCharsInSet(s, {'a'..'z'}) & s.substr(1, 3) & s.dedent

proc errs*(): seq[string] {.def.} =
  try: discard parseInt("x1")
  except ValueError as e: result.add e.msg
  try: discard parseFloat("1.x")
  except ValueError as e: result.add e.msg
  try: discard parseBool("maybe")
  except ValueError as e: result.add e.msg
  try: discard parseHexInt("zz")
  except ValueError as e: result.add e.msg
  try: discard parseUInt("-1")
  except ValueError as e: result.add e.msg
  try: discard "$1 $5" % @["a"]
  except ValueError as e: result.add e.msg
  try: discard parseHexStr("abc")
  except ValueError as e: result.add e.msg
  try: discard fromHex[int]("")
  except ValueError as e: result.add e.msg
  try: discard unescape("abc")
  except ValueError as e: result.add e.msg
  try: discard parseBinInt("2")
  except ValueError as e: result.add e.msg
  try: discard parseInt("99999999999999999999")
  except ValueError as e: result.add e.msg

proc its*(s: string): seq[string] {.def.} =
  for x in s.split(','): result.add x
  for x in s.split(", "): result.add x
  for x in s.split({',', ' '}, maxsplit = 2): result.add x
  for x in s.rsplit(", ", maxsplit = 1): result.add x
  for x in s.rsplit({','}): result.add x
  for x in s.splitWhitespace(maxsplit = 1): result.add x
  for x in s.splitLines(): result.add x
  for x in s.split(): result.add x
  for tok, sep in s.tokenize(): result.add tok & $sep
  for x in s.rsplit(): result.add x

proc pu*(s: string): seq[string] {.def.} =
  var i: int
  var f: float
  var tok: string
  result.add $parseInt(s, i) & ":" & $i
  result.add $parseFloat(s, f, 4) & ":" & $f
  result.add $parseUntil(s, tok, ' ') & ":" & tok
  result.add $parseWhile(s, tok, Digits) & ":" & tok
  result.add $skipWhitespace(s, 3) & $skipUntil(s, 'x') & $skipWhile(s, {'0'..'9'}) & $skip(s, "123")
  result.add $parseIdent(s, tok, 8) & ":" & tok & ":" & parseIdent(s, 8)
  var h: int
  result.add $parseHex(s, h) & ":" & $h & $parseOct(s, h) & ":" & $h & $parseBin("101", h) & ":" & $h
  var u: uint
  result.add $parseUInt(s, u) & ":" & $u & $parseSaturatedNatural("99999999999999999999999", i) & ":" & $(i == int.high)
  result.add $parseChar(s, tok[0]) & $captureBetween(s, ' ', 'x')
  for k, v in interpolatedFragments("a $b ${c} $$ d"): result.add $k & "=" & v
  var bi: BiggestInt
  result.add $parseBiggestInt(s, bi) & $bi & $parseSize("12 MiB", bi) & $bi

proc misc*(s: string, n: int, x: float): seq[string] {.def.} =
  result.add join(@[1.5, x]) & join(@[true, false], ",") & join(@['a', 'b'], "-") & [n, n].join("/")
  result.add "$1 $2 $3" % [s, $n, $x]
  result.add format("$# $# $#", s, n, x) & "$1$1".format(s)
  result.add $(n.toHex(3)) & n.toBin(12) & n.toOct(5) & n.intToStr(6) & $x.formatFloat(ffDecimal, 3)
  result.add x.formatEng(1) & formatSize(n * 3000) & s.toUpperAscii.center(11, '=')
  result.add $s.cmpIgnoreCase("ABC 123") & $(s.find("12") .. s.rfind("3")) & s[s.find(' ') + 1 .. ^1].strip
  var t = s
  t.removePrefix({'a', 'b'})
  t.removePrefix("c ")
  t.addSep("; ")
  t.add "x"
  t.trimZeros()
  t.delete(0 .. 0)
  result.add t
  result.add $s.isEmptyOrWhitespace & $s.allCharsInSet(Letters + Digits + {' '}) & $s.count('1') & $s.contains('z')
  result.add s.multiReplace(("abc", "x"), ("123", "y")) & s.replace(" ", "") & $s.len
