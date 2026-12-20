## Nim's `string`: a value of its own, its UTF-8 bytes, as in Nim (Python's
## `str` is `PyStr`). A `def` takes one from a str and gives one back as a
## str, of UTF-8 and "surrogateescape" both ways.

# Its bytes: `len` and `s[i]` are of them, not of characters
proc byteLen(s: string): int {.def.} = s.len
proc byteAt(s: string; i: int): int {.def.} = ord(s[i])
proc lastByte(s: string): int {.def.} = ord(s[^1])
proc highOf(s: string): int {.def.} = s.high

# Changed where it is: `s[i] = c`, `setLen`, `add` and `&=`
proc edited(s: string): string {.def.} =
  var t = s
  t[0] = 'J'
  t.add '!'
  t &= "?!"
  t.add "."
  t.setLen(t.len - 1)
  t

proc grownTo(n: int): int {.def.} =
  var s = newStringOfCap(4)
  for i in 0 ..< n: s.add char(ord('a') + i mod 26)
  s.len + ord(s[n - 1])

proc zeros(n: int): string {.def.} =
  var s = newString(n)
  for i in 0 ..< n: s[i] = char(ord('0') + i)
  s

# A copy where the value is read again, a move where it is not
proc copies(): string {.def.} =
  var a = "abc"
  var b = a     # a copy: `a` is changed below
  a.add 'd'
  b.add 'x'
  let c = b     # a move: `b` is not read again
  a & "/" & c

proc grow(s: var string; c: char) = s.add c
proc taken(s: sink string): string =
  result = s
  result.add '>'
proc first(s: string): lent string = s   # (a view of the caller's)

proc passed(s: string): string {.def.} =
  var t = s
  grow(t, '+')
  let u = taken(t)   # (the last read of `t`: moved)
  var w = "w"
  let v = taken(w)   # (and of `w`)
  first(u) & v

proc cursorOf(s: string): int {.def.} =
  var c {.cursor.} = s
  var n = c.len
  c = "longer one"
  n + c.len

# Slices: copies, `^k` from the end; and `$`
proc sliced(s: string): PyTuple {.def.} =
  (s[1 .. 3], s[1 ..< 3], s[2 .. ^1], s[^3 .. ^2], $s, s[2 ..< 1])

# Comparisons: by bytes, unsigned
proc compared(a, b: string): PyTuple {.def.} =
  (a == b, a != b, a < b, a <= b, a > b, a >= b, cmp(a, b))

# `in`: of a character, of a substring (strutils')
import std/strutils
proc has(s: string; c: char; sub: string): (bool, bool, bool) {.def.} =
  (c in s, sub in s, s.contains(sub))

proc caseOf(s: string): int {.def.} =
  case s
  of "one": 1
  of "two", "deux": 2
  else: 0

proc upperOf(s: string): string {.def.} = s.toUpperAscii

# Its loops: each byte, and each with its index
proc bytesOf(s: string): seq[int] {.def.} =
  for c in s: result.add ord(c)

proc indexed(s: string): int {.def.} =
  for i, c in s:
    if c == 'x': return i
  -1

# `$` of C values; `&` of a string, a char and `$`
proc dollars(n: int; u: uint8; b: bool; c: char): string {.def.} =
  $n & "," & $u & "," & $b & "," & $c & ',' & $(-n)

# A C string: its bytes, a NUL after them; and one of C's, a string again
proc strlen(s: cstring): csize_t {.importc, header: "<string.h>".}
proc viaC(s: string): (int, string) {.def.} =
  let p = cstring(s)
  (int(strlen(p)), $p)

# A `def`'s `string` parameter is a str's only; Python's other objects
# are a TypeError, as a `PyStr` parameter's
proc echoed(s: string): string {.def.} = s

# Python's str and a Nim string: each is converted where it crosses
proc fromPy(o: PyObject; s: PyStr): string {.def.} =
  let a: string = o   # (a str: its UTF-8)
  var b: string = s
  b.add '|'
  b & a

proc toPy(s: string): PyStr {.def.} =
  let p: PyStr = s & "!"
  p & PyStr(s)

proc lenBoth(s: string): (int, int) {.def.} = (len(s), len(PyStr(s)))

# A seq of them, Nim's, a list of strs to Python
proc inList(xs: seq[string]): seq[string] {.def.} =
  var r: seq[string] = @[]
  for x in xs:
    var y = x
    y.add '.'
    r.add y
  r.add xs[0] & xs[^1]
  r

proc inDict(): PyDict {.def.} =
  var d = {"one": 1}.toTable
  let k = "tw" & "o"
  d[k] = 2
  d

proc keyed(d: PyDict; key: string): PyObject {.def.} = d[key]

proc inTuple(s: string): (string, int, string) {.def.} =
  var t: (string, int, string) = (s, s.len, "x")
  t[0].add '!'
  t[2] = t[0] & t[2]
  t

# A class's field: the object's own, freed with it
type Named* = ref object of RootObj
  name* {.public.}: string
  tag {.readonly.}: string

proc newNamed(name: string): Named {.def.} =
  result = Named()
  result.name = name
  result.tag = name & "#"

proc rename(self: Named; suffix: string) {.def.} =
  self.name.add suffix
  self.tag = self.name & "#"

proc nameLen(self: Named): int {.def.} = self.name.len

# A module's string, and one a closure shares
let greeting = "hello"
proc greet(who: string): string {.def.} = greeting & ", " & who

proc counted(n: int): string {.def.} =
  var text = ""
  let bump = proc () = text.add 'x'
  for i in 0 ..< n: bump()
  text

# A generator's strings, which live between its yields
iterator words(s: string): string {.def.} =
  var w = ""
  for c in s:
    if c == ' ':
      yield w
      w = ""
    else: w.add c
  yield w

# Out of bounds: Nim's IndexError
proc at(s: string; i: int): char {.def.} = s[i]
proc setAt(s: string; i: int): string {.def.} =
  result = s
  result[i] = '_'
