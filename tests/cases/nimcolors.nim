## `std/colors`, compiled from its Nim: what each proc gives is what
## native Nim gives (see nimcolors_check.py).

import std/[colors]

proc basics*(a: seq[int], s: seq[string]): seq[string] {.def.} =
  result.add $rgb(1, 2, 3) & $parseColor("#0a0b0c") & $parseColor("Red") & $colBlue & $extractRGB(colGold)
  result.add $(colRed + colBlue) & $(colWhite - colRed) & $intensity(colGray, 0.5) & $isColor("navy") & $isColor("nope") & $(colRed == rgb(255, 0, 0))
  result.add $parseColor("aliceBlue") & $colAliceBlue.extractRGB.r & $rgb(a[0], a[1], a[2]) & $(colRed.int)

proc bad*(name: string): string {.def.} =
  try: result = $parseColor(name)
  except ValueError as e: result = e.msg

proc mixed*(): string {.def.} =
  proc myMix(x, y: int): int = (x + y) div 2
  $mix(colRed, colBlue, myMix)
