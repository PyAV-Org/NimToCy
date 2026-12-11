# Forms the checker reads as Python does: a subclass where its base may be
# `None` or is listed, what a generator of objects yields and gives when called, a class
# imported where it is used, a tuple assigned to names, a `*rest` in a tuple.
import py/time
import py/logging

type Flags = enum
  GAP_A
  GAP_B

type Item* = ref object of RootObj
  n: cint

type Wide* = ref object of Item
  w: cint

proc `=init`(self: Item; n: cint = 0) {.def.} =
  self.n = n

proc `_ missing _`(self: Item; key: PyObject): PyObject {.def.} =
  return nil

proc weigh(item: OrNone[Item]): cint =
  if item == nil: return 0
  return item.n

proc total(items: PyListOf[Item]): cint =
  result = 0
  for item in items: result += item.n

proc sums(w: Wide; ws: PyListOf[Wide]): cint {.def.} =
  ## A `Wide` is an `Item`: alone, or in a list of them.
  return weigh(w) + total(ws)

iterator each(self: Item; upto: cint): Iterator[PyObject] {.def.} =
  ## What yields any object yields an instance, a number.
  yield self
  for i in 0 ..< upto:
    yield i

iterator `_ twice`(self: Item): Iterator[Item] {.def.} =
  yield self
  yield self

proc gathered(self: Item): PyList {.def.} =
  ## Outside a loop, a generator is called for its object.
  let firsts = PyList(self.each(2))
  firsts.extend(self.`_ twice`())
  return firsts

proc lazy(n: cint): Item {.def.} =
  ## A class imported where it is used is any object: what it makes is
  ## taken for the class expected.
  from py/fractions import Fraction
  if n > 0:
    result = Fraction(n)
  else:
    result = Fraction.`=new`(Fraction)

proc pair(): (cint, PyStr) =
  return (cint(1), "a")

proc spread(d: PyDict; n: csize_t; word: PyStr): PyTuple {.def.} =
  ## `(a, b) = value` declares the names that are new.
  var size: cint = 0
  (size, kind) = d["key"]
  (count, name) = pair()
  let order = (2, 0, 1, *range(3, n))
  let initial = word[0].upper()
  let started: cdouble = time.monotonic()
  return (size, kind, count, name, order, initial, started)

proc flagged(flags: Flags): PyBool {.def.} =
  ## C's enum is a condition.
  if flags and GAP_B:
    return true
  return PyBool(flags and GAP_A)

proc log(level: cint; name: PyStr) =
  discard

proc emit(level: cint; message: PyStr; extra: auto) {.def.} =
  ## In a proc of `auto`, a Python object's method is its own: not the
  ## module's proc of that name.
  let logger = logging.getLogger("gaps")
  logger.log(level, message.strip(), extra)
  log(level, message)

proc emitted() {.def.} =
  emit(1, "m", 3)

iterator relayed(self: Item): Iterator[Item] {.def.} =
  ## A loop that only hands on what a generator yields is `yield from`.
  for item in self.`_ twice`():
    yield item
  for item in self.`_ twice`():
    # (not one that does more, or that reads a list)
    yield item
    yield self
  for n in [1, 2]:
    yield self
