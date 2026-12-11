import py/builtins
from py/decimal import Decimal

type Crate* = ref object of RootObj
  n: cint
  items: PyDict

proc size(self: Crate): cint {.def.} =
  return self.n

let limit: cint = 3

proc wrong(v: PyObject; t: PyTuple; args: varargs[PyObject]): cint {.def.} =
  if isinstance(v, Crate):
    return v.sizee()
  let crate: Crate = t
  self_missing(1, *args)
  try:
    discard v.go()
  except limit:
    return 1
  return 0

proc empty(self: Crate): cint {.def.} =
  self.items = []
  var n: cint = 3
  n = []
  return n

proc decimal(v: PyObject): cint {.def.} =
  if isinstance(v, Decimal):
    if v.is_nann(): return 1
  return 0

type Plain* = ref object of RootObj
  n: cint

proc between(a: cint; _: KwOnly; b: cint = 0): cint {.def.} =
  return a + b

proc plain(p: Plain; c: Crate): cint {.def.} =
  if isinstance(c, Plain):
    return c.n
  for x in p:
    discard x
  return between(1, 2) + len(p)

type Ratio* {.final.} = ref object of RootObj
  num: cint

proc exact(other: PyObject): cint {.def.} =
  if builtins.type(other) is Ratio:
    return other.numm
  return 0
