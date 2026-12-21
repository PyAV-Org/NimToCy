## Python's classes, for the Nim checker: the object types, and the
## exception classes that Nim has no type for. `prelude.nim` exports them, and
## declares the call that makes an instance (`PyDict(pairs)`,
## `TypeError("...")`): a module cannot declare a type and a proc of one name.
##
## Nim's own `ValueError`, `KeyError`, `OSError`, `IOError`, `EOFError`,
## `IndexError`, `OverflowError`, `AssertionError`, `ArithmeticError` and
## `FloatingPointError` stand for Python's.

type
  PyObject* = ref object of RootObj  ## any Python object (`object`)
  PyDict* = ref object of PyObject
  PyList* = ref object of PyObject
  PyTuple* = ref object of PyObject
  PySet* = ref object of PyObject
  PyBytes* = ref object of PyObject
  PyStr* = ref object of PyObject
    ## Python's `str`. (Nim's `string` is Nim's own: UTF-8 bytes, a value.)
  PyInt* = ref object of PyObject
  PyFloat* = ref object of PyObject
  PyBool* = ref object of PyObject
  PySlice* = ref object of PyObject   ## `slice`, as `isinstance` tests it
  PyByteArray* = ref object of PyObject   ## `bytearray`, as `isinstance` tests it
  Bytearray* = PyByteArray
    ## the type `bytearray`, as the checker writes it (of the same length, so
    ## that its errors' columns are the source's)
  PyDyn* = ref object of PyObject
    ## what a Python object's attribute, item or call gives: any object,
    ## taken for whatever class is expected of it

  BaseException* = Exception
  TypeError* = object of CatchableError
  AttributeError* = object of CatchableError
  BufferError* = object of CatchableError
  ImportError* = object of CatchableError
  ModuleNotFoundError* = object of ImportError
  LookupError* = object of CatchableError
  MemoryError* = object of CatchableError
  NameError* = object of CatchableError
  ReferenceError* = object of CatchableError
  RuntimeError* = object of CatchableError
  NotImplementedError* = object of RuntimeError
  RecursionError* = object of RuntimeError
  StopIteration* = object of CatchableError
  StopAsyncIteration* = object of CatchableError
  SystemError* = object of CatchableError
  SystemExit* = object of CatchableError
  KeyboardInterrupt* = object of CatchableError
  GeneratorExit* = object of CatchableError
  ZeroDivisionError* = object of CatchableError
  UnicodeError* = object of ValueError
  UnicodeDecodeError* = object of UnicodeError
  UnicodeEncodeError* = object of UnicodeError

  BlockingIOError* = object of OSError
  ChildProcessError* = object of OSError
  ConnectionError* = object of OSError
  BrokenPipeError* = object of ConnectionError
  ConnectionAbortedError* = object of ConnectionError
  ConnectionRefusedError* = object of ConnectionError
  ConnectionResetError* = object of ConnectionError
  FileExistsError* = object of OSError
  FileNotFoundError* = object of OSError
  InterruptedError* = object of OSError
  IsADirectoryError* = object of OSError
  NotADirectoryError* = object of OSError
  PermissionError* = object of OSError
  ProcessLookupError* = object of OSError
  TimeoutError* = object of OSError

  Warning* = object of CatchableError
  UserWarning* = object of Warning
  DeprecationWarning* = object of Warning
  PendingDeprecationWarning* = object of Warning
  RuntimeWarning* = object of Warning
  SyntaxWarning* = object of Warning
  FutureWarning* = object of Warning
  ImportWarning* = object of Warning
  UnicodeWarning* = object of Warning
  BytesWarning* = object of Warning
  ResourceWarning* = object of Warning
