import "."/[ring_x, consts]
import ./extra except nothing

when defined(nimextNever):
  import ./missing
else:
  import ./ring_x
  from ./more import five

const yval* = three * 2 + five - 5
const nothing = seven

template yx*(a: int): int = xy(a) + 1
