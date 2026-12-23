## Imports by paths relative to this file: `./a`, `"."/a`, `../dir/a`,
## `".."/dir/[a]`, a string's, and `from ../dir/a import`.
import ./rel_base
import "."/rel_more
from ../cases/rel/more import times5, times7
import ".."/cases/rel/[more]
import "./rel/more"
import ../../tests/cases/rel/more
import ./rel/ring_x, ./rel/ring_y

proc run(x: int): int {.def.} =
  plusOne(x) + plusTwo(x) + times3(x) + times5(x) + times7(x) + tripled(x) + five +
    xy(x) + yx(x)
