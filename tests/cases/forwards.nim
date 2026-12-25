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
