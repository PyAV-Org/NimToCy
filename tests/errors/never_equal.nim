# Comparisons whose answer the types already give (Nim's checker finds
# the rest: see checkerrors/never_equal_types.nim)
type
  Color = enum
    RED
    GREEN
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

proc unlike(l: PyList; d: PyDict; t: PyTuple; x: Sealed; y: Other) =
  discard l == d
  discard t != l
  discard x == y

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
          a: Color; h: Holder; e: Sealed; z: csize_t;
          m: OrNone[PyStr]): bool =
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
  discard m == nil     # and an `OrNone[...]` parameter
  discard e == e
  discard z == 0
  discard c of Cat
  s == "x"
