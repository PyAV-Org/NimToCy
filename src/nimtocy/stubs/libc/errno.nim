## For `nimtocy --check` only: what Cython's `libc.errno` declares, as the Nim
## checker needs it. Nothing here is translated.

var errno*: cint

# (C's: each platform has its own values, which a back end must not fold)
let
  EPERM* {.importc, header: "<errno.h>".}: cint
  ENOENT* {.importc, header: "<errno.h>".}: cint
  EINTR* {.importc, header: "<errno.h>".}: cint
  EIO* {.importc, header: "<errno.h>".}: cint
  EBADF* {.importc, header: "<errno.h>".}: cint
  EAGAIN* {.importc, header: "<errno.h>".}: cint
  ENOMEM* {.importc, header: "<errno.h>".}: cint
  EACCES* {.importc, header: "<errno.h>".}: cint
  EEXIST* {.importc, header: "<errno.h>".}: cint
  EINVAL* {.importc, header: "<errno.h>".}: cint
  ENOSPC* {.importc, header: "<errno.h>".}: cint
  EPIPE* {.importc, header: "<errno.h>".}: cint
  EDOM* {.importc, header: "<errno.h>".}: cint
  ERANGE* {.importc, header: "<errno.h>".}: cint
  ENOSYS* {.importc, header: "<errno.h>".}: cint
  ETIMEDOUT* {.importc, header: "<errno.h>".}: cint
