## Generators and Nim closures: Stage 4 of nimext.

import std/[algorithm, strutils, tables]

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

# Closures in closures: each proc that shares a variable has an env of its
# own, which leads to the env of the proc around it.

proc adderOf*(k: int): int {.def.} =
  ## a lambda in a lambda, each of its own proc's variable and the top's
  let make = proc (a: int): (proc (b: int): int) =
    let mid = a * 10
    result = proc (b: int): int = k + mid + b
  let f = make(2)
  let g = make(3)
  f(1) * 1000 + g(1)

proc counters*(n: int): int {.def.} =
  ## each call of the outer closure has its own variable
  var calls = 0
  proc counter(start: int): (proc (): int) =
    var at = start
    calls += 1
    result = proc (): int =
      at += 1
      calls += 1
      at
  let a = counter(10)
  let b = counter(100)
  for i in 0 ..< n:
    discard a()
  a() * 10000 + b() * 10 + calls

proc threeDeep*(x: int): int {.def.} =
  var total = x
  proc one(a: int): int =
    var mine = a
    proc two(b: int): int =
      proc three(c: int): int =
        total += c
        mine += c
        total + mine + b
      three(b) + three(1)
    two(a) + mine
  one(2)

proc passes*(x: int): int {.def.} =
  ## the middle proc shares nothing of its own
  var seen = 0
  proc outer(a: int): int =
    apply(proc (y: int): int =
      seen += 1
      y + x, a)
  outer(5) * 10 + seen

proc sibling*(x: int): int {.def.} =
  var acc = x
  proc bump(by: int) =
    acc += by
  proc run(n: int) =
    let twice = proc () =
      bump(n)
      bump(n)
    twice()
  run(3)
  acc

proc texts*(s: PyStr): PyStr {.def.} =
  var parts: seq[string]
  proc outer(prefix: string) =
    var count = 0
    let put = proc (t: string) =
      count += 1
      parts.add prefix & t & $count
    put("a")
    put("b")
  outer("x")
  outer("y")
  parts.join(",") & s

proc held*(o: PyObject): PyList {.def.} =
  var log = PyList()
  proc outer(tag: PyObject): (proc (v: PyObject)) =
    let mine = tag
    result = proc (v: PyObject) =
      log.add mine
      log.add v
  let f = outer(o)
  f(1)
  f(2)
  log

proc recursive*(n: int): int {.def.} =
  ## a proc in a nested proc that calls itself, and the proc it is in
  var steps = 0
  proc walk(depth: int): int =
    var local = depth
    proc down(k: int): int =
      steps += 1
      if k <= 0: local
      else: down(k - 1) + (if k == depth and depth > 1: walk(depth - 1) else: 0)
    down(depth)
  walk(n) * 100 + steps

proc guardedDeep*(x: int): int {.def.} =
  ## an exception of a closure in a closure goes through both
  let limit = 5
  proc outer(a: int): int =
    let check = proc (y: int): int =
      if y > limit:
        raise ValueError("too deep")
      y + a
    check(a) + check(a + 1)
  outer(x)

type Holder* = ref object of RootObj
  base: int

proc `=init`(self: Holder; base: int) =
  self.base = base

proc viaMethod*(self: Holder; x: int): int {.def.} =
  proc outer(a: int): int =
    let inner = proc (b: int): int = self.base + a + b + x
    inner(1) + inner(2)
  outer(10)

proc twiceOf[T](x: T; f: proc (a: T): T): T =
  proc outer(a: T): T =
    let again = proc (b: T): T = f(f(b))
    again(a)
  outer(x)

proc generic*(x: int): int {.def.} =
  let k = 3
  twiceOf(x, proc (a: int): int = a * k)

proc shadowed*(x: int): int {.def.} =
  ## the same name at each depth: each its own
  var v = x
  proc outer(): int =
    var v = 10
    let inner = proc (): int =
      var v = 100
      v += 1
      v
    v += inner()
    v
  v += outer()
  v

proc paramsKept*(a: int; s: PyStr): PyStr {.def.} =
  ## a nested proc's own parameters, which the proc in it shares
  proc outer(n: int; text: string; o: PyStr): (proc (): PyStr) =
    result = proc (): PyStr =
      var t = text
      for i in 0 ..< n: t.add "!"
      o & t
  let f = outer(a, "x", s)
  let g = outer(a + 1, "y", s)
  f() & g()

