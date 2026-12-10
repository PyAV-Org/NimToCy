const Limit = 3

proc f(): int {.def.} =
  when declared(g): 1 else: 2

when Limit + 1:
  discard

when Limit > missing:
  discard
