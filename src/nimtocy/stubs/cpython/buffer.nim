## For `nimtocy --check` only: what Cython's `cpython.buffer` declares, as the Nim
## checker needs it. Nothing here is translated.

type Py_buffer* = object
  buf*: pointer
  obj*: PyObject
  len*: Py_ssize_t
  itemsize*: Py_ssize_t
  readonly*: cint
  ndim*: cint
  format*: ptr cchar
  shape*: ptr Py_ssize_t
  strides*: ptr Py_ssize_t
  suboffsets*: ptr Py_ssize_t
  internal*: pointer

const
  PyBUF_SIMPLE* = cint(0)
  PyBUF_WRITABLE* = cint(0x0001)
  PyBUF_FORMAT* = cint(0x0004)
  PyBUF_ND* = cint(0x0008)
  PyBUF_STRIDES* = cint(0x0018)
  PyBUF_C_CONTIGUOUS* = cint(0x0038)
  PyBUF_F_CONTIGUOUS* = cint(0x0058)
  PyBUF_ANY_CONTIGUOUS* = cint(0x0098)
  PyBUF_INDIRECT* = cint(0x0118)
  PyBUF_CONTIG* = cint(0x0009)
  PyBUF_CONTIG_RO* = cint(0x0008)
  PyBUF_STRIDED* = cint(0x0019)
  PyBUF_STRIDED_RO* = cint(0x0018)
  PyBUF_RECORDS* = cint(0x001d)
  PyBUF_RECORDS_RO* = cint(0x001c)
  PyBUF_FULL* = cint(0x011d)
  PyBUF_FULL_RO* = cint(0x011c)
  PyBUF_READ* = cint(0x100)
  PyBUF_WRITE* = cint(0x200)

proc PyObject_CheckBuffer*(o: PyObject): bool = discard
proc PyObject_GetBuffer*(o: PyObject; view: ptr Py_buffer;
                         flags: cint): cint {.discardable.} = discard
proc PyBuffer_Release*(view: ptr Py_buffer) = discard
proc PyBuffer_FillInfo*(view: ptr Py_buffer; o: PyObject; buf: pointer;
                        len: Py_ssize_t; readonly, flags: cint): cint {.
                        discardable.} = discard
proc PyBuffer_IsContiguous*(view: ptr Py_buffer; order: cchar): bool = discard
