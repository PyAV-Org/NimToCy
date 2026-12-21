## A module that tests the processor it is compiled for: compiled for each
## (amd64, arm64, i386, arm, riscv64), as the systems are, and its C merged under
## `#if`, so each build has its own (see platforms.nim).

const wordSize = when sizeof(int) == 8: 64 else: 32

proc arch*(): string {.def.} =
  when defined(amd64): "amd64"
  elif defined(arm64): "arm64"
  elif defined(i386): "i386"
  elif defined(arm): "arm"
  elif defined(riscv64): "riscv64"
  else: "other"

proc wordBits*(): int {.def.} = wordSize
proc cpuName*(): string {.def.} = hostCPU
proc osName*(): string {.def.} = hostOS
proc maxInt*(): int {.def.} = high(int)
proc pointerBytes*(): int {.def.} = sizeof(pointer)
