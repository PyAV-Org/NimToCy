## For `nimtocy --check` only: what Cython's `libc.stdio` declares, as the Nim
## checker needs it. Nothing here is translated.

type FILE* = object

var stdin*, stdout*, stderr*: ptr FILE

proc printf*(format: cstring): cint {.varargs, discardable, importc, nodecl.}
proc fprintf*(stream: ptr FILE; format: cstring): cint {.varargs, discardable,
  importc, nodecl.}
proc snprintf*(buf: ptr cchar; n: csize_t; format: cstring): cint {.varargs,
  discardable, importc, nodecl.}
proc puts*(s: cstring): cint {.discardable.} = discard
proc fputs*(s: cstring; stream: ptr FILE): cint {.discardable.} = discard
proc fopen*(path, mode: cstring): ptr FILE = discard
proc fclose*(stream: ptr FILE): cint {.discardable.} = discard
proc fflush*(stream: ptr FILE): cint {.discardable.} = discard
proc fread*(p: pointer; size, count: csize_t; stream: ptr FILE): csize_t = discard
proc fwrite*(p: pointer; size, count: csize_t; stream: ptr FILE): csize_t {.discardable.} = discard
