## For `nimtocy --check` only: what Cython's `cpython` declares, as the Nim
## checker needs it. Nothing here is translated.

import cpython/[`ref`, buffer, bytes, exc, pycapsule, unicode]
export `ref`, buffer, bytes, exc, pycapsule, unicode
