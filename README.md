# NimToCy

Write Cython in Nim syntax. NimToCy parses a `.nim` file with the real Nim compiler parser and emits Cython in **pure-Python mode**:

- `name.py` holds the implementation, using `@cython.cfunc`, `cython.pointer[...]` and similar.
- `name.pxd` holds the C-level declarations: `cdef class` layouts, structs, enums, typedefs and exported signatures.

It is real Nim syntax, but the semantics are Cython's: there is no Nim runtime, `ref object` is a Cython extension type, and memory is Python's (reference counted, and collected by Python's GC). Nim's rules carry over: immutable `let`s, typed C pointers, and checked `{.raises.}` effects, which become `noexcept`. Nim's own checker can check the source too (`--check`).

**Requirements:** Nim 2.2 or later, with its compiler sources (see [Layout](#layout)), and Cython 3 to compile the output.

```sh
nimble build
./nimtocy examples/codec_context.nim          # writes codec_context.py/.pxd
./nimtocy --stdout examples/codec_context.nim # print instead
./nimtocy -o:build --cython src/*.nim         # also run `cython` on the output
./nimtocy -o:build --c src/*.nim              # or write C without Cython, for Python 3.15's abi3t
./nimtocy -o:generated -p:. av include        # whole trees: generated/av/..., generated/include/...
./nimtocy --check -p:examples examples/filters.nim  # type-check with `nim check`
./nimtocy --check:on -p:examples examples/*.nim     # translate and type-check
nimble test
```

Translate a project in one run, by naming its files or directories together: the modules they import are then read once, and one run reports every file's errors. An output file whose content would not change is not rewritten, so Cython and the C compiler rebuild only what did change. The results of compile-time evaluation (`when`, `{.compileTime.}`) are kept in the temp dir between runs; `NIMTOCY_NO_CACHE=1` turns that off.

## Example

```nim
from libav as lib import AVCodecContext, AVCodec, AVMEDIA_TYPE_VIDEO

type
  CodecContext* = ref object of RootObj
    `ptr`: ptr AVCodecContext
    options* {.public.}: PyDict
    sharedOptions {.exportc: "_shared_options".}: PyObject

  VideoCodecContext* = ref object of CodecContext

method init(self: CodecContext; ctx: ptr AVCodecContext;
            codec: ptr Const[AVCodec]) {.base, exportc: "_init".} =
  self.ptr = ctx

proc wrapCodecContext*(c_ctx: ptr AVCodecContext;
                       c_codec: ptr Const[AVCodec]): CodecContext =
  ## Build an av.CodecContext for an existing AVCodecContext.
  var pyCtx: CodecContext
  if c_ctx.codec_type == AVMEDIA_TYPE_VIDEO:
    pyCtx = VideoCodecContext()
  else:
    pyCtx = CodecContext()
  py_ctx.init(c_ctx, c_codec)
  return pyCtx
```

becomes this `.pxd`:

```cython
cimport libav as lib

cdef class CodecContext:
    cdef lib.AVCodecContext *ptr
    cdef public dict options
    cdef object _shared_options
    cdef void _init(self, lib.AVCodecContext *ctx, const lib.AVCodec *codec)

cdef class VideoCodecContext(CodecContext):
    pass

cdef CodecContext wrapCodecContext(lib.AVCodecContext *c_ctx, const lib.AVCodec *c_codec)
```

and this `.py`:

```python
@cython.cfunc
def wrapCodecContext(
    c_ctx: cython.pointer[lib.AVCodecContext],
    c_codec: cython.pointer[cython.const[lib.AVCodec]],
) -> CodecContext:
    """Build an av.CodecContext for an existing AVCodecContext."""
    pyCtx: CodecContext
    if c_ctx.codec_type == lib.AVMEDIA_TYPE_VIDEO:
        pyCtx = VideoCodecContext()
    ...
```

The example is [`examples/codec_context.nim`](examples/codec_context.nim), and its full output is in `tests/expected/`.

## Design decisions

| Question | Answer |
|---|---|
| Output target | Pure-Python-mode `.py` plus an augmenting `.pxd`. Cython compiles both (or `--cython` produces C). The output stays valid Python syntax. |
| `const` | Nim has no `const` qualifier, so it is written as a type: `ptr Const[T]` → `const T *` / `cython.pointer[cython.const[T]]`. |
| `cimport libav as lib` | `from libav as lib import X, Y` emits `cimport libav as lib`, and the listed names are written `lib.X` in the output. `import m` / `from m import X` become plain cimports. `import py/numpy as np` is a Python `import`. |
| Names Nim can't spell (`_shared_options`, `__init__`) | `{.exportc: "_shared_options".}` on any field, proc or method sets the output name. Keywords can be backtick-quoted: `` `ptr` ``. |
| Nim's style-insensitive identifiers (`pyCtx` vs `py_ctx`) | References resolve the Nim way and are written with the declaration's spelling. |
| Nim checker | `nimtocy --check` runs the real `nim check` (see [Type checking](#type-checking)). The translator itself still works from the parsed syntax tree. |
| C libraries | Declared in Nim's standard FFI style (`importc`, `header`). They translate to `cdef extern from` blocks (see [C declarations](#c-declarations)). |

## Mapping

### Types

| Nim | `.pxd` | `.py` |
|---|---|---|
| `int` / `uint` | `Py_ssize_t` / `size_t` | `cython.Py_ssize_t` / `cython.size_t` |
| `cint`, `cuint`, `clong`, `clonglong`, `cuchar`, ... | the C type | `cython.int`, `cython.longlong`, ... |
| `int8`, `uint8`, `int16`, ... `uint64` | `int8_t`, `uint8_t`, `int16_t`, ... `uint64_t` (cimported from `libc.stdint` automatically) | the same |
| `float`/`float64`, `float32`, `char` | `double`, `float`, `char` | `cython.double`, ... |
| `bool` | C99 `bool`, as `c_bool` (cimported from `libc.stdbool` automatically) | `c_bool` |
| `bint` | `bint` (a C `int`) | `cython.bint` |
| `ptr T`, `pointer`, `cstring` | `T *`, `void *`, `char *` | `cython.pointer[T]` |
| `Const[T]` | `const T` | `cython.const[T]` |
| `array[N, T]` | `T x[N]` | `T[N]` |
| `PyObject`, `PyDict`, `PyList`, `PyStr`/`string`, `PyTuple`, `PyBytes`, `seq[T]`, `Table[K, V]` | `object`, `dict`, `list`, `str`, ... | same |
| `PyInt`, `PyBool`, a class imported from `py/`, a `{.pyclass.}`, a union, `Iterator[T]` | `object` (a C declaration has no other spelling; `int` and `bool` mean something else there) | `int`, `bool`, ... — but `object` in the signature of a function the `.pxd` declares, which must agree with it |
| `PyFloat` | `double` | `float` (which Cython reads as `double`) |
| `type X = ref object [of B]` | `cdef class X(B)` | `@cython.cclass class X(B)` |
| `type X = object` | `cdef struct X` | used via the `.pxd` |
| `type X = enum` | `cdef enum X` | |
| `set[E]`, `E` an enum of the module's (no explicit values, at most 64 members) | a bit set, as in Nim: `uint8_t` for up to 8 members, then `uint16_t`, `uint32_t`, `uint64_t` | the same. `s.incl a` is `s \|= 1`, `s.excl a` is `s &= ~1`, `a in s` is `(s & 1) != 0`, `{a, b}` is `3`, `{}` is `0`; `+`, `*`, `-` are `\|`, `&`, `& ~` |
| `type X = cint` | `ctypedef int X` | |

**Fields:** as in Nim, a field of an exported class can be used from another module only if it is declared `x*`; using a field without `*` from another module is an error. (Every field is in the `.pxd` regardless, since Cython needs the whole object layout there.) A field is visible to Python only with `{.public.}` (read and write) or `{.readonly.}`, and such a field needs no `*`. A class without `*` lives only in the `.py`; there `x*` is a shorthand for `{.public.}`.

A class's fields are declared to Cython widest first (64-bit scalars, then pointers and Python objects, `long`, 4-, 2- and 1-byte types), so the object has no padding between its fields on any platform, 32-bit and Windows included. Order them in the Nim source however reads best; fields of one width keep that order. A struct held by value counts as its widest member. Plain `object` structs are never reordered: their layout is C's.

### Procs

| Nim | Output |
|---|---|
| `proc` / `func` | `@cython.cfunc` (`cdef`). If exported with `*`, it is also declared in the `.pxd`. |
| `{.cpdef.}` | `@cython.ccall` (`cpdef`) |
| `{.def.}` | A plain `def` |
| `{.inline.}`, `{.nogil.}`, `{.raises: [].}` | `@cython.inline`, `@cython.nogil`, `@cython.exceptval(check=False)` (`noexcept`) on a cdef proc; see **Exceptions** |
| `method m(self: C, ...)` | A cdef method of class `C`, always declared in the `.pxd`, because Cython requires it; see [Python-level constructs](#python-level-constructs) for how methods map. |
| `let PyDunderAll = [...]` | `__all__ = [...]` |
| `type Value* = PyStr \| PyInt \| Fraction` | `Value: TypeAlias = str \| int \| Fraction` (with `from typing import TypeAlias`). A parameter of that type is any object to Cython. |
| `` `=name` ``, `` x.`=name` `` | `__name__`, `x.__name__` |
| `` `=doc` ``, `` x.`=doc` `` | `__doc__`, `x.__doc__` |
| `` x.`=mro` ``, `` x.`=dict` `` | `x.__mro__`, `x.__dict__` |
| ``proc `=getattr`(self: C; name: PyStr)``, `` x.`=getattr`(name) `` | `def __getattr__(self, name)`, `x.__getattr__(name)` |
| ``proc `=enter`(self: C)``, ``proc `=exit`(self: C; excType, excValue, traceback: PyObject)`` | `def __enter__(self)`, `def __exit__(self, ...)`: a context manager, for Python's `with` |
| `` p.`=set`(obj, value) ``, ``proc `=set`(self: D; obj, value: auto)`` | `p.__set__(obj, value)`, `def __set__(self, obj, value)` |
| `` C.`=new`(C, args) ``, ``proc `=new`(cls: typedesc[C]; ...)`` | `C.__new__(C, args)`, `def __new__(cls, ...)` |
| `proc f(...): T {.compileTime.}` | Not emitted. The proc is plain Nim, run by `nim` when translating; each call `f(args)` is replaced by its result (a number, bool or string literal). |
| `template f*(a, b: static[T]): R = ...` | Not emitted, as a `{.compileTime.}` proc: each call is a constant, which `nim` computes when translating, e.g. `MKTAG('a', 'v', 'c', '1')` becomes `828601953`. Another module can import both, unqualified or as `m.f(...)`. Other templates are errors. |
| `x.className`, `x.classModule` | `x.__class__.__name__`, `x.__class__.__module__` |
| ``proc `=repr`(self: C): PyStr``, ``proc `$`(self: C): PyStr``, ``proc `=bool`(self: C): PyBool`` | `def __repr__(self)`, `def __str__(self)`, `def __bool__(self)` |
| `` `=eq` ``, `` `=hash` ``, `` `=lt` ``, `` `=le` ``, `` `=gt` ``, `` `=ge` ``, `` `=neg` ``, `` `=add` ``, `` `=radd` ``, `` `=sub` ``, `` `=rsub` ``, `` `=mul` ``, `` `=rmul` ``, `` `=truediv` ``, `` `=rtruediv` ``, `` `=float` ``, `` `=int` ``, `` `=reduce` ``, `` `=setattr` ``, `` `=class_getitem` ``, `` `=dlpack` ``, `` `=dlpack_device` `` | Python's special methods `__eq__`, `__hash__`, `__lt__` … `__dlpack_device__`: ``proc `=lt`(self: C; other: auto): bool`` is `def __lt__(self, other)` (no `{.def.}` needed), and `` x.`=eq`(y) `` is `x.__eq__(y)`. |
| ``proc `=getbuffer`(self: C; view: ptr Py_buffer; flags: cint)``, ``proc `=releasebuffer`(self: C; view: ptr Py_buffer)`` | `def __getbuffer__(self, view, flags)`, `def __releasebuffer__(self, view)`: the buffer protocol |
| `proc f(...): T {.def.}` | `def f(...) -> T` when `T` is a C type, which Cython converts the result to. A Python type (`PyStr`, a class, `OrNone[...]`) is not annotated: on a `def` Cython would only add a runtime type check, and callers see a Python object either way. `cdef`/`cpdef` procs always carry their return type. |
| `proc x(self: C): T {.def, property.}` with a doc comment | The docstring ends with `:type: T`, as Python sees `T` (`int`, `float`, `bool`, `str \| None`, a class name), unless the comment has its own `:type:` line or `T` is `auto`, `PyObject` or a pointer. A hand-written `:type:` may be more specific, but it is an error for it to disagree with `T` about `None`. |
| On a class: `len(self)`, `` `[]`(self, key) ``, `` `[]=`(self, key, value) ``, `` `=del`(self, key) ``, `contains(self, key)`, `iterator items(self)` | `__len__`, `__getitem__`, `__setitem__`, `__delitem__`, `__contains__`, `__iter__` |
| ``proc `=init`(self: C, ...)``, ``proc `=cinit`(self: C, ...)`` | `def __init__(self, ...)` and `def __cinit__(self, ...)`, the C-level constructor of a `cdef class` (neither is a Nim hook, but they are named like one). `` super().`=init`(args) `` calls the base's `__init__`. |
| ``proc `=destroy`(self: C)`` | `def __dealloc__(self)`, Cython's destructor for a `cdef class`; see **Destructors and the GC** |
| ``proc `=del`(self: C)`` | An error on a cdef class: `__del__`, Python's finalizer, which Cython drops from limited-API builds for Python before 3.15, without a word. Free resources in `=destroy` instead (see **Destructors and the GC**). On a `{.pyclass.}` it is `def __del__(self)`; with a key, `` `=del`(self, key) `` is `__delitem__`. |
| `` `=weakref`: PyObject `` (a field) | `__weakref__`, which makes a `cdef class` weakly referenceable |
| `result` | Declared with Nim's zero value (`0`, `NULL`, an empty list/dict/set/string, else `None`) and returned at the end. |
| Trailing expression, also inside `if`/`case` | Returned |
| Default arguments | `=*` in the `.pxd` |

### Statements and expressions

- **Locals:** a typed local is declared where it is first assigned, `x: cython.int = 0`, when that assignment is a statement of the function body itself and nothing earlier mentions the name. Otherwise (first assigned inside a block, say) its declaration is moved to the top of the function, as Cython wants. A name redeclared with a different type in another block is renamed.
- **Literals:** `nil` becomes `cython.NULL` where a pointer is expected (assignments, comparisons, arguments, returns) and `None` elsewhere.
- **Pointers:** `addr x` becomes `cython.address(x)`, `p[]` becomes `p[0]`, `cast[T](x)` becomes `cython.cast(T, x)`, and a conversion `cint(x)` (or `x.cint`) becomes a cast.
- **Type tests:** `x of T` is `isinstance(x, T)`, and `x of A or x of B` is `isinstance(x, (A, B))`. As in Nim, `T` must be an object type: a class, or one of cy.nim's `PyObject` types (`PyInt`, `PyList`, ...). `PyStr` is a `string`, so test it, and names imported from Python, with `isinstance`.
- **Float constants:** `Inf`, `NegInf` and `NaN` are C's `INFINITY`, `-INFINITY` and `NAN` (cimported from `libc.math`), the constants Nim's own C uses.
- **Operators:** `and`/`or`/`not`/`xor` are bitwise on integers and logical otherwise, as in Nim: `flags and MASK` is `flags & MASK`, `x = x or BIT` is `x |= BIT`, and `not MASK` is `~MASK`. An integer variable also decides for an operand whose type is unknown; an integer literal does not, so `value or 0` stays Python's `or`. Test a mask with `(x and M) != 0` or `== 0`, since `not` on an integer flips its bits. `bitand`/`bitor`/`bitxor`/`bitnot` (`std/bitops`) are always `&`/`|`/`^`/`~`, and `x = bitor(x, y)` becomes `x |= y`. `pyOr(a, b)`/`pyAnd(a, b)` are Python's value-returning `a or b`/`a and b`. `div`, `mod` and `shl`/`shr` are translated, with parentheses added where Nim's precedence differs from Python's. Strings are joined with `&` and appended with `&=` (Python's `+` and `+=`); `+` or `+=` on a `str`, `bytes` or `bytearray` is an error, as it is in Nim (and to `--check`, of a `str` or `bytes`).
- **Blocks:** `block:` is its statements, in a scope of their own. A block that a `break` leaves (`block name:` with `break name`, or a bare `break` directly in it) is written `while True:` with a `break` at its end; from inside a loop of the block, a C flag carries the `break` out, and so a `continue` to the loop around the block. `let v = block: ...`, `v = block: ...` and `return block: ...` take the block's last expression; such a block can't be left by `break`.
- **Scope:** a local belongs to the block that declares it, as in Nim. Using it after that block has ended (a `var` in one branch of an `if`, assigned in the other; a loop variable after its loop) is an error, though Python would allow it: declare it before the block. `releaseGil:` and `acquireGil:` are templates, not blocks, so what they declare stays visible. A local or loop variable that shadows one still in scope gets its own Python name, so the outer one keeps its value.
- **Exceptions:** `{.raises: [...].}` is checked, as in Nim; see [Exceptions](#exceptions).
- **A list is a value:** as a `seq` is in Nim, a `PyList` (and `PyListOf[T]`, and a `bytearray`) is copied where Nim would copy it, and moved where Nim would move it.
  - *Copied:* `var b = a`, `let b = a`, `b = a`, `Box(items: a)`, `xs.add a`, returning a parameter or a field, and an argument to a `sink` parameter, when the value is read from a parameter, a field, an item, a global or a `lent` call. It becomes `list(a)`.
  - *Moved:* a new value (a literal, a call's result) and the proc's own variable read for the last time (not in a loop it outlives, nor read by a closure or a `defer`) are not copied. Nor is a location given a new value on the next line (`let b = self.xs` then `self.xs = []`), where the copy could not be seen. A value stored as a `PyObject` is a reference, and is not copied.
  - *Immutable:* a parameter or a `let` holding a list is not changed in place: `add`, `append`, `extend`, `insert`, `pop`, `remove`, `clear`, `sort`, `reverse`, `xs[i] = v` and `del xs[i]` are errors on it, as on a `seq`. Declare a `var` (`var xs = xs` gives a proc its own copy of a parameter).
  - `sink T` (a parameter): the proc takes the value over, and may change it. A caller's last read of its own variable moves it there; any other value is copied. Python callers pass their own list.
  - `lent T` (a return type): the proc returns a location, not a copy. As in Nim, it must be reached from the first parameter or a global, or through a class instance (`self.items`); a local, another parameter, a slice or a new value is an error. A caller that stores the result copies it, and one that only reads it (`len(b.items())`) does not.
- **A dict or a set is a reference:** a `PyDict` or `PySet` (and their `Of` forms, and `PyKwargs`) is Nim's `TableRef` or a `ref HashSet`, never copied: `b = a`, a field, an argument and a returned value all share one object, as Python does, and a parameter's or `let`'s may be changed in place. A getter that returns a field's dict hands its caller that dict to change (`container.metadata["title"] = ...`). `Table[K, V]`, `OrderedTable[K, V]` and `HashSet[T]` (or `set[T]` of a non-enum) translate to the same `dict` and `set`, so they are references too, unlike Nim's: copy one yourself where Nim would (`PyDict(d)`, `PySet(s)`).
- **Conditions:** as in Nim, a C pointer or a class instance is not a `bool`: test it with `== nil` or `!= nil` (`cython.NULL` or `None` in Python). A Python value (`PyObject`, `PyList`, `PyStr`, ...) keeps Python's truthiness, so `if xs:` tests for an empty list. Where a class has `=bool` or `len`, which Python's truth test would call, call it yourself.
- **Immutability:** as in Nim, parameters, `let`s and loop variables can't be assigned, nor can a field or item of one held by value (a C struct or array, or a list: see above), and a `sink` parameter is the exception. To change a copy, shadow it: `var x = x`, which emits nothing when `x` is a parameter of a C type, and a copy, `x = list(x)`, of a list.
- **`var` parameters:** a cdef proc (or an imported C function) may take `x: var T` of a C type, passed by reference as Nim does: a pointer that the body reads and writes as `x[0]`, and that callers fill with `cython.address(v)`. The argument must be a variable that may be changed. A Python object can't be passed by reference, and Python callers can't pass a variable, so `var` of a Python type, or on a def or cpdef proc, is an error.
- **Discarding:** as in Nim, a value may not be thrown away silently. A call or expression used as a statement is an error when it has a value; write `discard f(x)`, or mark the proc `{.discardable.}` when callers usually ignore its result (an error-checking helper, say). Only what NimToCy can type is checked: a call into Python (an untyped or `auto` callee) is not.
- **Comparing integers:** as in Nim, comparing a signed with an unsigned integer is an error (`n < count`, a `cint` and a `cuint`), where C would convert the signed one to unsigned, so that a negative value compares as huge (gcc's `-Wsign-compare`). So is comparing an enum variable or field with a signed integer variable: C may store an enum without negative members as unsigned. Convert one side: `cuint(n) < count`, or give the integer the enum's type. A literal, an enum member (a C `int`), and an unsigned type small enough that C promotes it to `int` (`uint8` against `cint`) or to the larger signed type (`cuint` against `int64`) compare safely.
- **Comparisons the types decide:** a comparison whose answer the types already give is an error. That covers `==`/`!=` of values that are never equal: a `str` with a number, `bytes`, a `list` or another builtin (`s == 3`), two of Python's unlike builtins (`list` and `dict`), two unlike enums, an enum or C number with a `str`, a pointer with a Python object, and two `{.final.}` classes without `=eq` when neither derives from the other. It also covers `nil` compared with a value that is never nil: a C number, `bool` or enum, or a parameter of `PyStr`, `PyList` and the like (a field, or a variable declared without a value, may hold None). An integer compared with a literal it can never reach is an error too: `u == -1` or `u < 0` of an unsigned `u`, `i == 300` of an `int8`. And so is `c of Dog` when `c` is a `Cat` and neither class derives from the other (a cdef class has one base). A class that is not final, or that defines `=eq`, may equal anything.
- **Limits:** `high(T)` and `low(T)` of an integer type are C's names for them, cimported when used: `high(int32)` is `INT32_MAX`, `low(cint)` is `INT_MIN`, `high(int)` is `PTRDIFF_MAX` (a `Py_ssize_t`), and `low` of an unsigned type is `0`.
- **Loops:** `for i in a..b`, `a..<b`, `countup` and `countdown` become `range(...)` with a typed counter. `for i, x in xs` and `xs.pairs` are Nim's `pairs`: a class's own `pairs` iterator becomes `xs.pairs()`, a dict `.items()`, a list, tuple, `str`, `bytes` or `bytearray` (typed or not) `enumerate(xs)` with a C integer index, and a C array a counted loop. Two loop variables over a value of unknown type unpack its items, as in Python. A loop over a C array is always counted, since Cython cannot iterate one whose length it does not know. `mitems` and `mpairs` are unsupported. Comprehensions iterate the same way, and their variables are typed as a loop's are.
- **Indexing:** `x[a..b]`, `x[a..<b]`, `x[a..^1]` and `x[^1]` become Python slices and indexes. As in Nim, `^1` is the last item and `^0` is out of bounds. In a C array of `N`, `a[^k]` is `a[N - k]` (Cython doesn't count from a C array's end, and would read before its start); a pointer has no end to count from. A negative literal index, `x[-1]`, is an error on a list, tuple, `str`, `bytes`, `bytearray`, C array or memoryview, where Python would count from the end but Nim would fail. It is still allowed on a pointer (C pointer arithmetic) and on a dict or other Python object, where it may be a key.
- **`when`:** the branch Nim would compile is chosen when translating, and only it is translated, in statements, expressions, object fields and at module level (where a branch may declare procs and types). A condition may use `defined(X)` (set with `-d:X`, as with `nim`; platform symbols such as `posix` are the host's), the module's consts and `{.compileTime.}` procs declared before it, and `isMainModule`, which is false (an extension module is imported). Other conditions are evaluated by `nim`, like `{.compileTime.}` calls. `declared` and `compiles` are errors: the evaluation does not see the module's other declarations.
- **Control flow:** `case` becomes an `if`/`elif` chain; when it names every member of an enum declared in Nim (or both values of a `bool`), the last branch is the `else:`. `try`/`except E as e`/`finally` and `raise newException(E, msg)` map directly.
- **Builtins:** `echo`, `inc`/`dec`, `len`/`.len`, `add` (`append` on lists, `+=` on strings), `isNil`, `$` and `@[...]`.
- **Calls:** UFCS calls are resolved. `x.f(y)` (and `x.f`) becomes `f(x, y)` for procs, of this module or imported ones, and stays a method call for methods. Under Nim's rules `id(self)` means `self.id` when the class has an `id` member; `builtins.id(self)` always calls Python's builtin.
- **Overloads:** Nim picks among procs of one name by their arguments; a Python module has one name per function. Procs of one name from different modules may be imported (or one declared locally): each imported one is cimported as `module_f`, and a call goes to the one whose first parameter is nearest the argument's class. Two procs of one name in one module are an error, and so are two methods of one name in one class (Python keeps only the last), including names that differ only in case or `_`, which Nim treats as one. A property's setter `` `x=` `` may share its getter's name.

### Exceptions

`{.raises: [E, ...].}` says what a proc may raise, and NimToCy checks it, as Nim does:

```nim
proc half(n: cint): cint {.raises: [ValueError].} =
  if n mod 2 != 0:
    raise newException(ValueError, "odd")
  n div 2

proc halfOrZero(n: cint): cint {.raises: [].} =
  try:
    result = half(n)
  except ValueError:
    result = 0

proc careless(n: cint): cint {.raises: [].} =
  half(n)
```

`careless` is rejected:

```
`careless` may raise ValueError here (a call of half, which may raise ValueError), which its {.raises: [].} does not allow; catch it with try/except, or list it
```

`halfOrZero` is accepted, and, being a cdef proc that returns a C value, is emitted as Cython's `noexcept` (`@cython.exceptval(check=False)`). `{.noexcept.}` itself is an error.

What a proc may raise:
- its `raise`s;
- the procs it calls, by their own `{.raises.}`, or, for a proc of this module without one, by what its body raises. A method without one (a `method`, or a Python method of a class that is not final) may raise anything, since an override may. An override raises no more than the method it overrides allows, and inherits its list;
- its Python operations: a call into Python, an attribute or item of a Python object, an operator on a Python value or its truth, a format string, iterating or unpacking a Python object, and taking a Python value as a C value or a class instance.

A `try`/`except` removes what it catches, by Python's exception classes. As in Nim, defects (division by zero, a failed `assert`) are not counted.

C code:
- C functions raise nothing; one declared to raise needs `{.exceptval.}` to report it.
- What is cimported from `libc` raises nothing (given C values); `cpython`'s functions may raise.
- A call through a function pointer raises what its type's `{.raises.}` lists, or anything without one, and a proc taken as one raises no more than that list.
- `{.raises: [].}` on a C function or function-pointer type is `noexcept`.

Where the check can't see that something won't fail, vouch for it with Nim's `{.cast(raises: []).}:` block, and say why in a comment.

### Destructors and the GC

When a class instance in a reference cycle is collected, the GC first clears its fields that hold Python objects, setting them to `None`, and only then runs `=destroy` (`__dealloc__`). Cython takes that `None` for the field's declared class, so reading a C field or calling a cdef method through it reads `None`'s memory. NimToCy therefore checks `=destroy`, and every proc or method it passes the object to:

- A field holding a Python object may only be compared with `nil`, tested for truth or assigned, unless a test has shown it is not `nil`: inside `if self.f != nil:` (or `if self.f:`), or after `if self.f == nil: return`.
- The object may not be passed to anything NimToCy can't follow (Python, C, another module's procs), which could keep a reference to it or use its fields.

```nim
proc `=destroy`(self: Holder) =
  discard self.cache.len   # Error: `self.cache` is a Python object, which `=destroy` of Holder may find cleared to None: ...
  if self.cache != nil:
    self.cache.clear()     # fine
```

Two ways out: test the field for `nil` first, or mark the class `{.noGcClear.}` (`@cython.no_gc_clear`), so that the GC leaves its fields alone. A cycle made only of `{.noGcClear.}` objects then can't be broken, and leaks. `{.noGcClear.}` only keeps each field pointing at its object: a dict or list it holds that is collected in the same pass is still emptied by the GC. So don't keep a C resource only in a Python container (a pointer stored as an int in a dict, say) for `=destroy` to free; give it an object of its own whose `=destroy` frees it. A finalizer, `=del` (`__del__`), would run before the GC clears anything, but Cython drops it from limited-API builds (`Py_LIMITED_API`) for Python before 3.15, so it is an error on a cdef class. The check doesn't see objects reached through C, such as one stored in a C struct and passed back to a callback.

### Python-level constructs

Code ported from Cython needs Python's own constructs. They're written in Nim syntax:

| Nim | Python / Cython |
|---|---|
| `method m(self: C; ...) {.base.}`, where `C` is a class of the module | a cdef method of `C`, in its vtable: a subclass overrides it with `method m(self: D; ...)`. With `{.cpdef.}`, a cpdef method, which Python can call. |
| `proc m(self: C; ...)` | a plain cdef function of the module, called as `m(x)` or `x.m()`. Only `method` makes a vtable entry: a cpdef `proc` of `C` is an error, and so is a `proc` named like a method of `C` or its base. |
| `proc m(self: C; ...) {.def.}`, `{.property.}`, special methods (`=init`, `$`, `len`, ...) | a Python method of `C`, written with `proc`; a special method declared with `method` is an error, since Python, not a vtable, dispatches it. On a cdef class, Cython attaches the docstring of a special method that only fills a type slot (`__init__`, `__getitem__`, `__eq__`, `__iter__`, `__repr__`, ...) at import, except in limited-API builds, where it is an unused C string: a module with one turns off GCC's and Clang's `-Wunused-const-variable` in those builds, through a `cdef extern from *` block in its `.pxd` that only its own C file acts on (it tests the module's `__PYX_HAVE__` include guard, though every module that cimports the `.pxd` gets a copy) |
| `proc f(_: typedesc[C]) {.staticmethod.}`, `proc f(cls: typedesc[C]) {.classmethod.}` | `@staticmethod`, `@classmethod` |
| `proc x(self: C): T {.property.}` and ``proc `x=`(self: C; v: T)`` | `@property` and its setter |
| `type P {.pyclass.} = ref object of B` (or `{.bases: [A, B].}`) | a plain Python `class`; fields with defaults are class attributes. With no base, decorator or `__init__` of its own, an `__init__` taking the other fields is generated. |
| `{.exceptval: v.}`, `{.exceptvalCheck: v.}`, `{.final.}`, `{.cdivision.}`, `{.binding.}`, `{.decorator: expr.}` | `except v`, `except? v`, `@cython.final`, ... As Cython requires, a `{.final.}` cpdef method must be in a `{.final.}` class. |
| `auto` parameter / return | untyped (`object`) |
| `args: varargs[T]`, `kw: PyKwargs`, `_: KwOnly`, `_: PosOnly` | `*args`, `**kw`, `*`, `/` |
| `OrNone[T]`, `PyUnion[A, B]`, `PyListOf[T]`, `PyDictOf[K, V]`, `(A, B)` | `T \| None`, `A \| B`, `list[T]`, `dict[K, V]`, `tuple[A, B]` |
| `MemoryView[T]`, `MemoryViewC[T]` | `T[:]`, `T[::1]` |
| `iterator` | a generator; `yieldFrom x` is `yield from x`, and so is `for x in gen(): yield x` of a generator (an `iterator`, or a class with `iterator items`) |
| `[for x in xs: (if c: f(x))]`, `{for ...: {k: v}}`, `(for ...)` | comprehensions and generator expressions |
| `&"{x!r:>8}"`, `b"..."` | f-strings, bytes literals |
| `with x as y:`, `global x`, `del x`, `raise E from e` | the Python statements |
| `(var y = f(); y != nil)`, `(let y = f(); y)` | `(y := f()) is not None`, `(y := f())`: Nim's statement-list expression declares `y` and Python's `:=` binds it at its first use in the expression after the `;`. `(var y: cint = f(); y > 0)` gives it a C type. |
| nested procs, `from py/m import x` inside a proc | nested functions, local imports |
| `export Name` (of a cimported name) | keeps `Name` cimported in the `.pxd`, in import order |

A name that Nim can't tell apart from another (`py_result`/`pyResult`, or `result`) must be spelled differently in the Nim source.

## Type checking

`nimtocy --check file.nim` runs `nim check` with [`src/nimtocy/cy.nim`](src/nimtocy/cy.nim) imported implicitly. That module describes NimToCy's vocabulary to the checker:
- the Python types (`PyObject`, `PyDict`, ...), with permissive operators, attribute access and conversions;
- `Const[T]`;
- the NimToCy pragmas (`cpdef`, `def`, `readonly`, `public`, `nogil`, `withGil`, `property`, `pyclass`, `exceptval`, ...) and helper types (`OrNone`, `PyListOf`, `KwOnly`, ...);
- the GIL blocks.

The checker catches mistakes the translator alone can't, such as wrong argument types, misspelled fields, missing arguments to C functions and undeclared names (see `tests/checkerrors/`).

`--check:on` translates and checks in the same run, and writes nothing for a file the checker finds an error in. Either way, all the files of a run are checked by one `nim check`, which reads each module once, and a check that passed isn't run again until a file, an option or the Nim compiler changes.

- **Cython's modules:** `libc/...` and `cpython/...` have no `.nim` file. The checker gets declarations for the common ones from [`src/nimtocy/stubs/`](src/nimtocy/stubs).
- **Declaration order:** the translator takes declarations in any order, so the checker runs with Nim's experimental `codeReordering`.
- **Included files:** a file that another one `include`s is checked as part of that one, not on its own.
- **Python's vocabulary:** the checker knows Python's exception classes and `raise ValueError("...")`, f-strings (`&"{x!r}"`), `with`, `global`, `del`, `yieldFrom`, tuples as Python tuples, and builtins such as `isinstance`, `getattr`, `hasattr`, `str`, `dict`, `list`, `bytes`, `sorted` and `zip`. A `{.pyclass.}`, like any Python object, has any attribute.
- **Modules that import each other:** Nim reads only part of one of them. The checker reads the modules of an import cycle as one module (their imports, their types in one type section, a forward declaration of each proc, then the rest), and reports each message at the line of the file it is from. So within a cycle, a name that one module doesn't export is visible to the others, and two of them can't declare a type or variable of one name. A name that two modules of a cycle each keep to themselves gets a name of its own in each (`cinitSentinelIn3`).
- **Classes as values:** to Python a class is a value too (`C(args)`, `C.MEMBER`, `C[key]`, `(name, C)`), where to Nim `C` is a type. For a class (a `ref object`, the built-in `PyInt`, `PyBytes` and the like, and what is imported `from py/...`), the checker reads `C` as `CPyClass` wherever it stands for a value, so that name can show in its messages. A `{.pyclass.}`'s attributes (`NAME = value`, as an enum's members) are attributes of that value.
- **Methods:** a class's methods are its attributes to Python, so the checker lets every module that can have an instance call them: exported or not, imported by name or not.
- **Python's ways:** `x of C` of any `x`, unpacking any object (`let (a, b) = x`, `for a, (b, c) in xs`), `**kwargs` left out, `a or b` of two unlike values, a C integer or enum as a condition, `p[i]` of a pointer, and names inside an f-string that are declared below it.
- **Layout:** the checker reads each module as its imports, its types in one type section, a forward declaration of each proc, then the rest, so declarations can come in any order, as they can for the translator. Where it rewrites a line (as for `CPyClass`), columns after that point are off by what it added. `NIMTOCY_KEEP_CHECK=1` leaves the files Nim read in the temp dir, with `nim-command.txt` and `nim-output.txt`.
- **Names:** `import m as name` gives only `name.x`, so a module's names do not clash with what a `from ... import` gives; a module may import from itself; an `{.anonymous.}` enum's name may be used again in another file; and `` `_ Name` `` is a name like any other.
- **Python's literals:** `[a, b]`, `{a, b}`, `{k: v}` and the comprehensions (`[for x in xs: e]`, `{for k, v in d: {k: v}}`, `(for x in xs: e)`) are Python's, of any values. A list of like C values is still a C array, and a list or set of like Python values is a `PyListOf` or `PySetOf` them.
- **Python's statements:** `a is b` and `a isnot b` of any two values, a call of a Python object whose result is left unused, `raise X from cause`, `a[i, j]`, `PyUnion` of up to six members, and `NotImplemented`.
- **More of Python's forms:** `f(a, *args, **kwargs)` (`f` and the arguments are read, but the call is not checked against what `f` takes, which is known when it runs), a generator's `Iterator[T]` and its bare `return`, `Literal["a", "b"]` as a type, `x == nil` of a `str`, `for k, v in d.items()`, `range(n)` as a value, `p[i] = v` of a pointer, `bytearray` as a type, and `_: KwOnly` / `_: PosOnly` in a call. `except X` and `except (X, Y)` of a class that a module makes or imports from Python catch any exception; the names are still checked, and what is no class is an error. An instance of a class that has `iterator items` or `` `[]` `` may be iterated and asked `x in it`.
- **Cython's conversions:** a Python object where a C number, a `str` or a `char*` is expected, a `char*` where a `str` or `bytes` is, `bytes` where a `char*` is, a C array where a pointer is, and a string, pointer or float as a condition.
- **Dynamic results:** what an attribute, an item or a call of a Python object gives is taken for whatever class is expected of it, as Cython takes it (with a check when it runs). A field of any Python object can be called (`self.read(n)`), and a `str` has its methods. An operator on Python objects gives a dynamic result too, and on a `PyInt` or `PyFloat` a number of that kind.
- **Narrowing:** inside `if isinstance(x, C):` or `if x of C:` (and an `elif` of either), `x` is a `C`: its fields and methods are checked as `C`'s, and it is taken where a `C` is expected. So it is inside `if type(x) is C:` (or `builtins.type(x)`) where `C` is `{.final.}`. It is narrowed from a `PyObject`, or from a class that `C` is one of. A name that the branch assigns to is left as it was declared, and so is a test of several classes or one joined by `and`.
- **Instances as objects:** an instance of a class is taken where a `PyObject` is expected. Its attributes stay those its class declares: `box.sizee()` is an error, and so are `len(box)`, `box[0]`, `for x in box` and `box + 1` of a class that does not declare them.
- **Python's own classes:** `from py/decimal import Decimal` gives a `Decimal` with the methods Python's has (`d.is_nan()`, `d.quantize(e)`), and no others. An object is made a `Decimal` by `Decimal(x)`, not by assigning it. Any other class imported from Python is a Python object, with any attribute.
- **Subclass attributes:** a field or method that a class does not have and one of its subclasses does can be used on an instance that the class is declared for (`stream.decode(packet)`, where only `VideoStream` has `decode`): it is a dynamic access, as Python's is. Any other name is still an error, and a subclass's own instance is checked against the subclass.
- **C's sizes and arrays:** `sizeof` gives a size that goes where any integer is expected, as a constant does, and so does what is counted in it (`malloc(n * sizeof(T))`). An array parameter of a C declaration takes an array of any length or a pointer to the item.
- **`auto` is Nim's:** a parameter of `auto` takes the type of each argument it is called with, so the proc is read only where it is called, and against each call; a result of `auto` is the type of what is first returned or yielded. For any Python object write `PyObject`. In such a proc a method call (`logger.log(msg)`) is read once its object is known, so a Python object's method is not taken for a proc of that name. `x: auto = nil` and a field of `auto` are errors.
- **Subclasses:** an instance of a subclass is taken where `OrNone[Base]` is expected, and a `PyListOf[Sub]` or `PySetOf[Sub]` where one of `Base` is.
- **Generators:** a generator declared `Iterator[PyObject]` yields any object. Called outside a loop (`list(self.each(x))`), a generator gives its object, which is not checked further.
- **A class imported where it is used:** `from py/pkg/mod import C` inside a proc makes `C` any Python object, so what it makes is taken for the class the proc declares.
- **C's types by Cython's words:** `let T = cython.struct(a = A, b = B)` and `let F = cython.typedef("int (*F)(void *) noexcept nogil")` name types: a struct's fields are read, and a function pointer is what C's declaration says. A proc that is handed on as a value (`ctx.callback = on_event`) is a C function, as it is to Cython.
- **An `if` as a value:** in `(if x of C: x else: C(x))` the branch reads `x` as a `C`. Where one branch is an unchecked Python value and another a class, the value is the class's. An `if` that ends a proc gives each branch's value as `return` would, so `[]` and a typed list, or a class and an unchecked value, agree.
- **Calls as Python makes them:** the keyword arguments that a proc with `kwargs: PyKwargs` does not name are its `kwargs`; `*args` is handed on as a tuple; `cast[C](x)` takes any object for a class; `property(getter)` is Python's function; one of Python's exception classes is a value in a tuple; and a generator may call itself.
- **A class test narrows:** inside `if x of Kid:` (or `x of Kid and ...`), a variable `x` of a class above `Kid` is a `Kid`. Its fields are read and its procs found as of one, and the generated code writes it `cython.cast(Kid, x)`, so a field that isn't exported is reached too. Not where the branch assigns to `x`.
- **What Python looks up when it runs:** a class with `__getattr__` has any attribute; a member that two classes have (`x.update(y)`) is Python's own lookup on an unchecked value; `not obj` of a Python object is a `bool`. `and`/`or` of an integer (or a C enum) with a `bool` is a type mismatch, as in Nim: write `a != 0 and b`. So is a comparison of the two (`flag == 1`). A C enum compares with a Python object as its integer. A pointer compares with `nil`, not with an integer.
- **Small forms:** `T(a = 1, b = 2)` makes a C struct; `[nil]` goes where any list is expected; `PyDict(x)` inside an f-string is the class called; `for i in 0 ..< n` counts up to a `uint8` or `uint16`.
- **Never nil:** `var s: PyStr = nil` is an error, with or without `--check`, and so for `PyBytes`, `bytearray`, `PyList`, `PyDict`, `PySet`, `PyTuple` (and their `Of` forms), `PyKwargs`, a tuple type `(A, B)`, a `Literal[...]`, `PyInt`, `PyFloat`, `PyBool`, `int`, `float`, `float64` and `bool`. Write `OrNone[PyStr]` for one that may be none. `OrNone[PyObject]` is an error too: a `PyObject` may be none already.
- **Tuples:** `(a, b) = value` declares the names that are not declared yet (or are parameters), as Python does; of a tuple each takes its item's type, of any other object it is unchecked. Such a name is the whole proc's: a later `name = value` in another block declares it again, of its value's type. `(a, *rest)` is a `tuple`, with `rest` read.
- **C's enums as conditions:** an enum is taken where a `bool` is expected (`if flags and FLAG:`, `bool(flags and FLAG)`); `not FLAG` is an integer (C's `~`), and in a parenthesised `(if c: FLAG else: 0)` the integer is taken for the enum.
- **Memory views:** a Python object, or an instance of a class, is taken for a `MemoryView[T]` where one is declared with it (`let v: MemoryView[uint8] = obj`), and a Python object where one of C's numbers is assigned later; `v[a ..< b]` is a view, with bounds of any integer type.
- **Pointer arithmetic:** `p + n`, `p - n` and `p - q` are typed as C types them and are not checked further: a pointer does not say how much it points at.
- **Stricter than Cython:** Nim does not convert between integer types as C does (`cint` for `cuint`, `csize_t` for `Py_ssize_t`), and does not take a value declared as a `PyObject` for a class without a conversion. The checker reports these. A `bool` does go where a C integer is expected, as 0 or 1 (`f(not writeable, flags)`).
- **Not modelled yet:** `nil` for an `OrNone` of a C type, an empty `[]` passed where a `PyListOf[T]` is expected (assigned or returned, it is read as an empty list of what is expected there, and is an error where no list is).

- **Python modules:** `import py/math` has no Nim declarations. For the checker it becomes `let math = pyImport("math")`, a dynamic `PyObject`, in a temporary copy with the same line numbers. Error paths still point at your file.
- **Search paths:** `-p:DIR` adds a search path, for example to find `libav.nim`.
- **Defines:** `-d:X` defines `X` for `when defined(X)`, in translation and check mode alike.
- **Checker-only imports:** `import std/...` and `import nimtocy/cy` are ignored by the translator, so you can use them for the checker.
- **Editor support (nimsuggest/LSP):** put `--import:"<path>/nimtocy/cy.nim"` in the project's `config.nims`, or `import nimtocy/cy` in the file.

Things to know:
- **Constness isn't enforced.** In check mode, `Const[T]` is just `T`; the translator still emits `const`.
- **Nim's rules apply.** A class you inherit from must be `ref object of RootObj`, and an empty dict is written `PyDict()` because `{:}` has no type. A parameter needs a type or a default (`proc f(x)` is an error): write `x: PyObject` for any Python object.
- **Files that import each other** are read as one module. A class of another of them that a file names without importing it is still reported as undeclared.
- **A Nim 2.4 bug can stop checking early.** When an erroneous expression is a proc's implicit return value, Nim reports it and then stops ("illformed AST"). Later errors appear on the next run. `result = ...` doesn't have this problem.

## C declarations

C libraries are declared in Nim's standard FFI style, which the Nim checker understands natively. NimToCy turns them into `cdef extern from` blocks. For example, this:

```nim
{.push header: "libavfilter/avfilter.h", importc, nogil.}
proc avfilter_version*(): cuint
proc avfilter_pad_get_name*(pads: ptr Const[AVFilterPad]; index: cint): ptr Const[cchar]
{.pop.}

{.push header: "libavfilter/avfilter.h", importc.}
type
  AVFilterPad* {.importc: "struct AVFilterPad", incompleteStruct.} = object
  AVFilter* {.importc: "struct AVFilter".} = object
    name*: ptr Const[cchar]
    inputs*: ptr Const[AVFilterPad]
    flags*: cint
{.pop.}
```

becomes:

```cython
cdef extern from "libavfilter/avfilter.h" nogil:
    unsigned int avfilter_version()
    const char *avfilter_pad_get_name(const AVFilterPad *pads, int index)

    struct AVFilterPad:
        pass

    struct AVFilter:
        const char *name
        const AVFilterPad *inputs
        int flags
```

How the declarations map:
- **Which declarations are extern:** anything with `importc`, given directly or through `{.push.}`. Procs, `object`/`enum` types, type aliases and `var`s are all supported.
- **Blocks:** consecutive declarations for the same `header` share one block (no header means `cdef extern from *`). A block gets `nogil` when every function in it is `nogil`.
- **C names:** `importc: "struct X"` (or `"enum X"`, `"union X"`) declares a tagged type. Without a tag, the type is a `ctypedef`. A C name that differs from the Nim name becomes a Cython name string: `unsigned int version "avfilter_version"()`.
- **Other pragmas:** `{.varargs.}` becomes `...`, and `{.raises: [].}` becomes `noexcept`.
- **Declaration-only modules:** a module with nothing but declarations, like [`examples/libav.nim`](examples/libav.nim), produces only a `.pxd`. Other modules `from libav as lib import ...` it, and the Nim checker reads the same file.

## GIL

| Nim | Cython |
|---|---|
| `proc f() {.nogil.}` | `@cython.nogil` / `... nogil` |
| `proc cb() {.withGil.}` (callbacks from C threads) | `@cython.with_gil` / `... with gil` |
| `releaseGil:` block | `with cython.nogil:` |
| `acquireGil:` block (inside a released region) | `with cython.gil:` |
| `nogil` on extern functions | `cdef extern from "h" nogil:` or per-function `nogil` |

The blocks aren't called `nogil:`/`gil:` because a template named `nogil` would shadow the `{.nogil.}` pragma inside `{.push.}`.

Cython checks at compile time that `nogil` code doesn't touch Python objects. The Nim checker doesn't model the GIL. See [`examples/filters.nim`](examples/filters.nim).

## The C backend

Python 3.15 has a stable ABI for free-threaded builds, `abi3t` ([PEP 803](https://peps.python.org/pep-0803/)): one extension binary that every CPython from 3.15 on loads, with the GIL or without. Cython does not target it, so `--c` compiles the generated `.py`/`.pxd` to C itself:

```sh
./nimtocy --c -o:build pkg                 # build/pkg/**/name.py, name.pxd and name.c
cc -shared -fPIC -I"$(python3.15 -c 'import sysconfig; print(sysconfig.get_paths()["include"])')" \
   build/pkg/name.c -o build/pkg/name.abi3t.so   # macOS: add -undefined dynamic_lookup
```

Each `name.c` is one self-contained file: it includes `Python.h` and the headers its `.pxd` files name, and nothing of Cython's. It asks for the limited API of 3.15 (`Py_TARGET_ABI3T`), exports `PyModExport_name` ([PEP 793](https://peps.python.org/pep-0793/)) and declares that it needs no GIL. Link it with whatever C libraries the module wraps, and give the result the suffix `.abi3t.so` (`.pyd` on Windows).

The input is the translator's own output, so the semantics are the ones described above, Cython's: C integer arithmetic and division, exception values (`except? -1`, `except *`), typed-argument checks, `cdef class` layouts with vtables, `cpdef` dispatch to Python overrides, properties and special methods as type slots, `with nogil`, generators, comprehensions, closures, f-strings, typed memoryviews of one dimension, and `cimport` between modules: C functions and extension types of another module are imported when the module starts, in the order Cython imports them, and a class that changed size since is refused.

- `-I:DIR` names a directory of `.pxd` files that the run does not generate, like `cython -I`.
- `--directive:c_string_type=str --directive:c_string_encoding=utf8` are Cython's directives of those names: a `char *` becomes a `str`, and a `str` a `char *`.
- Tracebacks cite the generated `.py`, by function and line.

What differs from a module that Cython compiled:

- Functions and generators are the backend's own types (`nimtocy.function`, `nimtocy.generator`), not `cython_function_or_method`. There is no `__reduce_cython__`, and `embedsignature` adds nothing to docstrings.
- A nested function or lambda gets the values of the variables it reads as they are when it is made. `nonlocal` is an error, and so are `async`, `from m import *`, fused types, and memoryviews of several dimensions or with a step.
- `yield from` passes values on, but not what is sent in.
- Modules keep their state in C variables: no subinterpreters, no reloading.
- Like Cython's free-threaded support, it does not lock: two threads that write one object's fields need a lock of their own (`with cython.critical_section(x):` compiles to `PyCriticalSection`).

It is tested on macOS (arm64) only, with every test case and with PyAV (49 modules, whose test suite passes on a free-threaded 3.15 with the binaries it wrote). Nothing has been built on Linux or Windows yet.

## Not supported

The following report an error with the source position: generics, templates (except those of `static` parameters) and macros, `var` parameters of Python types or on def/cpdef procs, case objects, and Python's for/else (set a flag before `break` and test it after the loop). `cpdef`/`def` procs can't take or return C pointers or arrays, because Python callers can't pass them. A cdef proc can take an `array[N, T]` parameter, but C passes it as a pointer, so Cython can't iterate it or take its `len`.

`--check` covers the core vocabulary; Python-heavy code uses constructs the checker can't model yet.

## Layout

```
src/nimtocy.nim            CLI
src/nimtocy/parse.nim      wrapper over compiler/parser
src/nimtocy/types.nim      Cython type model; .pxd / .py renderings
src/nimtocy/translate.nim  collection pass + code generation
src/nimtocy/check.nim      `--check`: runs `nim check` with cy.nim
src/nimtocy/cy.nim         declarations for the Nim checker (embedded)
src/nimtocy/cytypes.nim    Python's object and exception types, for cy.nim
src/nimtocy/stubs/         Cython's libc/ and cpython/ modules, for the checker (embedded)
src/nimtocy/cgen/          `--c`: the C backend
  pyparse.nim, pxdparse.nim  parsers of the generated .py and .pxd (pyast.nim: their trees)
  model.nim, stdpxd.nim      C-level types and declarations; libc/ and cpython/ for the backend
  gen.nim, gexpr.nim, gstmt.nim, gdecl.nim   code generation
  runtime.h                  the C that every generated file starts with (embedded)
tools/cy2nim.py            one-time converter: pure-Python-mode Cython (.py + .pxd) -> .nim
tools/cycompare.py         compares a port's generated .py with the Cython it replaced
examples/                  codec-context and GIL examples, libav bindings in Nim
tests/cases/               feature tests (+ *_check.py behaviour checks)
tests/expected/            golden output
tests/errors/              translator error-reporting tests
tests/checkerrors/         mistakes `--check` must catch
tests/cgen/                the backend's parsers against Python's own `ast` (`nim r tests/cgen/tparse.nim`)
```

`nimble test` checks the golden files and error messages, and runs the Nim checker over every example and case. If a Python with Cython is available (`NIMTOCY_PYTHON=/path/to/python`, default `python3`), it also compiles every generated module. For cases that have a `_check.py`, it builds an extension module and runs the check against it. It also compiles every generated module with the C backend; with a C compiler and a Python 3.15 or later (`NIMTOCY_PYTHON_ABI3T`, else `python3.15t` and `python3.15`), it builds the test cases as `.abi3t.so` once and runs the checks with each of those Pythons.

The compiler's parser comes from the Nim sources. `config.nims` uses the running compiler's tree if it is complete. Otherwise (Homebrew ships it without `dist/`) it falls back to the nimble `nim` package (`nimble install nim`).
