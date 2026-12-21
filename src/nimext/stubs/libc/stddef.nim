## For `nimext --check` only: what Cython's `libc.stddef` declares, as the Nim
## checker needs it. Nothing here is translated.

import nimext/cy
export ptrdiff_t, size_t   # (known without this import, too)

type wchar_t* = cint
