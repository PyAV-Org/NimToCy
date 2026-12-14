# Comparisons whose answer the types already give
type
  Color = enum
    RED
    GREEN
  Fruit = enum
    APPLE
    PEAR
  Cat = ref object of RootObj
    age: cint
  Dog = ref object of RootObj
    age: cint
  Sealed {.final.} = ref object of RootObj
    n: cint
  Other {.final.} = ref object of RootObj
    n: cint
  Holder = ref object of RootObj
    d: PyDict

proc unlike(s: PyStr; n: PyInt; c: cint; b: PyBytes; l: PyList; d: PyDict;
            a: Color; f: Fruit; x: Sealed; y: Other; p: ptr cint) =
  discard s == n
  discard s != c
  discard s == 3
  discard c == "three"
  discard s == b
  discard l == d
  discard a == f
  discard a == APPLE
  discard a == s
  discard x == y
  discard p == s

proc never(s: PyStr; n: cint; a: Color) =
  discard s == nil
  discard n != nil
  discard a.isNil
  discard s is nil

proc range(u: cuint; z: csize_t; i: int8; b: uint8) =
  discard u == -1
  discard u < 0
  discard z == -1
  discard i == 300
  discard i > 127
  discard b == 256
  discard 300 > i

proc classes(c: Cat; x: Sealed) =
  discard c of Dog
  discard x of Cat

# fine
proc fine(s: PyStr; o: PyObject; c: Cat; d: Dog; n: cint; i: int8;
          a: Color; h: Holder; e: Sealed; z: csize_t): bool =
  var t: PyStr
  discard s == o
  discard c == d       # a subclass of either may define `=eq`
  discard c == n
  discard n == 3
  discard i == 127
  discard i < 0
  discard a == RED
  discard h.d == nil   # a field may be None
  discard t == nil     # so may a variable not given a value
  discard e == e
  discard z == 0
  discard c of Cat
  s == "x"
