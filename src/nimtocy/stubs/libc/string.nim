## For `nimtocy --check` only: what Cython's `libc.string` declares, as the Nim
## checker needs it. Nothing here is translated.

proc memcpy*(dest, src: pointer; n: csize_t): pointer {.discardable.} = discard
proc memmove*(dest, src: pointer; n: csize_t): pointer {.discardable.} = discard
proc memset*(dest: pointer; c: cint; n: csize_t): pointer {.discardable.} = discard
proc memcmp*(a, b: pointer; n: csize_t): cint = discard
proc memchr*(s: pointer; c: cint; n: csize_t): pointer = discard
proc strlen*(s: cstring | ptr cchar): csize_t = discard
proc strcmp*(a, b: cstring | ptr cchar): cint = discard
proc strncmp*(a, b: cstring | ptr cchar; n: csize_t): cint = discard
proc strcpy*(dest: ptr cchar; src: cstring | ptr cchar): ptr cchar {.discardable.} = discard
proc strncpy*(dest: ptr cchar; src: cstring | ptr cchar; n: csize_t): ptr cchar {.discardable.} = discard
proc strstr*(s, sub: cstring | ptr cchar): ptr cchar = discard
proc strchr*(s: cstring | ptr cchar; c: cint): ptr cchar = discard
proc strrchr*(s: cstring | ptr cchar; c: cint): ptr cchar = discard
proc strdup*(s: cstring | ptr cchar): ptr cchar = discard
proc strerror*(errnum: cint): ptr cchar = discard
