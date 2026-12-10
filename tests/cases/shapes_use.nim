## Procs of other modules: `s.area()`, `area(s)` and `s.area` call
## `area(s)`, while `s.grow()` is a method of `s`'s class. Both `shapes`
## and `tiles` have a `flush`, as does this module: Nim picks one by its
## argument, and Python gets a name for each.
from shapes import Shape, Square, grow, area, isEmpty, flush, fourcc
from tiles import Tile, flush, twice

proc flush(fd: cint): cint = twice(fd)

proc measure*(s: Square; t: Tile): cint =
  s.grow()
  if s.isEmpty: return 0
  s.flush()
  flush(t)
  return s.area() + area(s) + s.area + flush(cint(1))

proc isMpeg4(tag: cint): bool = tag == fourcc('m', 'p', '4', 'v')
