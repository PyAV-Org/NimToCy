## For `nimext --check` only: what Cython's `libc.stdint` declares, as the Nim
## checker needs it. Nothing here is translated.

import nimext/prelude
export int8_t, int16_t, int32_t, int64_t, uint8_t, uint16_t, uint32_t,
  uint64_t, intptr_t, uintptr_t, intmax_t, uintmax_t
  # (known without this import, too)

const
  INT8_MIN* = low(int8)
  INT8_MAX* = high(int8)
  UINT8_MAX* = high(uint8)
  INT16_MIN* = low(int16)
  INT16_MAX* = high(int16)
  UINT16_MAX* = high(uint16)
  INT32_MIN* = low(int32)
  INT32_MAX* = high(int32)
  UINT32_MAX* = high(uint32)
  INT64_MIN* = low(int64)
  INT64_MAX* = high(int64)
  UINT64_MAX* = high(uint64)
  PTRDIFF_MIN* = low(int)
  PTRDIFF_MAX* = high(int)
  SIZE_MAX* = high(uint)
