## For `nimtocy --check` only: what Cython's `cpython.pycapsule` declares, as the Nim
## checker needs it. Nothing here is translated.

type PyCapsule_Destructor* = proc (o: PyObject) {.cdecl.}

proc PyCapsule_New*(p: pointer; name: cstring | ptr cchar;
                    destructor: PyCapsule_Destructor): PyObject = discard
proc PyCapsule_GetPointer*(capsule: PyObject;
                           name: cstring | ptr cchar): pointer = discard
proc PyCapsule_IsValid*(capsule: PyObject;
                        name: cstring | ptr cchar): bool = discard
proc PyCapsule_GetName*(capsule: PyObject): ptr cchar = discard
proc PyCapsule_SetName*(capsule: PyObject;
                        name: cstring | ptr cchar): cint {.discardable.} = discard
proc PyCapsule_SetPointer*(capsule: PyObject; p: pointer): cint {.
  discardable.} = discard
proc PyCapsule_CheckExact*(o: PyObject): bool = discard
