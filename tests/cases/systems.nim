## A `when` of the system: each system's branch, in one C

when defined(windows):
  proc sysTicks(): int64 =
    proc GetTickCount64(): uint64 {.importc, header: "<windows.h>".}
    int64(GetTickCount64())
elif defined(macosx):
  proc mach_absolute_time(): uint64 {.importc, header: "<mach/mach_time.h>".}
  proc sysTicks(): int64 = int64(mach_absolute_time())
else:
  proc sysTicks(): int64 = 1

proc systemName*(): PyStr {.def.} =
  when defined(windows): "windows"
  elif defined(macosx): "macos"
  else: "other"

proc ticking*(): bool {.def.} = sysTicks() > 0

proc posixish*(): bool {.def.} =
  when defined(posix): true else: false
