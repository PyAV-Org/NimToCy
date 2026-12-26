## A proc that the source declares before its body: the checker gives
## every proc one forward declaration, with that one's pragmas too.

type Counter = object
  n: int

proc later(c: var Counter; by: int): int
proc shown(c: Counter): string

proc first*(n: int): PyStr {.def.} =
  var c = Counter(n: n)
  discard c.later(2)
  c.shown

proc later(c: var Counter; by: int): int =
  c.n += by
  result = c.n

proc shown(c: Counter): string = "Counter(" & $c.n & ")"

proc cdist(a, b: cint): cint {.cdecl.}
proc viaCdecl*(a, b: int): int {.def.} = int(cdist(cint(a), cint(b)))
proc cdist(a, b: cint): cint {.cdecl.} = abs(a - b)

# (a declaration's pragma, which the body's has not; and a proc handed on
# as a value, which the checker makes C's)
proc quiet(x: int): int {.noSideEffect.}
proc viaQuiet*(x: int): int {.def.} = quiet(x)
proc quiet(x: int): int = x * 2

proc handed(x: cint): cint
proc viaHanded*(x: int): int {.def.} =
  let f: proc (x: cint): cint {.cdecl.} = handed
  int(f(cint(x)))
proc handed(x: cint): cint = x + 1

# A proc declared here whose body is in a file included below, and one
# that the file declares, whose body is here after it: each has the one
# declaration. A proc of the included file is the module's own.
type Weighed = ref object
  w: int

proc partTwice(k: int): int
proc partWeight(c: Weighed): int

proc beforePart*(k: int): int {.def.} = partTwice(k) + 1

include parts/forwards_part

proc laterInModule(k: int): int = k + 10

proc weighed*(w: int): int {.def.} = partWeight(Weighed(w: w))

# A variable named as a proc is: a `string`, a number or a `str` is no
# object to call, and the proc of that name is called, as in Nim.
type Box = object
  n: int

proc text(b: Box; k: int): string = $(b.n + k)
proc count(k: int): int = k * 2
proc flag(k: int): bool = k > 2
proc name(b: Box): string = "box" & $b.n

proc hiddenBy*(n: int): PyStr {.def.} =
  let b = Box(n: n)
  let text = "t"
  let count = 5
  let flag = true
  let name = "lit"
  text & b.text(1) & $count & $count(3) & $flag & $flag(n) & name & b.name

proc hiddenParam(b: Box; text: string; count: int): string =
  text & b.text(count) & $count(count)

proc hiddenIn*(n: int): string {.def.} = hiddenParam(Box(n: n), "p", 2)

proc calledObject*(f: PyObject; x: PyObject): PyObject {.def.} =
  let g = f
  g(x, x)
