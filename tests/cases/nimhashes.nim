## `std/hashes`, compiled from its Nim: what each proc gives is what
## native Nim gives, on every system (see nimhashes_check.py).

import std/[hashes, tables, sets, options]
type
  Color = enum cRed, cGreen, cBlue
  P = object
    x, y: int
  N = object
    name: string
    p: P
    tags: seq[string]
  Id = distinct int
  K = object
    a: int
    b: string
  Name = distinct string
proc hash(i: Id): Hash {.borrow.}
proc hash(n: Name): Hash {.borrow.}

proc hash(k: K): Hash = !$(hash(k.a) !& hash(k.b) !& 99)

proc basics*(x: int, s: string): seq[string] {.def.} =
  result.add $hash(x) & " " & $hash(-x) & " " & $hash(0) & " " & $hash(5'i8) & " " & $hash(300'i16) & " " & $hash(7'i32) & " " & $hash(int64(x) * 1000003) & " " & $hash(9'u8) & " " & $hash(65535'u16) & " " & $hash(4000000000'u32) & " " & $hash(uint64(x)) & " " & $hash(uint(x))
  result.add $hash('a') & " " & $hash(true) & " " & $hash(false) & " " & $hash(s[0])
  result.add $hashWangYi1(x) & " " & $hashWangYi1(int64(x)) & " " & $hashWangYi1(uint64(x)) & " " & $hashWangYi1(0) & " " & $hashWangYi1(-1) & " " & $hashIdentity(x) & " " & $hashIdentity('z') & " " & $hashIdentity(true)
  result.add $(!$(0 !& x !& 17)) & " " & $(hash(x) !& hash(s)) & " " & $(!$hash(x))
  result.add $hash(1.5) & " " & $hash(0.0) & " " & $hash(-0.0) & " " & $hash(float(x)) & " " & $hash(1e300) & " " & $hash(2.5'f32)
  result.add $hash(s) & " " & $hash("") & " " & $hash("a") & " " & $hash("abcdefgh") & " " & $hash("abcdefghi") & " " & $hash("The quick brown fox jumps over the lazy dog, twice over and again")
  result.add $hash(s, 0, 4) & " " & $hash(s, 6, 10) & " " & $hash(s, 3, 3) & " " & $hash(s.toOpenArray(0, 4)) & " " & $hash(s[0 .. 4])
  result.add $hash(s.cstring) & " " & $hash(cstring"") & " " & $hash(cstring"abc")
  result.add $hashIgnoreStyle(s) & " " & $hashIgnoreStyle("hello_world") & " " & $hashIgnoreStyle("HelloWorld") & " " & $hashIgnoreStyle("h_ello", 0, 5) & " " & $hashIgnoreStyle(s, 0, 4)
  result.add $hashIgnoreCase(s) & " " & $hashIgnoreCase("hello world") & " " & $hashIgnoreCase("HELLO WORLD") & " " & $hashIgnoreCase(s, 6, 10) & " " & $hashIgnoreCase("")
  block:
    let row = (var a = [1'u8, 2, 3, 4, 5, 6, 7, 8, 9]; $hashData(addr a[0], 9) & " " & $hashData(addr a[0], 0) & " " & $hashData(addr a[2], 4))
    result.add row
  result.add $hash([1, 2, 3]) & " " & $hash(@[1, 2, 3]) & " " & $hash(@[x, x]) & " " & $hash(newSeq[int]()) & " " & $hash(["a", "bc"]) & " " & $hash(@["a", "bc", s]) & " " & $hash([1.5, 2.5]) & " " & $hash(@['a', 'b']) & " " & $hash([1'u8, 2, 3])
  result.add $hash(@[1'u8, 2, 3, 4, 5, 6, 7, 8, 9, 10]) & " " & $hash(@[byte 104, 105]) & " " & $hash("hi") & " " & $hash(@[true, false])
  block:
    let row = (let a = @[5, 6, 7, 8, 9]; $hash(a, 1, 3) & " " & $hash(@[6, 7, 8]) & " " & $hash(a.toOpenArray(1, 3)) & " " & $hash(@["x", "y", "z"], 1, 2))
    result.add row
  result.add $hash({1'u8, 5, 9}) & " " & $hash({'a', 'z'}) & " " & $hash({'a' .. 'f'}) & " " & (var e: set[char]; $hash(e)) & " " & $hash({true})
  result.add $hash((1, 2)) & " " & $hash((x, s)) & " " & $hash((a: 1, b: "two", c: 3.0)) & " " & $hash(("a", ('b', true))) & " " & $hash((1,))
  result.add $hash(@[@[1, 2], @[3]]) & " " & $hash(@[(1, "a"), (2, "b")]) & " " & $hash((@[1, 2], "x")) & " " & $hash([[1, 2], [3, 4]])
  result.add $hash(cRed) & " " & $hash(cBlue) & " " & $hash(@[cRed, cGreen]) & " " & $hash({cRed, cBlue}) & " " & $hash((cGreen, 1))
  result.add $hash(P(x: 1, y: 2)) & " " & $hash(P(x: x, y: -1)) & " " & $hash(@[P(x: 1, y: 2)]) & " " & $hash(N(name: s, p: P(x: 3, y: 4), tags: @["a"]))
  result.add $hash(Id(7)) & " " & $hash(@[Id(1), Id(2)])
  block:
    let row = (var v = 5; let p = addr v; let q: pointer = p; $(hash(p) == hash(q)) & " " & $(hash(p) == hash(cast[int](p) shr 3)) & " " & $hash(nil.pointer))
    result.add row
  result.add $(hash(s) == hash("Hello World")) & " " & $(hash(@[1, 2]) == hash([1, 2])) & " " & $(hash("abc") == hash(@['a', 'b', 'c'])) & " " & $(hash("abc") == hash(cstring"abc")) & " " & $(hash(1.0) == hash(1)) & " " & $(hash(-0.0) == hash(0.0))
  result.add $hash(K(a: 3, b: "q")) & " " & $hash(@[K(a: 1, b: "x")]) & " " & $hash((K(a: 1, b: "x"), 2))
  result.add $hash(s & "!") & " " & $hash($x) & " " & $hash(s[1 .. 3] & s[6 .. ^1])
  block:
    let row = (var t = initTable[K, int](); t[K(a: 1, b: "x")] = 5; t[K(a: 2, b: "y")] = 6; t[K(a: 1, b: "x")] += 1; $t[K(a: 1, b: "x")] & " " & $t.len & " " & $(K(a: 2, b: "y") in t) & " " & $(K(a: 2, b: "z") in t))
    result.add row
  block:
    let row = (var h = initHashSet[P](); h.incl P(x: 1, y: 2); h.incl P(x: 1, y: 2); h.incl P(x: 2, y: 1); $h.len & " " & $(P(x: 2, y: 1) in h) & " " & $hash(toHashSet([1, 2, 3]) ) & " " & $(hash(toHashSet(@[3, 1, 2])) == hash(toHashSet(@[1, 2, 3]))))
    result.add row
  block:
    let row = (let r: range[0 .. 9] = 4; let c: range['a' .. 'f'] = 'c'; $hash(r) & " " & $hash(c) & " " & $hash(4) & " " & $hash(Name("abc")) & " " & $hash("abc"))
    result.add row
  block:
    let row = (let a = ['f', 'o', 'o', 'B', 'a', 'r']; $hash(a) & " " & $hashIgnoreCase("foobar") & " " & $hash(a.toOpenArray(1, 3)))
    result.add row
  block:
    let row = (var h: Hash = 0; for i in 0 ..< x: (h = h !& hash(i)); for c in s: (h = h !& ord(c)); $(!$h))
    result.add row
  block:
    let row = (var b = ""; for i in 0 ..< 200: b.add char(ord('a') + i mod 26); $hash(b) & " " & $hash(b[0 .. 15]) & " " & $hash(b[0 .. 16]) & " " & $hash(b[0 .. 32]) & " " & $hash(b[0 .. 63]) & " " & $hash(b[0 .. 64]) & " " & $hash(b[0 .. 127]))
    result.add row
  result.add $hash(some(3)) & " " & $hash(none(int)) & " " & $hash(some(s))
