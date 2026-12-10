type Kind {.importc: "enum Kind", header: "kind.h".} = enum
  kNone
  kOne

type Config {.importc: "struct Config", header: "kind.h".} = object
  kind: Kind
  count: cuint
  size: uint8

proc f(c: ptr Config; k: cint; n: cint; z: csize_t; s: Py_ssize_t; l: int64) =
  discard c.kind == k
  discard n < c.count
  discard z >= s
  discard c.count < l        # promoted: int64 holds every unsigned int
  discard n < c.size         # promoted: uint8 becomes int
  discard c.kind == kOne     # a member is an int
  discard k == kNone
  discard n < 3
  discard c.count != cuint(n)
