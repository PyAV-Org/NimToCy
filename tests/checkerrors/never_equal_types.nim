# Values that are never equal, which prelude.nim's `==` turns down
type
  Color = enum
    RED
    GREEN
  Fruit = enum
    APPLE
    PEAR

proc unlike(s: PyStr; c: cint; b: PyBytes; a: Color; f: Fruit;
            p: ptr cint) =
  discard s == 3
  discard c == "three"
  discard s == b
  discard a == f
  discard a == APPLE
  discard p == s
