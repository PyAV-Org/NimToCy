## Imports its neighbour by `./name`, and a folder's by `./dir/name`.
import ./rel_base
import ./rel/more

proc plusTwo*(x: int): int = plusOne(plusOne(x))
proc times3*(x: int): int = tripled(x)
