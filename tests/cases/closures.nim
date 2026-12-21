## Generators and Nim closures: Stage 4 of nimext.

iterator countTo*(n: cint): Iterator[PyInt] {.def.} =
  ## Counts from 0.
  var i: cint = 0
  while i < n:
    yield i
    i += 1

iterator squares*(xs: PyList): Iterator[PyObject] {.def.} =
  for x in xs:
    yield x * x

iterator both*(n: cint; xs: PyList): Iterator[PyObject] {.def.} =
  yieldFrom countTo(n)
  for x in squares(xs):
    yield x

iterator early*(n: cint): Iterator[PyInt] {.def.} =
  for i in 0 ..< n:
    if i == 3:
      return
    yield i

iterator guarded*(xs: PyList; log: PyObject): Iterator[PyObject] {.def.} =
  try:
    for x in xs:
      if x == 0:
        raise ValueError("zero")
      yield 10 div x
  except ValueError:
    yield "zero"
  finally:
    log.append("done")

proc sumGen*(n: cint): int {.def.} =
  for x in countTo(n):
    result += x

type Walker* = ref object of RootObj
  step: int

proc `=init`(self: Walker; step: int) =
  self.step = step

iterator walk*(self: Walker; upto: int): Iterator[PyInt] {.def.} =
  var i = 0
  while i < upto:
    yield i
    i += self.step

proc twiceVia*(k: int; x: int): int {.def.} =
  proc plus(y: int): int = y + k
  plus(plus(x))

proc scaled*(k: int; x: int): int {.def.} =
  let by = proc (y: int): int = y * k
  by(x) + by(1)

proc apply(f: proc (x: int): int; x: int): int = f(x) + f(0)

proc applied*(k: int; x: int): int {.def.} =
  apply(proc (y: int): int = y + k, x)

proc counted*(n: int): int {.def.} =
  var total = 0
  proc bump(x: int) =
    total += x
  for i in 0 ..< n:
    bump(i)
  total

proc collected*(n: int): PyList {.def.} =
  var seen = PyList()
  proc hit(x: PyObject) =
    seen.add x
  for i in 0 ..< n:
    hit(i * i)
  seen

proc lateRead*(): int {.def.} =
  ## (a closure sees what its variable holds when it runs)
  var base = 1
  let get = proc (): int = base
  base = 10
  get()

proc sharedText*(): int {.def.} =
  var text = "a"
  let size = proc (): int = len(text)
  text = "abc"
  size()

proc checkedVia*(x: int): int {.def.} =
  ## (a closure's exception goes through the proc that calls it)
  let limit = 5
  proc capped(y: int): int =
    if y > limit:
      raise ValueError("too big")
    y
  apply(capped, x)