# Nested procs that use nothing of the procs around them: no closures, but
# plain functions, as Nim has them.

proc applyPlain(f: proc (x: int): int {.nimcall.}; x: int): int = f(x) + f(1)

proc viaSibling*(x: int): int {.def.} =
  ## a proc that only calls a closure beside it is one too, as a value
  var acc = x
  proc bump(by: int): int =
    acc += by
    acc
  let twice = proc (by: int): int = bump(by) + bump(by)
  let held = twice
  held(2) + apply(twice, 1)

proc plainOnes*(x: int): int {.def.} =
  ## nested procs that use nothing around them: plain functions
  proc double(a: int): int = a * 2
  let triple = proc (a: int): int = a * 3
  let f = double
  apply(double, x) + apply(triple, x) + applyPlain(double, x) +
    applyPlain(triple, x) + f(x) + apply(proc (a: int): int = a + 100, x)

proc plainWithInner*(x: int): int {.def.} =
  ## a plain nested proc whose own variable a closure in it shares
  proc outer(a: int): int =
    var mine = a
    let add = proc (b: int): int =
      mine += b
      mine
    add(1) + add(2)
  let o = outer
  o(x) + outer(0)

proc sortedBy*(xs: PyList): PyList {.def.} =
  var s: seq[int]
  for x in xs: s.add int(x)
  proc desc(a, b: int): int = cmp(b, a)
  s.sort(desc)
  result = PyList()
  for v in s: result.add v

proc plainRaises*(x: int): int {.def.} =
  ## a plain nested proc of no result that raises
  proc check(v: int) =
    if v > 5: raise ValueError("plain too big")
  check(x)
  let c = check
  c(x + 1)
  x

proc closureResult*(k: int): int {.def.} =
  ## a plain lambda where a closure is the result's type
  proc make(): (proc (a: int): int) =
    result = proc (a: int): int = a + 1
  proc make2(): (proc (a: int): int) =
    result = proc (a: int): int = a + k
  make()(1) * 100 + make2()(1)

# A loop's variable that a closure shares: one variable of the proc's, as
# Nim has it, which each turn of the loop gives its value.

proc ranged*(): seq[int] {.def.} =
  var fs: seq[proc(): int]
  var got: seq[int]
  for i in 0 .. 2:
    let f = proc(): int = i * 10
    got.add f()
    fs.add f
  for f in fs: got.add f()
  got

proc paired*(): seq[string] {.def.} =
  var fs: seq[proc(): string]
  var got: seq[string]
  let names = @["x", "yy", "zzz"]
  for i, s in names:
    proc show(): string = s & $i
    got.add show()
    fs.add show
  for f in fs: got.add f()
  got

proc tabled*(): seq[string] {.def.} =
  var got: seq[string]
  let tb = {"a": 1}.toTable
  for k, v in tb:
    let f = proc(): string = k & $v
    got.add f()
  for ch in "xy":
    let f = proc(): string = $ch & "!"
    got.add f()
  got

proc objects*(xs: PyList): PyList {.def.} =
  ## Python's items, each the env's own while its turn lasts (and the last
  ## one's after)
  var fs: seq[proc(): PyObject]
  let got = PyList()
  for x in xs:
    let f = proc(): PyObject = x
    got.add f()
    fs.add f
  for f in fs: got.add f()
  got

proc marked*(mods: seq[string]): seq[string] {.def.} =
  var others = newSeq[seq[string]](mods.len)
  for i, m in mods:
    proc other(name: string) =
      if name.len > 0: others[i].add name & m
    other "a"
    other ""
    other "b"
  for o in others: result.add o.join("+")

proc heldByName*(k: int): int {.def.} =
  ## a closure given by its name where an object is kept
  var fs: seq[proc(): int]
  proc show(): int = k + 1
  fs.add show
  fs[0]()

proc pair(): (int, string) = (3, "ab")

proc unpacked*(o: PyObject): PyList {.def.} =
  let (n, s) = pair()
  var (a, b) = (o, 2)
  let f = proc (): string = s & $n
  let g = proc (): PyObject =
    b += 1
    a
  result = PyList()
  result.add f()
  result.add g()
  result.add b

proc unusedNested*(x: int): int {.def.} =
  ## a nested proc that nothing uses is no code: Nim does not check it
  result = x
  proc unused(k: int) =
    result += k
  proc inner(): int =
    proc alsoUnused() = discard inner()
    x + 1
  result += inner()
