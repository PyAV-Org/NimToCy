## Nim's `std/monotimes`, compiled from its Nim: each system's clock; and
## `std/times`' `Duration`, which it gives

import std/[monotimes, times]

proc ticksNow*(): int64 {.def.} = getMonoTime().ticks

proc ordered*(): bool {.def.} =
  let a = getMonoTime()
  a <= getMonoTime()

proc shown*(): string {.def.} = $getMonoTime()

proc later(t: MonoTime): MonoTime = t

proc kept*(): bool {.def.} =
  let t = getMonoTime()
  later(t) == t

var started: MonoTime

proc start*() {.def.} = started = getMonoTime()

proc sinceStart*(): int64 {.def.} = (getMonoTime() - started).inMilliseconds

proc shifted*(): bool {.def.} =
  let a = getMonoTime()
  let b = a + initDuration(milliseconds = 5)
  b - a == initDuration(milliseconds = 5) and b - initDuration(milliseconds = 5) == a and
    (b - a).inMicroseconds == 5000

proc durText*(s, ms: int): string {.def.} = $initDuration(seconds = s, milliseconds = ms)

proc unixNow*(): int64 {.def.} = getTime().toUnix
