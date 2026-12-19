## A proc whose result is an array: C returns it in a struct of it, as
## Nim's C passes it back, and a `def` proc's is a list (a str of chars)

type Dir = enum North, East, South

proc triple(x: int): array[3, int] =
  result[0] = x
  result[2] = x * 2

proc byDir(x: int): array[Dir, float] =
  if x < 0: raise newException(ValueError, "negative")
  result[East] = float(x) / 2

proc early(x: int): array[2, uint8] =
  if x > 0: return [1'u8, 2]
  result[1] = 7

proc pair[T](x: T): array[2, T] = [x, x]

type Grid = array[2, array[2, int16]]
proc grid(k: int16): Grid =
  result[1][0] = k

proc summed*(x: int): int {.def.} =
  let a = triple(x)
  var b = triple(1)
  b = triple(x + 1)
  a[0] + a[2] + triple(1)[2] + b[0]

proc half*(x: int): float {.def.} = byDir(x)[East]

proc earlyOf*(x: int): int {.def.} = int(early(x)[1])

proc paired*(x: float): float {.def.} = pair(x)[1] + float(pair(3'i32)[0])

proc gridAt*(k: int): int {.def.} = int(grid(int16(k))[1][0])

proc nested*(x: int): int {.def.} =
  proc inner(): array[2, int] = [x, x + 1]
  inner()[1]

proc listed*(x: int): array[3, int] {.def.} = triple(x)

proc named*(): array[4, char] {.def.} = ['h', 'i', '\0', 'x']

type Shape* = ref object of RootObj
  side: int

proc newShape*(side: int): Shape {.def.} =
  result = Shape()
  result.side = side

method sides*(self: Shape): array[2, int] {.base.} = [self.side, self.side * 2]

proc sidesOf*(s: Shape): int {.def.} = s.sides()[1]
