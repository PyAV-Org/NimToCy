## For `nimtocy --check` only: what Cython's `cpython` declares, as the Nim
## checker needs it. Nothing here is translated.

import cpython/[pyref, buffer, bytes, exc, memoryview, pycapsule, unicode]
export pyref, buffer, bytes, exc, memoryview, pycapsule, unicode
