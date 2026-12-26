## A part of forwards.nim, which includes it after its types: procs that
## the module declares before, and one of the module's that this declares.

proc laterInModule(k: int): int

proc partTwice(k: int): int = laterInModule(k) * 2

proc partWeight(c: Weighed): int = c.w + partTwice(1)

proc partShown*(k: int): PyStr {.def.} =
  "part " & $partTwice(k)
