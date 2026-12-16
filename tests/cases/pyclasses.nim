## Python classes: `{.pyclass.}`, classes of Python's own, whose fields
## are attributes.

type
  Point* {.pyclass.} = ref object
    x: cdouble
    y: cdouble
    name: PyStr

proc norm2(self: Point): cdouble = self.x * self.x + self.y * self.y

proc moved(self: Point; dx: cdouble): Point =
  result = Point(self.x + dx, self.y, self.name)

proc `=repr`(self: Point): PyStr = "Point(" & self.name & ")"

type
  Tally* {.pyclass.} = ref object
    count: int

proc `=init`(self: Tally; start: int = 0) =
  self.count = start

proc bump(self: Tally): int =
  self.count += 1
  self.count

proc far*(p: Point): bool {.def.} = p.norm2() > 100.0

proc twice*(t: Tally): int {.def.} =
  discard t.bump()
  t.bump()

proc isPoint*(x: PyObject): bool {.def.} = x of Point

proc origin*(): Point {.def.} = Point(0.0, 0.0, "o")

type Badge* {.pyclass.} = ref object of ValueError
  code: int

proc `=init`(self: Badge; code: int) =
  self.code = code

proc check*(code: int): int {.def.} =
  if code > 9:
    raise Badge(code)
  code
