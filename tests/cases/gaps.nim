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
  var firsts = PyList(self.each(2))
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
  ## `(a, b) = value` assigns each, as Nim's does: each is declared first.
  var size: cint = 0
  var kind: PyObject
  var count: cint
  var name: PyStr
  (size, kind) = d["key"]
  (count, name) = pair()
  let order = (2, 0, 1, *range(3, n))
  let initial = word[0].upper()
  let started: cdouble = time.monotonic()
  return (size, kind, count, name, order, initial, started)

proc flagged(flags: Flags): PyBool {.def.} =
  ## C's enum is no condition, as in Nim: its bits are compared.
  if cint(flags and GAP_B) != 0:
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

type AnonymousEnum1 {.anonymous.} = enum
  GAP_PLAIN
  GAP_QSCALE

proc masked(flags: cint; keep: bool; a, b: bool = false): cint {.def.} =
  ## C's enum is an integer: `not` of one, and beside one in an `if`.
  let cleared = flags and not GAP_QSCALE
  let extra: cint = (if keep: GAP_QSCALE else: 0)
  return cleared or extra

proc copied(source: PyObject; first, count: csize_t): cint {.def.} =
  ## A memory view is asked of an object, and a part of it of the view.
  let view: MemoryView[uint8] = source
  var other: MemoryView[uint8]
  other = source
  other[first ..< first + count] = view[first ..< first + count]
  return cint(view[0])

proc sized(n: cuint, kind: PyStr): PyObject =
  return kind

proc scoped*(name: PyStr, table: PyDictOf[PyStr, (cuint, PyStr)]): PyObject =
  # (each of `(a, b) = value` declared first, as Nim needs)
  var width: cuint
  var kind: PyObject
  if name in table:
    (width, kind) = table[name]
    return sized(width, kind)
  if name == "wide":
    width = 2
    kind = (if width == 2: "uint16" else: "uint8")
    return sized(width, kind)
  return nil

proc kept(item: Item): OrNone[Item] =
  # a `ref object` may be nil, where a `PyStr` or a `PyList` is never
  var held: OrNone[Item] = nil
  let wide: OrNone[Wide] = nil
  if item != nil:
    held = item
  elif wide != nil:
    held = wide
  return held

# C's types by Cython's words, and a proc handed on as a C function
type Named = object
  item_name: proc (arg0: pointer): ptr Const[cchar] {.cdecl, raises: [], nogil.}

let held_t = cython.struct(owner = cython.pointer[Named], name = ptr cchar)
let name_func = cython.typedef("const char *(*name_func)(void *) noexcept nogil")

proc held_name(raw: pointer): ptr cchar {.nogil, raises: [].} =
  let held: ptr held_t = cast[ptr held_t](raw)
  held.name

var named: Named
named.item_name = cast[name_func](held_name)

# a branch's value: read with the name narrowed, and against what is expected
proc reshaped(self: Item, kwargs: PyKwargs): Item {.def.} =
  return self

proc fitted(self: Item, other: PyObject, kwargs: PyKwargs): Item {.def.} =
  let shape: Item = (if other of Item: other else: Item(other))
  let again: Item = (if len(kwargs) > 0: other.reshaped(kwargs) else: shape)
  if again == nil: other.reshaped(kwargs)
  elif other of Item: other
  else: again

proc names(self: Item): PyListOf[PyStr] {.def.} =
  if self == nil: []
  else: time.tzname

iterator `_ nested`(self: Item, x: PyObject): Iterator[PyObject] {.def.} =
  if x of PyList:
    for item in x:
      yieldFrom self.`_ nested`(item)
  else:
    yield x

proc flat(self: Item, args: varargs[PyObject]): PyList {.def.} =
  let failure = (RuntimeError, RuntimeError("no shape"))
  return PyList(self.`_ nested`(args))

# keyword arguments of a proc that takes `kwargs`, a cast to a class, an
# empty set of what is declared, `property` called, and a nested last `if`
proc styled(self: Item, name: PyStr, kwargs: PyKwargs = nil): Item {.def.} =
  return self

proc `_ label`(obj: PyObject): PyStr {.def.} =
  return "item"

let itemLabel = property(`_ label`)   # (a cdef class takes no new attribute)

proc dressed(self: Item, other: PyObject): PyObject {.def.} =
  let seen: PySetOf[PyStr] = PySet()
  let made = self.styled("plain", colour = "red", width = 2)
  if other == nil:
    if len(seen) > 0: made else: nil
  else:
    cast[Item](other).styled("other")

proc recast(item: PyObject, other: PyObject): cint {.def.} =
  # a `var` made by a cast is of the type that is written
  var held = cast[Item](item)
  if held.n == 0:
    held = cast[Item](other)
  return held.n

# a class with `__getattr__` has any name; a struct made by keyword; a list
# of only `nil`; a class called inside an f-string; a count up to a small
# unsigned; `not` of a Python bool
type Span = object
  first: uint8
  count: uint8

type Proxy* = ref object of RootObj
  inner: PyObject

proc `=getattr`(self: Proxy, name: PyObject): PyObject {.def.} =
  return getattr(self.inner, name)

proc label(self: Proxy): PyStr {.def.} =
  return &"<Proxy {self.rate}Hz {PyDict(self.inner)!r}>"

proc label(self: Wide): PyStr {.def.} =
  return "wide"

proc spans(self: Proxy, flags: cint, ready: PyBool, on: bool): PyListOf[OrNone[Item]] {.def.} =
  let span = Span(first = 1, count = 2)
  var total: cint = 0
  for i in 0 ..< span.count:
    total += cint(i)
  if (flags and 4) != 0 and not on:
    return [nil]
  if total == 0 or not ready:
    return []
  # (`label` is a member of two classes: of an unchecked value, Python's)
  let named = self.inner.owner.label()
  return [nil, nil]

# two pointers compared, by address
proc within(start: ptr uint8, at: ptr cuchar, stop: ptr uint8): bool =
  return start <= at and at < stop

# one of C's enums compared with a Python object
type Shade = enum
  DARK = 1
  LIGHT = 2

proc shaded(shade: Shade, wanted: PyInt, limit: PyObject, at: ptr uint8): bool =
  if at == nil:
    return false
  return shade == wanted or shade < limit or wanted >= shade

# inside `if x of Kid:` a variable of a class above `Kid` is a `Kid`: its
# fields are read and its procs found as of one
type Kid* = ref object of Item
  extra: cint
  shown*: bool

proc bump(self: Kid) =
  self.extra += 1

proc grown(x: Item, y: Item): cint =
  if x of Kid:
    if x.shown:
      x.bump()
    return x.extra
  elif y of Kid and y.shown:
    y.bump()
  var z = y
  if z of Kid:
    # (not where the branch assigns to it)
    z = x
  return 0

# `echo` joins its arguments with nothing; a space a literal gives at every
# gap is left to `print`
proc say(x, y: cint) =
  echo "Hi"
  echo "Hi", " There"
  echo "Hi ", x
  echo x, " is"
  echo x, " ", y
  echo x, " and ", y, " end"
  echo "a ", x, y
  echo x, " "
  echo x, "  ", y
