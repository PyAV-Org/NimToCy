## `std/strutils` on Nim's strings: its procs and iterators compiled from
## Nim's own source, where the module imports it, as in Nim. The check's
## values are those native Nim gives.
import std/strutils

proc tStrip(s: string): string {.def.} = s.strip()
proc tStripL(s: string): string {.def.} = s.strip(trailing = false)
proc tStarts(s, p: string): bool {.def.} = s.startsWith(p)
proc tEnds(s, p: string): bool {.def.} = s.endsWith(p)
proc tRepeat(s: string; n: int): string {.def.} = s.repeat(n)
proc tReplace(s, a, b: string): string {.def.} = s.replace(a, b)
proc tFind(s, a: string): int {.def.} = s.find(a)
proc tRFind(s, a: string): int {.def.} = s.rfind(a)
proc tAlign(s: string; n: int): string {.def.} = s.align(n)
proc tAlignLeft(s: string; n: int): string {.def.} = s.alignLeft(n, '*')
proc tHex(x: int): string {.def.} = toHex(x)
proc tHex4(x: int): string {.def.} = toHex(x, 4)
proc tCount(s, a: string): int {.def.} = s.count(a)
proc tParseInt(s: string): int {.def.} = parseInt(s)
proc tParseFloat(s: string): float {.def.} = parseFloat(s)
proc tParseBool(s: string): bool {.def.} = parseBool(s)
proc tLines(s: string): seq[string] {.def.} = s.splitLines()
proc tWS(s: string): seq[string] {.def.} = s.splitWhitespace()
proc tCap(s: string): string {.def.} = s.capitalizeAscii()
proc tIsDigit(s: string): bool {.def.} = s.allCharsInSet(Digits)
proc tIndent(s: string): string {.def.} = s.indent(2)
proc tRsplit(s: string): seq[string] {.def.} = s.rsplit(',')
proc tContinues(s, a: string): bool {.def.} = s.continuesWith(a, 1)
proc tNorm(s: string): string {.def.} = s.normalize()
proc tCmpIgnore(a, b: string): int {.def.} = cmpIgnoreCase(a, b)
proc tFmt(s: string): string {.def.} = "$1-$2" % @[s, "x"]
proc tFormatFloat(x: float): string {.def.} = formatFloat(x, ffDecimal, 2)
proc tInsertSep(s: string): string {.def.} = insertSep(s)
proc tDedent(s: string): string {.def.} = s.dedent()
proc tEscape(s: string): string {.def.} = s.escape()
proc tToBin(x: int): string {.def.} = toBin(x, 8)
proc tToOct(x: int): string {.def.} = toOct(x, 4)
proc tFromHex(s: string): int {.def.} = parseHexInt(s)
proc tSplitIter(s: string): int {.def.} =
  result = 0
  for w in s.split(','): result += w.len
proc tAddSep(n: int): string {.def.} =
  result = ""
  for i in 0 ..< n:
    result.addSep(", ")
    result.add $i
proc tRemovePrefix(s: string): string {.def.} =
  result = s
  result.removePrefix("ab")
proc tTrimZeros(x: string): string {.def.} =
  result = x
  result.trimZeros()
proc tCenter(s: string): string {.def.} = s.center(9, '-')
proc tSubstr(s: string): string {.def.} = s.substr(1, 3)
proc tNimId(a, b: string): bool {.def.} = cmpIgnoreStyle(a, b) == 0
proc tUnescape(s: string): string {.def.} = s.unescape()
proc tFormatSize(x: int): string {.def.} = formatSize(x)
proc tSplitChars(s: string): seq[string] {.def.} = s.split({',', ';'})
proc tJoinInts(a: seq[int]): string {.def.} = a.join(",")
proc tIsEmptyWS(s: string): bool {.def.} = s.isEmptyOrWhitespace
proc tFormatBiggest(x: float): string {.def.} = formatBiggestFloat(x, ffScientific, 3)
proc tParseEnum(s: string): int {.def.} = ord(parseEnum[ffDecimal.type](s))

proc tMultiReplace*(s: string): string {.def.} =
  s.multiReplace(("a", "1"), ("bb", "2")) & "|" & s.multiReplace(@[("b", "a"), ("a", "b")])
