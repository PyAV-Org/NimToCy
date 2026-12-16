## Extension types: fields, construction, procs that dispatch statically,
## def methods, the fields Python sees, the objects a type holds, and the
## hooks that make and end it.

type
  Counter* = ref object of RootObj
    count {.readonly.}: cint
    step {.public.}: cdouble
    label {.public.}: PyStr
    hidden: cint
    items: PyList

var made: cint = 0
var ended: cint = 0

proc `=cinit`(self: Counter) =
  self.step = 1.0
  self.label = "counter"
  self.items = PyList()
  made += 1

proc `=destroy`(self: Counter) =
  ended += 1

proc bump(self: Counter): cint =
  self.count += 1
  self.items.add self.count
  self.count

proc tick*(self: Counter; times: cint = 1): cint {.def.} =
  for i in 0 ..< times:
    discard self.bump()
  self.count

proc seen*(self: Counter): PyList {.def.} = self.items

proc hold*(self: Counter; x: PyObject) {.def.} =
  self.items.add x

proc scaled*(self: Counter): cdouble {.def.} = cdouble(self.count) * self.step

proc fresh*(label: PyStr): Counter {.def.} =
  result = Counter()
  result.label = label

proc total*(cs: PyListOf[Counter]): cint {.def.} =
  for c in cs:
    result += c.count

proc isCounter*(x: PyObject): bool {.def.} = x of Counter

proc lives*(): cint {.def.} = made - ended
