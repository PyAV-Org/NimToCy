## For `nimtocy --check` only: what Cython's `libc.stdlib` declares, as the Nim
## checker needs it. Nothing here is translated.

proc malloc*(size: csize_t): pointer = discard
proc calloc*(count, size: csize_t): pointer = discard
proc realloc*(p: pointer; size: csize_t): pointer = discard
proc free*(p: pointer) = discard
proc abort*() = discard
proc exit*(status: cint) = discard
proc getenv*(name: cstring): cstring = discard
proc atoi*(s: cstring): cint = discard
proc atol*(s: cstring): clong = discard
proc atof*(s: cstring): cdouble = discard
proc strtol*(s: cstring; endp: ptr cstring; base: cint): clong = discard
proc strtoll*(s: cstring; endp: ptr cstring; base: cint): clonglong = discard
proc strtoul*(s: cstring; endp: ptr cstring; base: cint): culong = discard
proc strtod*(s: cstring; endp: ptr cstring): cdouble = discard
proc abs*(x: cint): cint = discard
proc labs*(x: clong): clong = discard
