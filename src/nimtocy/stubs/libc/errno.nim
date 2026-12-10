## For `nimtocy --check` only: what Cython's `libc.errno` declares, as the Nim
## checker needs it. Nothing here is translated.

var errno*: cint

const
  EPERM* = cint(1)
  ENOENT* = cint(2)
  EINTR* = cint(4)
  EIO* = cint(5)
  EBADF* = cint(9)
  EAGAIN* = cint(11)
  ENOMEM* = cint(12)
  EACCES* = cint(13)
  EEXIST* = cint(17)
  EINVAL* = cint(22)
  ENOSPC* = cint(28)
  EPIPE* = cint(32)
  EDOM* = cint(33)
  ERANGE* = cint(34)
  ENOSYS* = cint(38)
  ETIMEDOUT* = cint(110)
    ## (The values are Linux's; only their type matters to the checker.)
