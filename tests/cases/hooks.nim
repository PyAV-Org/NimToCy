## Attribute hooks, descriptors, `pow` and reflected operators, weak
## references, the buffer protocol, and a class's flags: `{.final.}` and
## `{.noGcClear.}`.

type
  Echo* = ref object of RootObj
    hits {.readonly.}: int
    store: PyDict

proc `=cinit`(self: Echo) =
  self.store = PyDict()

proc `=getattr`(self: Echo; name: PyStr): PyObject =
  self.hits += 1
  if name == "missing":
    raise AttributeError(name)
  return name & "!"

proc `=setattr`(self: Echo; name: PyStr; value: PyObject) =
  self.store[name] = value

proc `=delattr`(self: Echo; name: PyStr) =
  discard self.store.pop(name)

proc stored*(e: Echo): PyDict {.def.} = e.store

type Doubler* = ref object of RootObj
  seen {.readonly.}: int

proc `=get`(self: Doubler; inst: PyObject; owner: PyObject): PyObject =
  if inst == nil:
    return self
  self.seen += 1
  return inst.base * 2

proc `=set`(self: Doubler; inst: PyObject; value: PyObject) =
  inst.raw = value

proc `=delete`(self: Doubler; inst: PyObject) =
  inst.raw = nil

type Num* = ref object of RootObj
  v {.readonly.}: int

proc `=init`(self: Num; v: int) =
  self.v = v

proc `=pow`(self: Num; e: int): int =
  result = 1
  for _ in 0 ..< e:
    result *= self.v

proc `=rpow`(self: Num; base: int): int =
  result = 1
  for _ in 0 ..< self.v:
    result *= base

proc `=radd`(self: Num; other: int): int = other + self.v

proc `=isub`(self: Num; other: int): Num =
  self.v -= other
  self

type Cell* {.final.} = ref object of RootObj
  value {.public.}: int
  `=weakref`: PyObject

method get(self: Cell): int {.cpdef.} = self.value

type Keeper* {.noGcClear.} = ref object of RootObj
  items: PyTuple
  loop: PyList

var drained: int = 0

proc `=destroy`(self: Keeper) =
  drained += len(self.items)

proc keeperCycle*() {.def.} =
  ## (a cycle that only the GC frees: its `=destroy` still has `items`)
  var k = Keeper()
  k.items = (1, 2)
  k.loop = PyList()
  k.loop.add k

type KidKeeper* = ref object of Keeper
  ## (not {.noGcClear.} itself: the GC clears `extra`, and so breaks the
  ## cycle, but leaves `items`, its base's)
  extra: PyList

proc kidKeeperCycle*() {.def.} =
  var k = KidKeeper()
  k.items = (1, 2, 3)
  k.extra = PyList()
  k.extra.add k

proc drainedCount*(): int {.def.} = drained

type Py_buffer {.importc, header: "Python.h".} = object

proc PyBuffer_FillInfo(view: ptr Py_buffer; o: PyObject; buf: pointer; len: int;
                       readonly: cint; flags: cint): cint {.importc, header: "Python.h".}

type Bytes4* = ref object of RootObj
  data: array[4, uint8]
  views {.readonly.}: int

proc `=init`(self: Bytes4; a: uint8) =
  for i in 0 ..< 4:
    self.data[i] = a + uint8(i)

proc `=getbuffer`(self: Bytes4; view: ptr Py_buffer; flags: cint) =
  if (flags and 1) != 0:
    raise BufferError("read-only")
  if PyBuffer_FillInfo(view, self, addr self.data[0], 4, 1, flags) < 0:
    raise BufferError("no buffer")
  self.views += 1

proc `=releasebuffer`(self: Bytes4; view: ptr Py_buffer) =
  self.views -= 1
