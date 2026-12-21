# A field of a class type that is not `OrNone[T]` must be assigned where
# the object is made: after `new(C)` (which runs `=cinit`), in `=cinit` or
# `=init` of a class Python can make, and before the object is used, as
# the helper procs it is handed to, followed, use it.

type
  Inner* = ref object of RootObj
    n*: int
  Made* {.noPythonNew.} = ref object of RootObj
    inner*: Inner
    raw: int
  Sub* {.noPythonNew.} = ref object of Made
  Cin* = ref object of RootObj
    inner: Inner
  Ini* {.final.} = ref object of RootObj
    inner: Inner
  Bare* = ref object of RootObj
    inner: Inner
  Opt* = ref object of RootObj
    inner: OrNone[Inner]
  Half* {.final.} = ref object of RootObj
    inner: Inner

proc `=cinit`(self: Cin) = self.inner = Inner()
proc `=init`(self: Ini; flag: bool) {.def.} =
  if flag: self.inner = Inner()
  else: self.inner = Inner()
proc `=init`(self: Half; flag: bool) {.def.} =
  if flag: self.inner = Inner()
proc helper(m: Made) = discard

proc good*(sub: bool): Made =                      # fine: both branches, then the field
  if sub: result = new(Sub)
  else: result = new(Made)
  result.raw = 1
  result.inner = Inner()

proc early*(): Made =                              # error: returned before inner
  result = new(Made)
  result.raw = 2

proc usedFirst*(): Made =                          # error: passed on before inner
  result = new(Made)
  helper(result)
  result.inner = Inner()

proc readFirst*(): int =                           # error: inner read before assigned
  let m = new(Made)
  result = m.inner.n

proc otherRead*(): Made =                          # fine: raw is no class field
  result = new(Made)
  result.raw = result.raw + 1
  result.inner = Inner()

proc viaReturn*(x: bool): Made =                   # error: the early return
  result = new(Made)
  if x: return
  result.inner = Inner()

proc raises*(x: bool): Made =                      # fine: a raise leaves no object
  result = new(Made)
  if x: raise newException(ValueError, "no")
  result.inner = Inner()

proc fill(m: Made) = m.inner = Inner()
proc fillHalf(m: Made; x: bool) =
  if x: m.inner = Inner()
proc readsFirst(m: Made) =
  discard m.inner.n
  m.inner = Inner()

proc viaHelper*(): Made =                          # fine: fill assigns it
  result = new(Made)
  fill(result)

proc viaHalf*(x: bool): Made =                     # error: fillHalf may not
  result = new(Made)
  result.fillHalf(x)

proc viaReader*(): Made =                          # error: readsFirst reads it first
  result = new(Made)
  readsFirst(result)

type Open* = ref object of RootObj                 # error: a subclass may skip =init
  inner: Inner
proc `=init`(self: Open) {.def.} = self.inner = Inner()

type OpenCin* = ref object of RootObj              # fine: =cinit always runs
  inner: Inner
proc `=cinit`(self: OpenCin) = self.inner = Inner()
proc `=init`(self: OpenCin) {.def.} = discard

# `C(f: v)` names the fields it assigns: one that it leaves out is assigned
# after, as `new(C)`'s, when a variable takes the object.
proc named*(): Made = Made(raw: 1, inner: Inner())  # fine: it names inner
proc namedLater*(): Made =                         # fine: assigned after
  result = Made(raw: 1)
  result.inner = Inner()
proc namedHalf*(): Made =                          # error: never assigned
  result = Made(raw: 1)
proc namedNil*(): Made = Made(inner: nil)          # error: nil
