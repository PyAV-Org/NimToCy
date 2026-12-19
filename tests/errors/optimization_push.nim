## A pushed `optimization`: Nim ignores it (its level is the build's, and
## nimc's the module's C file's, set by the statement).

{.push optimization: speed.}
proc f*(x: int): int {.def.} = x * 2
{.pop.}
