# NimToCy

NimToCy turns Nim into Python extension modules. You write a `.nim` file, in Nim, typed and checked by Nim's own checker, and get a module that Python imports. There are two back ends:

- **Cython** (the default): NimToCy writes Cython in pure-Python mode, `name.py` (the code, with `@cython.cfunc`, `cython.pointer[...]` and the like) and `name.pxd` (the C declarations: `cdef class` layouts, structs, enums, exported signatures), which Cython 3 compiles.
- **nimc** (`--c`): NimToCy writes C itself, one self-contained `name.c` that serves three targets: Python 3.15's free-threaded stable ABI (`abi3t`, which Cython does not target), 3.12's limited API (run by 3.12 through 3.14 with the GIL), and the full API of a free-threaded Python. See [The C back end](#the-c-back-end).

Both build the same module from the same source; the test cases check the two against each other.

The code is Nim, and most of it means what it means in Nim. [How it differs from regular Nim](#how-it-differs-from-regular-nim) is the part to read first; the [Reference](#reference) after it gives every mapping in detail.

**Requirements:** Nim 2.4, with its compiler sources (see [Layout](#layout)), and Cython 3 to compile the Cython output.

```sh
nimble build
./nimtocy examples/codec_context.nim          # writes codec_context.py/.pxd
./nimtocy --stdout examples/codec_context.nim # print instead
./nimtocy -o:build --cython src/*.nim         # also run `cython` on the output
./nimtocy -o:build --c src/*.nim              # or write C without Cython, for abi3t, 3.12+ or a free-threaded Python
./nimtocy -o:generated -p:. av include        # whole trees: generated/av/..., generated/include/...
./nimtocy --check -p:examples examples/filters.nim  # type-check with `nim check`
./nimtocy --check:on -p:examples examples/*.nim     # translate and type-check
nimble test
```

Translate a project in one run, by naming its files or directories together: the modules they import are then read once, and one run reports every file's errors. `-p:DIR` adds a search path (to find `libav.nim`, say). An output file whose content would not change is not rewritten, so Cython and the C compiler rebuild only what did change. The results of compile-time evaluation (`when`, `{.compileTime.}`) are kept in the temp dir between runs; `NIMTOCY_NO_CACHE=1` turns that off.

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

## How It Differs from Regular Nim

The source is real Nim: NimToCy reads it with Nim's own parser, and `--check` runs Nim's own `nim check` over it. Where Nim and Python disagree, NimToCy follows Nim or rejects the code. What changes is what the code runs on. There is no Nim runtime, so memory, strings and containers are Python's; a module adds a vocabulary for Python's side; and a few of Nim's features take a different shape, or are errors, because a Python module can't express them.

### There Is no Nim Runtime

- **Memory is Python's:** reference counted and collected by Python's GC, not Nim's ARC/ORC. A `ref object` is a Cython extension type (`cdef class`), and `=destroy` is its `__dealloc__`. Nim's other hooks, `=copy`, `=sink`, `=dup` and `=wasMoved`, have nothing to hook into, and are errors.
- **The GC can clear fields before `=destroy` runs.** In a reference cycle, Python's GC sets an object's fields to `None` before it frees it, so `=destroy` is checked: it may read a Python field only after testing it for `nil`. See [Destructors and the GC](#destructors-and-the-gc).
- **`string` is Python's `str`.** It is a value still: `s.add x` and `s &= x` give the variable a new str, so nothing else that holds the old one sees the change. `+` on strings is an error, as in Nim; join them with `&`.
- **Tables and sets are references.** `Table`, `OrderedTable` and `HashSet` are Python's `dict` and `set`, so, unlike Nim's, they are not copied on assignment: copy one with `PyDict(d)` or `PySet(s)` where Nim would. A `seq` of Python values is a `list`, copied as Nim copies a `seq`; a `seq` of C values (`seq[int]`, `seq[cdouble]`, ...) is Nim's own layout, a length and a buffer of items.
- **The standard library is not there.** Python's is, through `py/` imports (`from py/os import fspath`). Of Nim's, NimToCy gives Python these, each only where its module is imported, as in Nim:
  - `std/math`: the procs of floats that Nim imports from C's `<math.h>` (`sqrt`, `ln`, `pow`, `sin`, `arctan2`, `floor`, `round`, ...) are C's, cimported from `libc.math`, with the `f` ones (`sqrtf`) for `float32`. So `round` rounds half away from 0 and gives a float, as Nim's does, not Python's, which rounds half to even and gives an int.
  - `std/strutils`: `toUpperAscii` and `toLowerAscii`.
  - `std/algorithm`: `sorted`, `reversed`, `sort`, `reverse`, `isSorted`, `lowerBound`, `upperBound` and `binarySearch`, of Python's lists.
  - `std/bitops`: `bitand`, `bitor`, `bitxor` and `bitnot`, always `&`, `|`, `^` and `~`.
  - `std/strformat`: `&"..."` is an f-string, with Python's format specifications (`&"{x!r:>8}"`).
  - `Inf`, `NegInf` and `NaN` are C's `INFINITY`, `-INFINITY` and `NAN`.

  Other procs of Nim's library, such as `strutils.split` or `sequtils.map`, can't be called when the module runs. A `const` or `static` may still call them: they run when translating.
- **Exceptions are Python's.** Nim's names for them are Python's classes: `CatchableError` and `Defect` are `Exception`, `IndexDefect` `IndexError`, `OverflowDefect` `OverflowError`, `DivByZeroDefect` `ZeroDivisionError`, `AssertionDefect` `AssertionError`, `RangeDefect` `ValueError`, `NilAccessDefect` `AttributeError`, `ObjectConversionDefect` `TypeError`, and `ValueError`, `KeyError`, `OSError`, `IOError` and `EOFError` their own names. Nim's other defects are `Exception`. Any of Python's exception classes may be raised and caught too (`raise TypeError("...")`, `raise X from cause`).
- **`echo` is `print`,** of the items' `str`, side by side (`sep=""`).

### What a Module Adds

A module of declarations, [`src/nimtocy/cy.nim`](src/nimtocy/cy.nim), is imported implicitly when the checker reads the source. It is Python's side, written as Nim:

- **Python's types:** `PyObject` (any object), `PyDict`, `PyList`, `PySet`, `PyTuple`, `PyBytes`, `PyInt`, `PyFloat`, `PyBool`, and typed forms (`PyListOf[T]`, `PyDictOf[K, V]`, `OrNone[T]`, `PyUnion[A, B]`, `(A, B)`), `MemoryView[T]`, `Iterator[T]`, `PyKwargs`. See [Types](#types).
- **Python's names for a proc:** `{.def.}` is a Python function or method, `{.cpdef.}` both a C and a Python one, and a plain `proc` a C function (`cdef`), which Python can't call. See [Procs](#procs).
- **Python's special methods** are spelled `` `=name` ``: `` `=init` `` is `__init__`, `` `=repr` `` `__repr__`; `$`, `len`, `` `[]` `` and `contains` are `__str__`, `__len__`, `__getitem__` and `__contains__`. See [Python-level constructs](#python-level-constructs).
- **Class and field pragmas:** `{.public.}`, `{.readonly.}`, `{.property.}`, `{.pyclass.}`, `{.final.}`, `{.noGcClear.}`, `{.exceptval: v.}` and others, each Cython's own (`public`, `@property`, `@cython.final`, ...).
- **C's `const`:** Nim has no `const` qualifier, so it is a type: `ptr Const[T]` is `const T *`.
- **The GIL:** `{.nogil.}`, `{.withGil.}`, and `releaseGil:` and `acquireGil:` blocks. See [GIL annotations](#gil-annotations).
- **Python's imports:** `import py/numpy as np` and `from py/os import fspath` are Python's `import`s. `import m` and `from m import X` of a Nim module are cimports, and `from libav as lib import X` writes `cimport libav as lib`, with `X` read as `lib.X`.

C libraries are declared in Nim's usual FFI style (`importc`, `header`), and become `cdef extern from` blocks: see [C declarations](#c-declarations).

### Python's Syntax in Nim Source

Some of Python's syntax is valid Nim syntax, and the checker accepts it with Python's meaning, so a module can say what Nim can't express:

- `[a, b]`, `{a, b}` and `{k: v}` are Python's list, set and dict, of any values (a list of like C values is still a C array). In `x in {1, 2}` of int literals, the set is Python's where `x` is a Python object, so any ints work (`-4`, `300`), and Nim's own where `x` is a number.
- `with x as y:`, `global x`, `del x`, `raise E from e`, `a is b` and `a isnot b`, `yieldFrom x`, `a[i, j]`.
- Python's builtins: `isinstance`, `getattr`, `hasattr`, `str`, `dict`, `list`, `bytes`, `zip`, `range(n)` as a value, and calls with `*args` and `**kwargs`. `print`, `sorted` and `reversed` need `from py/builtins import ...`, since Nim's `echo` and `std/algorithm` are there.
- `b"..."` is a bytes literal, and `pyOr(a, b)`/`pyAnd(a, b)` are Python's value-returning `or` and `and`.
- `(var y = f(); y != nil)` declares `y` inside an expression: Python's `(y := f()) is not None`.

Python's comprehensions (`[x for x in xs]`) are not Nim syntax: write the loop. A loop that only fills a new list, set or dict becomes a comprehension in the output anyway (see **Loops**).

### Nim That Takes Another Shape

A Python module can't express everything a Nim module can. These work, but differently from regular Nim, or only in a narrower form:

- **One proc per name:** a Python module has one function of each name. Procs of one name may be imported from different modules (each is cimported as `module_f`, and a call goes to the one whose first parameter is nearest the argument's class), but two procs of one name in one module are an error. So are two names that differ only in case or `_`, which Nim treats as one.
- **`C(x)` of a class:** where `x` is of a class that `C` derives from, or one that derives from `C`, it is Nim's conversion, the object itself, not a call of the class: `Base(sub)` is `sub`, and `Sub(base)` checks that the object is a `Sub` (TypeError if not; `nil` passes). Any other `C(x)` calls the class, as Python does.
- **Only `method` dispatches:** a `method` is a cdef method in its class's vtable, which a subclass overrides. A `proc` of a class is a plain function of the module, and a `proc` named like a method of the class or its base is an error.
- **Default arguments** must be constants, conversions of constants (`cint(3)`) or `seq`s of them (`@[]`, `@[1, 2]`). Python makes a default once, when the function is defined, and Nim at each call, so a default that calls a proc or makes an object, list, dict, set or bytearray is an error: make the value in the body.
- **Templates and compile-time procs** are not emitted: a `{.compileTime.}` proc's calls, and a template's whose arguments are all `static`, are replaced by their values. Other templates are errors.
- **`var` parameters of Python types** (`acc: var PyObject`) need a cdef proc. In Cython, which can't take an object variable's address, the proc returns the new value along with its result and the call stores it, so the caller's variable changes when the proc returns, not before. A raise after the change loses it.
- **`cpuEndian`** is read from Python's `PY_BIG_ENDIAN` where the C compiler runs, not folded to the translating machine's byte order.
- **`isMainModule` is false:** an extension module is imported.
- **Closures** are Nim's in nimc, sharing the variables they read with the proc that made them; in Cython they are Python's nested functions.

### Nim That Is an Error Here

Some code that Nim compiles is an error, because its answer is already known or because Python would read it another way:

- A comparison whose answer the types decide, such as `s == 3` of a `str`, `u < 0` of an unsigned `u`, or `x == nil` of a C number (see [Comparisons the types decide](#statements-and-expressions)).
- A negative literal index, `x[-1]`, on a list, str or C array.
- `` `=del` `` on a cdef class: Cython drops `__del__` from limited-API builds for Python before 3.15. Free resources in `=destroy`.
- `declared` and `compiles` in a `when`, whose evaluation doesn't see the module's other declarations.

Not supported yet: `mitems` and `mpairs`, a `seq` field or a module's `seq`, a `seq` that a closure shares (in nimc), comprehension syntax, and Nim's other hooks.

## Reference

### Types

| Nim | `.pxd` | `.py` |
|---|---|---|
| `int` / `uint` | `Py_ssize_t` / `size_t` | `cython.Py_ssize_t` / `cython.size_t` |
| `cint`, `cuint`, `clong`, `clonglong`, `cuchar`, ... | the C type | `cython.int`, `cython.longlong`, ... |
| `int8`, `uint8`, `int16`, ... `uint64` | `int8_t`, `uint8_t`, `int16_t`, ... `uint64_t` (cimported from `libc.stdint` automatically) | the same |
| `float`/`float64`, `float32` | `double`, `float` | `cython.double`, `cython.float` |
| `char` | `unsigned char`: `0 .. 255` to Python, as Nim's `ord` has it; C's `char` where a pointer or array holds it (a `cstring`'s) | `cython.uchar` |
| `bool` | C99 `bool`, as `c_bool` (cimported from `libc.stdbool` automatically) | `c_bool` |
| `bint` | `bint` (a C `int`) | `cython.bint` |
| `ptr T`, `pointer`, `cstring` | `T *`, `void *`, `char *` | `cython.pointer[T]` |
| `Const[T]` | `const T` | `cython.const[T]` |
| `array[N, T]` | `T x[N]` | `T[N]` |
| `PyObject`, `PyDict`, `PyList`, `PyStr`/`string`, `PyTuple`, `PyBytes`, `seq[T]`, `Table[K, V]`, `HashSet[T]` | `object`, `dict`, `list`, `str`, ... (a `seq` is a value; a `PyList`, dict or set a reference: see [Statements and expressions](#statements-and-expressions)) | same |
| `PyInt`, `PyBool`, a class imported from `py/`, a `{.pyclass.}`, a union, `Iterator[T]` | `object` (a C declaration has no other spelling; `int` and `bool` mean something else there) | `int`, `bool`, ... — but `object` in the signature of a function the `.pxd` declares, which must agree with it |
| `PyFloat` | `double` | `float` (which Cython reads as `double`) |
| `type X = ref object [of B]` | `cdef class X(B)` | `@cython.cclass class X(B)` |
| `type X = object` | `cdef struct X` | used via the `.pxd` |
| `type X = enum` | `cdef enum X` | |
| `type X {.size: 1.} = enum` | `cdef enum:` of its values and `ctypedef unsigned char X` | Kept in that many bytes, as Nim keeps it, so a struct with one has C's layout (`{.size: 2.}` `unsigned short`, `8` `unsigned long long`, signed where a value is negative; `4` stays C's enum) |
| `set[E]`, `E` an enum of the module's (no explicit values, at most 64 members) | a bit set, as in Nim: `uint8_t` for up to 8 members, then `uint16_t`, `uint32_t`, `uint64_t` | the same. `s.incl a` is `s \|= 1`, `s.excl a` is `s &= ~1`, `a in s` is `(s & 1) != 0`, `{a, b}` is `3`, `{}` is `0`; `+`, `*`, `-` are `\|`, `&`, `& ~` |
| `type X = cint` | `ctypedef int X` | |
| `OrNone[T]`, `PyUnion[A, B]`, `PyListOf[T]`, `PyDictOf[K, V]`, `(A, B)` | | `T \| None`, `A \| B`, `list[T]`, `dict[K, V]`, `tuple[A, B]` |
| `MemoryView[T]`, `MemoryViewC[T]` | | `T[:]`, `T[::1]` |
| `type Value* = PyStr \| PyInt \| Fraction` | | `Value: TypeAlias = str \| int \| Fraction` (with `from typing import TypeAlias`). A parameter of that type is any object to Cython. |

**Fields:** as in Nim, a field of an exported class can be used from another module only if it is declared `x*`; using a field without `*` from another module is an error. (Every field is in the `.pxd` regardless, since Cython needs the whole object layout there.) A field is visible to Python only with `{.public.}` (read and write) or `{.readonly.}`, and such a field needs no `*`. A class without `*` lives only in the `.py`; there `x*` is a shorthand for `{.public.}`.

A class's fields are declared to Cython widest first (64-bit scalars, then pointers and Python objects, `long`, 4-, 2- and 1-byte types), so the object has no padding between its fields on any platform, 32-bit and Windows included. Order them in the Nim source however reads best; fields of one width keep that order. A struct held by value counts as its widest member. Plain `object` structs are never reordered: their layout is C's.

### Procs

| Nim | Output |
|---|---|
| `proc` / `func` | `@cython.cfunc` (`cdef`). If exported with `*`, it is also declared in the `.pxd`. |
| `{.cpdef.}` | `@cython.ccall` (`cpdef`) |
| `{.def.}` | A plain `def` |
| `{.inline.}`, `{.nogil.}`, `{.raises: [].}` | `@cython.inline`, `@cython.nogil`, `@cython.exceptval(check=False)` (`noexcept`) on a cdef proc |
| `method m(self: C, ...)` | A cdef method of class `C`, always declared in the `.pxd`, because Cython requires it; see [Python-level constructs](#python-level-constructs) for how methods map. |
| `let PyDunderAll = [...]` | `__all__ = [...]` |
| `` `=x` ``, `x` one of Python's special names (its data model's methods, and attributes such as `name`, `qualname`, `module`, `doc`, `dict`, `mro`) | `__x__`. `` x.`=name` `` is `x.__name__`; ``proc `=lt`(self: C; other: auto): bool`` is `def __lt__(self, other)`, a Python method without `{.def.}`; ``proc `=new`(cls: typedesc[C]; ...)`` is `def __new__(cls, ...)`; a field `` `=weakref`: PyObject `` makes a `cdef class` weakly referenceable. Python's spelling is kept (`=class_getitem`), and any other `` `=x` `` is an error. For a name of your own, or for `__copy__` and `__deepcopy__`, give the proc `{.exportc: "__x__".}`. |
| `proc f(...): T {.compileTime.}` | Not emitted. The proc is plain Nim, run by `nim` when translating; each call `f(args)` is replaced by its result (a number, bool or string literal). |
| `template f*(a, b: static[T]): R = ...` | Not emitted, as a `{.compileTime.}` proc: each call is a constant, which `nim` computes when translating, e.g. `MKTAG('a', 'v', 'c', '1')` becomes `828601953`. Another module can import both, unqualified or as `m.f(...)`. Other templates are errors. |
| `x.className`, `x.classModule` | `x.__class__.__name__`, `x.__class__.__module__` |
| On a class: `` `$` ``, `len`, `` `[]` ``, `` `[]=` ``, `` `=del`(self, key) ``, `contains`, `iterator items`, ``proc `=getbuffer`(self: C; view: ptr Py_buffer; flags: cint)``, ``proc `=releasebuffer`(self: C; view: ptr Py_buffer)`` | `__str__`, `__len__`, `__getitem__`, `__setitem__`, `__delitem__`, `__contains__`, `__iter__`, and the buffer protocol's `__getbuffer__`, `__releasebuffer__` |
| `proc f(...): T {.def.}` | `def f(...) -> T` when `T` is a C type, which Cython converts the result to. A Python type (`PyStr`, a class, `OrNone[...]`) is not annotated: on a `def` Cython would only add a runtime type check, and callers see a Python object either way. `cdef`/`cpdef` procs always carry their return type. |
| `proc x(self: C): T {.def, property.}` with a doc comment | The docstring ends with `:type: T`, as Python sees `T` (`int`, `float`, `bool`, `str \| None`, a class name), unless the comment has its own `:type:` line or `T` is `auto`, `PyObject` or a pointer. A hand-written `:type:` may be more specific, but it is an error for it to disagree with `T` about `None`. |
| ``proc `=init`(self: C, ...)``, ``proc `=cinit`(self: C, ...)`` | `def __init__(self, ...)` and `def __cinit__(self, ...)`, the C-level constructor of a `cdef class` (neither is a Nim hook, but they are named like one). `` super().`=init`(args) `` calls the base's `__init__`. |
| ``proc `=destroy`(self: C)`` | `def __dealloc__(self)`, Cython's destructor for a `cdef class`; see [Destructors and the GC](#destructors-and-the-gc) |
| ``proc `=del`(self: C)`` | An error on a cdef class: `__del__`, Python's finalizer, which Cython drops from limited-API builds for Python before 3.15, without a word. Free resources in `=destroy` instead. On a `{.pyclass.}` it is `def __del__(self)`; with a key, `` `=del`(self, key) `` is `__delitem__`. |
| `result` | Declared with Nim's zero value (`0`, `NULL`, an empty list/dict/set/string, else `None`) and returned at the end. |
| Trailing expression, also inside `if`/`case` | Returned |
| Default arguments | `=*` in the `.pxd`. Only a constant, a conversion (`cint(3)`) or a `seq` of constants (`@[]`, `@[1, 2]`, a value no call can change); see [Nim that takes another shape](#nim-that-takes-another-shape). |
| `{.raises: [...].}` | Checked, as in Nim: a proc may raise only what it lists. A call into Python, a Python value's truth, iterating or unpacking one, and taking one as a C type may each raise `Exception`. An override may raise only what the method it overrides allows. An imported C function reports an exception only through an error value (`{.exceptval: v.}`), or declares `{.raises: [].}`. |

### Statements and Expressions

- **Locals:** a typed local is declared where it is first assigned, `x: cython.int = 0`, when that assignment is a statement of the function body itself and nothing earlier mentions the name. Otherwise (first assigned inside a block, say) its declaration is moved to the top of the function, as Cython wants. A name redeclared with a different type in another block is renamed. A local is typed as Nim types it where its value is a number or a bool, literal or not: `var i = 0` is an `int`, a `Py_ssize_t`, and `var done = false` a `bool`. Other literals (a str, a list) stay Python objects.
- **Literals:** `nil` becomes `cython.NULL` where a pointer is expected (assignments, comparisons, arguments, returns) and `None` elsewhere.
- **Pointers:** `addr x` becomes `cython.address(x)`, `p[]` becomes `p[0]`, `cast[T](x)` becomes `cython.cast(T, x)`, and a conversion `cint(x)` (or `x.cint`) becomes a cast.
- **Type tests:** `x of T` is `isinstance(x, T)`, and `x of A or x of B` is `isinstance(x, (A, B))`. As in Nim, `T` must be an object type: a class, or one of cy.nim's `PyObject` types (`PyInt`, `PyList`, ...). `PyStr` is a `string`, so test it, and names imported from Python, with `isinstance`. Inside `if x of Kid:` (or `x of Kid and ...`), a variable `x` of a class above `Kid` is a `Kid`, written `cython.cast(Kid, x)`, so its fields and procs are `Kid`'s, unexported ones included; not where the branch assigns to `x`.
- **Operators:** `and`/`or`/`not`/`xor` are bitwise on integers and logical otherwise, as in Nim: `flags and MASK` is `flags & MASK`, `x = x or BIT` is `x |= BIT`, and `not MASK` is `~MASK`. An integer variable also decides for an operand whose type is unknown; an integer literal does not, so `value or 0` stays Python's `or`. Test a mask with `(x and M) != 0` or `== 0`, since `not` on an integer flips its bits. `x = bitor(x, y)` becomes `x |= y`. `div`, `mod` and `shl`/`shr` are translated, with parentheses added where Nim's precedence differs from Python's. Strings are joined with `&` and `&=` (Python's `+` and `+=`); as in Nim, `+` and `+=` on a `str`, `bytes` or `bytearray` are errors.
- **`round(x, places)`** is Nim's, `round(x * 10^places) / 10^places`, so `round(2.675, 2)` is 2.68 (2.675 × 100 is 267.5 in a double), where Python's decimal rounding gives 2.67.
- **Blocks:** `block:` is its statements, in a scope of their own. A block that a `break` leaves (`block name:` with `break name`, or a bare `break` directly in it) is written `while True:` with a `break` at its end; from inside a loop of the block, a C flag carries the `break` out, and so a `continue` to the loop around the block. `let v = block: ...`, `v = block: ...` and `return block: ...` take the block's last expression; such a block can't be left by `break`.
- **Scope:** a local belongs to the block that declares it, as in Nim. Using it after that block has ended (a `var` in one branch of an `if`, assigned in the other; a loop variable after its loop) is an error, though Python would allow it: declare it before the block. `releaseGil:` and `acquireGil:` are templates, not blocks, so what they declare stays visible. A local or loop variable that shadows one still in scope gets its own Python name, so the outer one keeps its value.
- **Assertions:** `assert c, msg` is Python's `assert`: off when Python runs with `-O`, condition and all, as Nim's is with `--assertions:off`. (nimc reads `sys.flags.optimize` as the module starts; C built with `-DNIMTOCY_WITHOUT_ASSERTIONS` drops it, as Cython's `CYTHON_WITHOUT_ASSERTIONS` does.) `doAssert` is always on, as in Nim: `if not c: raise AssertionError(msg)`. Either raises `AssertionError` with the message alone, not Nim's text of the condition.
- **Immutability:** as in Nim, parameters (but `sink` ones), `let`s and loop variables can't be assigned, nor can what they hold by value: a field or item of a C struct or array, or a list, which `add`, `xs[i] = v`, `del xs[i]` and Python's in-place methods (`append`, `extend`, `insert`, `pop`, `remove`, `clear`, `sort`, `reverse`) change. To change a copy, shadow it: `var x = x` (for a list, `x = list(x)`).
- **A `seq` is a value, a `PyList` a reference:** a `seq[T]` or `bytearray` is a value, as in Nim. Storing one that something else holds (a parameter, field, item, global or `lent` result) copies it, as `list(a)`: `var b = a`, `b = a`, `Box(items: a)`, `xs.add a`, a `sink` argument, and returning a parameter or a field; and a parameter's or a `let`'s is not changed. Nothing is copied where Nim would move instead: a new value, or the proc's own variable read for the last time (not in a loop it outlives, nor by a closure or a `defer`). Nor is a location that gets a new value on the next line (`let b = self.xs` then `self.xs = []`). A `PyList` or `PyListOf[T]` is a reference, as Python's list is and as cy.nim declares it: never copied, and a parameter's may be changed (`xs.add 1` changes the caller's list). Copy one with `PyList(xs)`.
- **A `seq` of C values** (`seq[int]`, `seq[cdouble]`, `seq[char]`, `seq[bool]`, `seq[Color]` of a C enum, `seq[ptr T]` of C pointers) is not a list: as in Nim, it is a length and a pointer to its capacity and items, allocated with `PyMem_*` and freed when its owner is (in Cython a small cdef class, `_ntc_Seq_<item>`, that Python's refcounting frees; in nimc a C struct that the function holding it frees as it ends, a generator's when it is let go). Indexes are checked, with Nim's messages, as `IndexError`. `newSeq`, `newSeqOfCap`, `@[...]`, `@arr`, `len`, `high`, `add`, `setLen`, `pop`, `&`, `&=`, `==`, `in`, `$`, `[]`, `[]=`, slices, `for x in s` and `for i, x in s` work on one; `s.toPy` makes a list. A def proc takes any iterable of the items for a seq parameter and returns a list for a seq result. Not yet: a seq field, a module's seq, one a closure shares (in nimc), a seq of Python objects (an error), and `mitems`.
- **`{.cursor.}`:** as in Nim, a local declared `{.cursor.}` borrows its value: `var c {.cursor.} = xs` and `c = ys` copy nothing, and the cursor is never freed or moved from, so storing what it reads elsewhere (`var b = c`, `result = c`) copies it. It is unchecked, as Nim's is: the owner must outlive the cursor, and a seq must not grow or shrink through either while the cursor reads it. A new value it is given (`let c {.cursor.} = f()`) is held until the cursor gets another. For a Python object, nimc skips its reference counting; Cython keeps it.
- **`sink` and `lent`:** a `sink T` parameter is the proc's own, which it may change; callers copy into it unless their last read moves it (Python callers pass their own). A `lent T` result is the location itself, not a copy: as in Nim, one reached from the first parameter or a global, or through a class instance (`self.items`). A caller that stores it copies it; one that only reads it (`len(b.items())`) doesn't.
- **Dicts and sets are references,** as lists are: `PyDict`, `PySet`, their `Of` forms and `PyKwargs` are Nim's `TableRef` and `ref HashSet`, never copied, as in Python: a getter that returns a field's dict hands the caller that dict (`container.metadata["title"] = ...`). `Table`, `OrderedTable` and `HashSet` become the same `dict` and `set`, so they are references too; copy one with `PyDict(d)` or `PySet(s)` where Nim would.
- **Conditions:** as in Nim, a C pointer or a class instance is not a `bool`: test it with `== nil` or `!= nil` (`cython.NULL` or `None` in Python). A Python value (`PyObject`, `PyList`, `PyStr`, ...) keeps Python's truthiness, so `if xs:` tests for an empty list. Where a class has `=bool` or `len`, which Python's truth test would call, call it yourself.
- **`var` parameters:** a cdef proc (or an imported C function) may take `x: var T` of a C type, passed by reference as Nim does: a pointer that the body reads and writes as `x[0]`, and that callers fill with `cython.address(v)`. The argument must be a variable that may be changed. A module's cdef proc may also take `var` of a Python type (`acc: var PyObject`, `b: var Box`), given a variable or a field. nimc passes it as Nim does, as a `PyObject **`. Cython can't take the address of an object variable, so there the proc returns the new value along with its result, and the call stores it: `r, acc = grow(acc, 5)`. Such a call must be a statement, or the whole value of an assignment, a `let`/`var`, a `return` or a `discard`. In Cython the caller's variable changes only when the proc returns. A raise after the change loses it, and the proc sees the caller's variable (a global, say) unchanged until then. A change in a `finally` or `defer`, and one variable passed to two such parameters, are errors. Python callers can't pass a variable, so `var` on a def or cpdef proc is an error.
- **Discarding:** as in Nim, a value may not be thrown away silently. A call or expression used as a statement is an error when it has a value; write `discard f(x)`, or mark the proc `{.discardable.}` when callers usually ignore its result (an error-checking helper, say). Only what NimToCy can type is checked: a call into Python (an untyped or `auto` callee) is not.
- **Comparisons the types decide:** a comparison whose answer the types already give is an error. That covers `==`/`!=` of values that are never equal: a `str` with a number, `bytes`, a `list` or another builtin (`s == 3`), two of Python's unlike builtins (`list` and `dict`), two unlike enums, an enum or C number with a `str`, a pointer with a Python object, and two `{.final.}` classes without `=eq` when neither derives from the other. It also covers `nil` compared with a value that is never nil: a C number, `bool` or enum, or a parameter of `PyStr`, `PyList` and the like (a field, or a variable declared without a value, may hold None). An integer compared with a literal it can never reach is an error too: `u == -1` or `u < 0` of an unsigned `u`, `i == 300` of an `int8`. And so is `c of Dog` when `c` is a `Cat` and neither class derives from the other (a cdef class has one base). A class that is not final, or that defines `=eq`, may equal anything.
- **Limits:** `high(T)` and `low(T)` of an integer type are C's names for them, cimported when used: `high(int32)` is `INT32_MAX`, `low(cint)` is `INT_MIN`, `high(int)` is `PTRDIFF_MAX` (a `Py_ssize_t`), and `low` of an unsigned type is `0`.
- **Loops:** `for i in a..b`, `a..<b`, `countup` and `countdown` become `range(...)` with a typed counter. `for i, x in xs` and `xs.pairs` are Nim's `pairs`: a class's own `pairs` iterator becomes `xs.pairs()`, a dict `.items()`, a list, tuple, `str`, `bytes` or `bytearray` (typed or not) `enumerate(xs)` with a C integer index, and a C array a counted loop. Python's `enumerate` is not declared, as Nim has none: `for i, x in xs` is it. Two loop variables over a value of unknown type unpack its items, as in Python. A loop over a C array is always counted, since Cython cannot iterate one whose length it does not know. `mitems` and `mpairs` are unsupported. A list made empty (`var xs = PyList()`, or `xs = PyList()`) and then filled by the loop that follows, which only adds to it (`xs.add e`, through more loops and `if`s without `else`, an `if` perhaps after a `let`, which becomes `:=` in its condition), becomes a list comprehension, which Python runs faster; so does a set (`PySet()`, `s.incl e`), and a dict (`PyDict()` or `{:}`, `d[k] = v`). Not over a C array, nor after an assignment inside a `try`, where a caught exception would show what the loop made so far. A list declared for the loop and then read only once, as what `tuple`, `PyTuple`, `sum`, `min`, `max`, `sorted` or `sep.join` is given in the next statement, becomes a generator expression there: `sum(len(x) for x in ys)`. (At module level, the list stays a global.) (Not `any` or `all`, which stop early: the loop computes every item.) Comprehensions iterate the same way, and their variables are typed as a loop's are.
- **Indexing:** `x[a..b]`, `x[a..<b]`, `x[a..^1]` and `x[^1]` become Python slices and indexes. As in Nim, `^1` is the last item and `^0` is out of bounds. In a C array of `N`, `a[^k]` is `a[N - k]` (Cython doesn't count from a C array's end, and would read before its start); a pointer has no end to count from. A negative literal index, `x[-1]`, is an error on a list, tuple, `str`, `bytes`, `bytearray`, C array or memoryview, where Python would count from the end but Nim would fail. It is still allowed on a pointer (C pointer arithmetic) and on a dict or other Python object, where it may be a key.
- **`when`:** the branch Nim would compile is chosen when translating, and only it is translated, in statements, expressions, object fields and at module level (where a branch may declare procs and types). A condition may use `defined(X)` (set with `-d:X`, as with `nim`; platform symbols such as `posix` are the host's), the module's consts and `{.compileTime.}` procs declared before it, and `isMainModule`, which is false (an extension module is imported). Other conditions are evaluated by `nim`, like `{.compileTime.}` calls. `declared` and `compiles` are errors: the evaluation does not see the module's other declarations.
- **Computed when translating:** a `const` whose value calls Nim's procs (`const primes = sorted([7, 2, 5, 3])`, `"b a".split(' ').sorted`) is computed by `nim`, as Nim computes it when compiling, and written as its value: `primes = [2, 3, 5, 7]`, with no `{.compileTime.}`. So is `static(e)`. A `static:` block, at module level or in a proc, runs when translating: a failed `doAssert` is an error, and what it echoes is shown. A value Nim computes is a number, bool, string or character, or a seq, array or tuple of them. A const that holds a Python literal (`["b", "a"]`, a list of strs, or tuples) is a Python object, made when the module is imported; nimc can't make one with a call, and says to use `let`.
- **`cpuEndian`:** unlike other consts, Nim folds it to the byte order of the host that is translating, which may differ from the one that later builds the generated source. So it (and a comparison with `bigEndian`/`littleEndian`) is read instead from Python's own `PY_BIG_ENDIAN` (`Python.h`), decided where the C compiler runs.
- **Overloads:** Nim picks among procs of one name by their arguments; a Python module has one name per function. Procs of one name from different modules may be imported (or one declared locally): each imported one is cimported as `module_f`, and a call goes to the one whose first parameter is nearest the argument's class. Two procs of one name in one module are an error, and so are two methods of one name in one class (Python keeps only the last), including names that differ only in case or `_`, which Nim treats as one. A property's setter `` `x=` `` may share its getter's name.

A name that Nim can't tell apart from another (`py_result`/`pyResult`, or `result`) must be spelled differently in the Nim source.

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

### Python-Level Constructs

| Nim | Python / Cython |
|---|---|
| `method m(self: C; ...) {.base.}`, where `C` is a class of the module | a cdef method of `C`, in its vtable: a subclass overrides it with `method m(self: D; ...)`. With `{.cpdef.}`, a cpdef method, which Python can call. |
| `proc m(self: C; ...)` | a plain cdef function of the module, called as `m(x)` or `x.m()`. Only `method` makes a vtable entry: a cpdef `proc` of `C` is an error, and so is a `proc` named like a method of `C` or its base. |
| `proc m(self: C; ...) {.def.}` | a Python method of `C`, and a cdef function `_C_m` of its body, which the method calls. Nim's calls (`x.m()`, `m(x)`, on `x` of a class) call `_C_m` directly: as in Nim, only `method` dispatches dynamically, so a Python subclass's `m` is Python's to call. A subclass's `proc m {.def.}` is an error (Nim's calls through `C` would run `C`'s): declare both with `method`. A proc that takes `*args` or keyword-only arguments stays a method alone, as does a call that spreads `*args`. Named arguments are passed in the parameters' order, as Nim evaluates them, with a skipped parameter's default (from another module, only a literal default: else the call is the method's). |
| `proc p(self: C): T {.def, property.}`, ``proc `p=`(self: C; v: T) {.def.}`` | a Python property of `C`, whose getter and setter call cdef functions `_C_p` and `_C_p_setter`; Nim's reads of `x.p` and assignments to it call those directly. A subclass's property of the same name is an error: Cython has no cdef properties, so have `C`'s call a `method` that the subclass overrides. |
| `{.property.}`, special methods (`=init`, `$`, `len`, ...) | a Python method of `C`, written with `proc`; a special method declared with `method` is an error, since Python, not a vtable, dispatches it. In limited-API builds, Cython leaves the docstring of a special method that only fills a type slot (`__init__`, `__getitem__`, `__eq__`, ...) as an unused C string, so such a module's `.pxd` turns off GCC's and Clang's `-Wunused-const-variable` for its own C file. |
| `proc f(_: typedesc[C])`, called `C.f()`; `proc f(cls: typedesc[C]) {.classmethod.}` | `@staticmethod`; `@classmethod`, whose `cls` is the class it is called on (maybe a subclass). `=init_subclass` and `=class_getitem` are class methods without the pragma, and `=new` takes `cls` with none, as in Python. |
| `proc x(self: C): T {.property.}` and ``proc `x=`(self: C; v: T)`` | `@property` and its setter |
| `type P {.pyclass.} = ref object of B` (or `{.bases: [A, B].}`) | a plain Python `class`; fields with defaults are class attributes. With no base, decorator or `__init__` of its own, an `__init__` taking the other fields is generated. |
| `{.exceptval: v.}`, `{.exceptvalCheck: v.}`, `{.final.}`, `{.binding.}`, `{.decorator: expr.}` | `except v`, `except? v`, `@cython.final`, ... As Cython requires, a `{.final.}` cpdef method must be in a `{.final.}` class. |
| `auto` parameter / return | untyped (`object`) |
| `args: varargs[T]`, `kw: PyKwargs`, `_: KwOnly`, `_: PosOnly` | `*args`, `**kw`, `*`, `/` |
| `iterator` | a generator; `yieldFrom x` is `yield from x`, and so is `for x in gen(): yield x` of a generator (an `iterator`, or a class with `iterator items`) |
| `var xs = PyList()`, then `for x in ys: (if c: xs.add f(x))` | `xs = [f(x) for x in ys if c]`, and so for a set (`s.incl e`) and a dict (`d[k] = v`): see **Loops** |
| `&"{x!r:>8}"`, `b"..."` | f-strings, bytes literals |
| `with x as y:`, `global x`, `del x`, `raise E from e` | the Python statements |
| `(var y = f(); y != nil)`, `(let y = f(); y)` | `(y := f()) is not None`, `(y := f())`: Nim's statement-list expression declares `y` and Python's `:=` binds it at its first use in the expression after the `;`. `(var y: cint = f(); y > 0)` gives it a C type. |
| nested procs, `from py/m import x` inside a proc | nested functions, local imports |
| `export Name` (of a cimported name) | keeps `Name` cimported in the `.pxd`, in import order |

### C Declarations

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
- **Object results:** an imported function that returns a Python object (`proc PyUnicode_EncodeFSDefault(u: PyObject): PyBytes {.importc, header: "Python.h".}`) gives a new reference, and NULL means it raised, as Cython's `object` result does. One that returns a borrowed reference (`PyTuple_GetItem`) says `{.borrowed.}`: Cython declares it `PyObject *... except NULL` and casts it to `object` where it is called, and nimc takes a reference of its own.
- **Declaration-only modules:** a module with nothing but declarations, like [`examples/libav.nim`](examples/libav.nim), produces only a `.pxd`. Other modules `from libav as lib import ...` it, and the Nim checker reads the same file.

### GIL Annotations

|         Nim          |   Cython  |
|----------------------|-----------|
| `proc f() {.nogil.}` | `@cython.nogil` / `... nogil` |
| `proc cb() {.withGil.}` (callbacks from C threads) | `@cython.with_gil` / `... with gil` |
| `releaseGil:` block | `with cython.nogil:` |
| `acquireGil:` block (inside a released region) | `with cython.gil:` |
| `nogil` on extern functions | `cdef extern from "h" nogil:` or per-function `nogil` |

The blocks aren't called `nogil:`/`gil:` because a template named `nogil` would shadow the `{.nogil.}` pragma inside `{.push.}`.

Cython checks at compile time that `nogil` code doesn't touch Python objects. The Nim checker doesn't model the GIL. See [`examples/filters.nim`](examples/filters.nim).

## Type Checking

`nimtocy --check file.nim` runs `nim check` with [`src/nimtocy/cy.nim`](src/nimtocy/cy.nim) imported implicitly. That module describes NimToCy's vocabulary to the checker:
- the Python types (`PyObject`, `PyDict`, ...), with permissive operators, attribute access and conversions;
- `Const[T]`;
- the NimToCy pragmas (`cpdef`, `def`, `readonly`, `public`, `nogil`, `withGil`, `property`, `pyclass`, `exceptval`, ...) and helper types (`OrNone`, `PyListOf`, `KwOnly`, ...);
- the GIL blocks.

The checker catches mistakes the translator alone can't, such as wrong argument types, misspelled fields, missing arguments to C functions and undeclared names (see `tests/checkerrors/`). The translator itself works from the parsed syntax tree.

`--check:on` translates and checks in the same run, and writes nothing for a file the checker finds an error in. Either way, all the files of a run are checked by one `nim check`, which reads each module once, and a check that passed isn't run again until a file, an option or the Nim compiler changes.

What the checker accepts beyond regular Nim:

- **Reading the source:** the checker reads each module as its imports, its types in one type section, a forward declaration of each proc, then the rest (with Nim's experimental `codeReordering`), so declarations can come in any order, as they can for the translator. A file that another one `include`s is checked as part of that one. Where the checker rewrites a line (as for `CPyClass`), columns after that point are off by what it added. `NIMTOCY_KEEP_CHECK=1` leaves the files Nim read in the temp dir, with `nim-command.txt` and `nim-output.txt`.
- **Cython's modules:** `libc/...` and `cpython/...` have no `.nim` file. The checker gets declarations for the common ones from [`src/nimtocy/stubs/`](src/nimtocy/stubs).
- **Modules that import each other** are read as one module, and each message is reported at the line of the file it is from. So within a cycle, a name that one module doesn't export is visible to the others, two of them can't declare a type or variable of one name, and a class of another that a file names without importing it is still undeclared. A name that two of them each keep to themselves gets a name of its own in each (`cinitSentinelIn3`).
- **Names:** `import m as name` gives only `name.x`, so a module's names do not clash with what a `from ... import` gives; a module may import from itself; an `{.anonymous.}` enum's name may be used again in another file; and `` `_ Name` `` is a name like any other.
- **Python's statements:** Python's exception classes and `raise ValueError("...")`, `raise X from cause`, f-strings (`&"{x!r}"`, which may name what is declared below them), `with`, `global`, `del`, `yieldFrom`, `a is b` and `a isnot b` of any two values, `a[i, j]`, `NotImplemented`, and a call of a Python object whose result is left unused. `except X` and `except (X, Y)` of a class that a module makes or imports from Python catch any exception; the names are still checked, and what is no class is an error.
- **Python's literals:** `[a, b]`, `{a, b}` and `{k: v}` are Python's, of any values. Comprehensions and generator expressions (`[for ...]`, `{for ...}`, `(for ...)`) are errors, since they are not Nim: write the loop (see **Loops**). A list of like C values is still a C array, and a list or set of like Python values is a `PyListOf` or `PySetOf` them. Of a Python set, `s.incl x` is `s.add(x)` and `s.excl x` is `s.discard(x)`, as Nim names them. `[nil]` goes where any list is expected.
- **Python's builtins:** `isinstance`, `getattr`, `hasattr`, `str`, `dict`, `list`, `bytes`, `zip`, `property(getter)`, and `range(n)` as a value. `PyDict(x)` inside an f-string is the class called. `print` is declared only by `from py/builtins import print`; Nim's `echo` needs no import. So are `sorted` and `reversed` (`from py/builtins import sorted`): a Nim file has `std/algorithm`'s instead.
- **Python's library in C:** where C has the same function, a call by position is C's, as Python's makes it: `os.fspath(x)` (`PyOS_FSPath`), `os.fsencode(x)`, `threading.get_ident()`, `weakref.ref(x[, f])`, and `bytearray(n)` of a signed C count; nimc's `memoryview(x)` and `sorted(x)` too, as Cython has them. A call with keywords, or of another module, stays Python's.
- **Python's calls:** `f(a, *args, **kwargs)` (`f` and the arguments are read, but the call is not checked against what `f` takes, which is known when it runs), `**kwargs` left out, and `_: KwOnly` / `_: PosOnly` in a call. The keyword arguments that a proc with `kwargs: PyKwargs` does not name are its `kwargs`, and `*args` is handed on as a tuple.
- **Python's types:** `PyUnion` of up to six members, `Literal["a", "b"]`, `bytearray` as a type, and one of Python's exception classes as a value in a tuple. A generator's `Iterator[T]` says what it yields (`Iterator[PyObject]`: any object); it may `return` bare and call itself, and called outside a loop (`list(self.each(x))`) it gives its object, which is not checked further.
- **Python's ways:** `x of C` of any `x`; unpacking any object (`let (a, b) = x`, `for a, (b, c) in xs`, `for k, v in d.items()`); `a or b` of two unlike values; `not obj` of a Python object, a `bool`; `x == nil` of a `str`; and a C integer or enum, a string, a pointer or a float as a condition.
- **Tuples:** `(a, b) = value` of any object assigns each name its item, unchecked (a tuple's items keep their types). As in Nim, each name must already be a variable: declare it first (`var b: PyObject`). `(a, *rest)` is a `tuple`, with `rest` read.
- **Classes as values:** to Python a class is a value too (`C(args)`, `C.MEMBER`, `C[key]`, `(name, C)`), where to Nim `C` is a type. For a class (a `ref object`, the built-in `PyInt`, `PyBytes` and the like, and what is imported `from py/...`), the checker reads `C` as `CPyClass` wherever it stands for a value, so that name can show in its messages. A `{.pyclass.}`'s attributes (`NAME = value`, as an enum's members) are attributes of that value.
- **Instances:** an instance of a class is taken where a `PyObject` is expected, and a subclass's where an `OrNone[Base]` is (a `PyListOf[Sub]` or `PySetOf[Sub]` where one of `Base` is). Its attributes stay those its class declares: `box.sizee()` is an error, and so are `len(box)`, `box[0]`, `for x in box`, `x in box` and `box + 1` of a class that does not declare them (`iterator items` or `` `[]` `` make it iterable). A field or method that only a subclass has is a dynamic access, as Python's is (`stream.decode(packet)`, where only `VideoStream` has `decode`), when Python can see it: a method, or a `{.readonly.}` or `{.public.}` field. A plain C field is not on the object for Python, so reading one through the base class is an error, as in Nim: cast first (`cast[VideoFrame](frame).itsDeviceId`). A class's methods are its attributes to Python, so every module that can have an instance may call them, exported or not.
- **Dynamic results:** what an attribute, an item or a call of a Python object gives is taken for whatever class is expected of it, as Cython takes it (with a check when it runs). A field of any Python object can be called (`self.read(n)`), a `str` has its methods, a class with `__getattr__` has any attribute, and a member that two classes have (`x.update(y)`) is Python's own lookup on an unchecked value. An operator on Python objects gives a dynamic result too, and on a `PyInt` or `PyFloat` a number of that kind. A `{.pyclass.}`, like any Python object, has any attribute.
- **Python's own classes:** `from py/decimal import Decimal` gives a `Decimal` with the methods Python's has (`d.is_nan()`, `d.quantize(e)`), and no others; an object is made a `Decimal` by `Decimal(x)`, not by assigning it. Any other class imported from Python is a Python object, with any attribute. Imported inside a proc (`from py/pkg/mod import C`), it is any Python object, so what it makes is taken for the class the proc declares.
- **Narrowing:** inside `if isinstance(x, C):` or `if x of C:` (and an `elif` of either), `x` is a `C`: its fields and methods are checked as `C`'s, and it is taken where a `C` is expected. So it is inside `if type(x) is C:` (or `builtins.type(x)`) where `C` is `{.final.}`. It is narrowed from a `PyObject`, or from a class that `C` is one of. A name that the branch assigns to is left as it was declared, and so is a test of several classes or one joined by `and`.
- **An `if` as a value:** in `(if x of C: x else: C(x))` the branch reads `x` as a `C`. Where one branch is an unchecked Python value and another a class, the value is the class's. An `if` that ends a proc gives each branch's value as `return` would, so `[]` and a typed list, or a class and an unchecked value, agree.
- **`auto` is Nim's:** a parameter of `auto` takes the type of each argument it is called with, so the proc is read only where it is called, and against each call; a result of `auto` is the type of what is first returned or yielded. For any Python object write `PyObject`. In such a proc a method call (`logger.log(msg)`) is read once its object is known, so a Python object's method is not taken for a proc of that name. `x: auto = nil` and a field of `auto` are errors.
- **Cython's conversions:** a Python object where a C number, a `str` or a `char*` is expected, a `char*` where a `str` or `bytes` is, `bytes` where a `char*` is, and a C array where a pointer is. A C enum is taken where a `bool` is expected (`if flags and FLAG:`, `bool(flags and FLAG)`), and compares with a Python object as its integer; `not FLAG` is an integer (C's `~`), and in a parenthesized `(if c: FLAG else: 0)` the integer is taken for the enum.
- **C's types:** `sizeof` gives a size that goes where any integer is expected, as a constant does, and so does what is counted in it (`malloc(n * sizeof(T))`). An array parameter of a C declaration takes an array of any length or a pointer to the item. `T(a = 1, b = 2)` makes a C struct. `let T = cython.struct(a = A, b = B)` and `let F = cython.typedef("int (*F)(void *) noexcept nogil")` name types: a struct's fields are read, and a function pointer is what C's declaration says. A proc that is handed on as a value (`ctx.callback = on_event`) is a C function, as it is to Cython. `for i in 0 ..< n` counts up to a `uint8` or `uint16`.
- **Pointers and views:** `p[i]` and `p[i] = v` of a pointer; `p + n`, `p - n` and `p - q` are typed as C types them and are not checked further (a pointer does not say how much it points at); a pointer compares with `nil`, not with an integer. A Python object, or an instance of a class, is taken for a `MemoryView[T]` where one is declared with it (`let v: MemoryView[uint8] = obj`), and a Python object where one of C's numbers is assigned later; `v[a ..< b]` is a view, with bounds of any integer type.
- **Stricter than Cython:** Nim does not convert between integer types as C does (`cint` for `cuint`, `csize_t` for `Py_ssize_t`), and does not take a value declared as a `PyObject` for a class without a conversion. `and`/`or` of an integer (or a C enum) with a `bool` is a type mismatch, as in Nim: write `a != 0 and b`; so is a comparison of the two (`flag == 1`). A `bool` does go where a C integer is expected, as 0 or 1 (`f(not writeable, flags)`).
- **Not modeled yet:** `nil` for an `OrNone` of a C type, an empty `[]` passed where a `PyListOf[T]` is expected (assigned or returned, it is read as an empty list of what is expected there, and is an error where no list is).

## The C Back End

`--c` writes C with `nimc`, which `nimble build` builds beside `nimtocy`. nimc compiles the Nim itself, from the tree that Nim's own semantic pass types (see [docs/nim-to-c.md](docs/nim-to-c.md)). One `name.c` serves three targets, picked by what the build defines (and, failing that, by `<patchlevel.h>`'s version: `Py_TARGET_ABI3T` on 3.15's headers or later, the full API below):

1. **abi3t**, Python 3.15's stable ABI for free-threaded builds ([PEP 803](https://peps.python.org/pep-0803/)): one binary that every CPython from 3.15 on loads, with the GIL or without.
2. **The limited API of 3.12** (`-DPy_LIMITED_API=0x030C0000`), against 3.12's headers: one binary that 3.12, 3.13 and 3.14 (with the GIL) all load.
3. **The full API**, no limited macro, against a free-threaded Python's headers (`Py_GIL_DISABLED`): one binary for that one build, as Cython's own non-limited modules are.

Cython does not target abi3t, and these two others are no longer built from Cython's output either (3.12's limited API lacks some of what Cython 3's own does): nimc writes C that works, and about as fast, on all three.

```sh
./nimtocy --c -o:build pkg                 # build/pkg/**/name.py, name.pxd and name.c
cc -shared -fPIC -I"$(python3.15 -c 'import sysconfig; print(sysconfig.get_paths()["include"])')" \
   build/pkg/name.c -o build/pkg/name.abi3t.so   # macOS: add -undefined dynamic_lookup
```

Give all the files of a project in one run: their modules call each other's procs. Each `name.c` is one self-contained file: it includes `Python.h` and the C headers the module names, and nothing of Cython's. Link it with whatever C libraries the module wraps. On abi3t it exports `PyModExport_name` ([PEP 793](https://peps.python.org/pep-0793/)) and declares that it needs no GIL, and the built file's suffix is `.abi3t.so` (`.pyd` on Windows); on the other two targets it is a classic multi-phase module (`PyInit_name` returning `PyModuleDef_Init(&def)`, with `Py_mod_exec`, and `Py_mod_multiple_interpreters`/`Py_mod_gil` slots where those macros exist), the suffix `.abi3.so` for target 2 (3.12's limited API) or the version's own (`.cpython-314t-darwin.so`, say) for target 3, as Cython's own modules are named. `NIMTOCY_NO_PYINIT_EXPORT`, defined at the build, keeps `PyInit_name` out of the binary's exported symbols on targets 2 and 3 (as Cython's own `CYTHON_NO_PYINIT_EXPORT` does), for linking many modules into one binary under a renamed entry point each, as PyAV's `setup.py` does for its bundle (`PyModExport_name` is kept unexported the same way, by `-D"PyMODEXPORT_FUNC=PySlot *"`, on abi3t).

The module behaves as the one Cython built would, and no slower: the same classes, functions, exceptions and C arithmetic, as the test cases check on all three targets (compiled once each, with strict warnings, and run against every available Python of the versions each targets).

A handful of stable-ABI or free-threading APIs that 3.12's and 3.13's headers lack (`PyDict_GetItemRef`, `PyObject_GetOptionalAttr[String]`, `PyObject_HasAttrWithError`, `PyList_GetItemRef`, `PyIter_NextItem`, `PyUnicode_Equal`, the critical-section macros and `PyCriticalSection` itself, `%T`/`%N` in `PyErr_Format`) are shimmed in runtime.h as `static inline` functions or macros, behind version checks, so the generated C can call them unconditionally; a true free-threaded build's real ones are used instead where the target has them. `Py_tp_vectorcall` (3.13+ in the limited API) is left out of a type's slots below that, which still construct through `tp_new`/`tp_init`. Two real bugs in 3.12's and 3.13's own `PyType_FromMetaclass` are also worked around there: it takes a `Py_RELATIVE_OFFSET` `__weaklistoffset__`/`__dictoffset__`/`__vectorcalloffset__` at face value, with no offset added for where a class's own fields start (patched by hand before such a type is made); and a class with a `Py_RELATIVE_OFFSET` `__dictoffset__` raises a `SystemError` from `PyObject_GenericGetAttr` on any missing attribute while its instance dict is still unset (worked around with the class's own `tp_getattro`/`tp_setattro`, managing the dict itself, below 3.14, which fixes both). On Windows, target 3 also needs `/DPy_GIL_DISABLED=1` on the compiler's own command line: unlike Unix's, the prebuilt `pyconfig.h` there only autolinks the `t`-suffixed import library (`python314t.lib`) when the build itself defines the macro, not from a free-threaded Python's headers alone.

- `--directive:c_string_type=str --directive:c_string_encoding=utf8` are Cython's directives of those names: a `char *` becomes a `str`, and a `str` a `char *`.
- As Cython does, each module has a `__test__` of the docstrings with examples, so doctest finds the examples of a class's properties.
- Tracebacks cite the `.nim` file, by proc and line.
- Modules linked into one binary (a bundle) share one copy of the runtime's cold helpers: with GCC or Clang, outside Windows, they are weak hidden symbols. A module linked alone keeps all of them, unless LTO drops what it doesn't use; `-DNIMTOCY_STATIC_RUNTIME` makes them static again.

What differs from a module that Cython compiled:

- Functions and generators are nimc's own types, not `cython_function_or_method`. There is no `__reduce_cython__`.
- A closure is Nim's: it shares the variables it reads with the proc that made it.
- Modules keep their state in C variables: no subinterpreters, no reloading.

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
src/nimc.nim               `nimc`, which `--c` runs: Nim to C (docs/nim-to-c.md)
src/nimtocy/nimc/          its front end (Nim's semantic pass) and its C
  emit.nim, classes.nim      code generation, of procs and of classes
  stdpxd.nim, pxdparse.nim   Cython's libc/ and cpython/ modules, as C declarations
  runtime.h                  the C that every generated file starts with (embedded)
tools/cy2nim.py            one-time converter: pure-Python-mode Cython (.py + .pxd) -> .nim
tools/cycompare.py         compares a port's generated .py with the Cython it replaced
examples/                  codec-context and GIL examples, libav bindings in Nim
tests/cases/               feature tests (+ *_check.py behavior checks)
tests/expected/            golden output
tests/errors/              translator error-reporting tests
tests/checkerrors/         mistakes `--check` must catch
tests/nimc/                the .pxd parser, on its own (`nim r tests/nimc/tpxd.nim`)
tests/bench/               nimc's C timed against Cython's
```

`nimble test` checks the golden files and error messages, and runs the Nim checker over every example and case. If a Python with Cython is available (`NIMTOCY_PYTHON=/path/to/python`, default `python3`), it also compiles every generated module. For cases that have a `_check.py`, it builds an extension module and runs the check against it. It also compiles every case and example with nimc; with a C compiler and a Python 3.15 or later (`NIMTOCY_PYTHON_ABI3T`, else `python3.15t` and `python3.15`), it builds the test cases as `.abi3t.so` once and runs the checks with each of those Pythons. The same C is then built again for the other two targets, each skipped (with its own Python missing): `-DPy_LIMITED_API=0x030C0000` against a 3.12's headers (`NIMTOCY_PYTHON_312`, else `python3.12`; run by it, and by 3.13 and 3.14 too, `NIMTOCY_PYTHON_313`/`NIMTOCY_PYTHON_314`, when the GIL and found), and the full API against a free-threaded 3.14's headers (`NIMTOCY_PYTHON_314T`, else `python3.14t`). Last, it times `tests/bench/guard.nim` built by nimc and by Cython's abi3 build, in one process, with the first of those Pythons that has the GIL and Cython. It runs its programs as many at once as there are processors, builds nimc again only when a source of it changed, and stops if another tester is running, since they share build directories in the temp dir.

The compiler's parser comes from the Nim sources. `config.nims` uses the running compiler's tree if it is complete. Otherwise (Homebrew ships it without `dist/`) it falls back to the nimble `nim` package of the same version (`nimble install nim@2.4.4`).
