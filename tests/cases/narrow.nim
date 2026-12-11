# What the checker reads of Python's objects by their class: a narrowed
# name, an item of a tuple, a class made from spread arguments, fields that
# hold what is called.
import py/builtins
from py/decimal import Decimal

type Crate* = ref object of RootObj
  n: cint
  read: PyObject
  close: PyObject

proc `=init`(self: Crate; n: cint = 0) {.def.} =
  self.n = n

proc size(self: Crate): cint {.def.} =
  return self.n

proc order(v: PyObject): cint {.def.} =
  ## `isinstance` and `of` say what `v` is, in their branch.
  if isinstance(v, Crate):
    return v.size() + v.n
  elif isinstance(v, Decimal):
    if v.is_nan(): return -1
    elif not v.is_infinite(): return 1
    return 2
  elif v of PyStr:
    let s: PyStr = v
    return cint(len(s))
  return 0

proc first(t: PyTuple; d: PyDict; n: int): PyObject {.def.} =
  let crate: Crate = t[0]
  let name: PyStr = t[1].name
  return [crate, name, d[n]]

proc make(args: varargs[PyObject]; kwargs: PyKwargs): Crate {.def.} =
  return Crate(*args, **kwargs)

proc drain(self: Crate; other: PyObject): PyObject {.def.} =
  discard self.read(1)
  return other.read(1).close()

proc between(a: cint; _: PosOnly; b: cint): cint {.def.} =
  return a + b

proc total(): cint {.def.} =
  return between(1, 2) + between(1, b = 2)

proc rounded(text: PyStr): PyObject {.def.} =
  ## `Decimal` has the methods Python gives it.
  let d = Decimal(text)
  return d.quantize(Decimal("0.1")).sqrt() + 1

type Ratio* {.final.} = ref object of RootObj
  num: cint
  den: cint

proc same(self: Ratio; other: PyObject): bool {.def.} =
  ## The type of `other` is `Ratio` itself, which has no subclass.
  if builtins.type(other) is Ratio:
    return self.num == other.num and self.den == other.den
  return false
