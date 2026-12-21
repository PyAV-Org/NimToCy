# NimToCy

NimToCy turns Nim into Python extension modules. You write a `.nim` file, in Nim, typed and checked by Nim's own checker, and get a module that Python imports. NimToCy writes C itself, one self-contained `name.c` per module, that serves three targets: Python 3.15's free-threaded stable ABI (`abi3t`), 3.12's limited API (run by 3.12 through 3.14 with the GIL), and the full API of a free-threaded Python. See [The C backend](#the-c-backend).

The code is Nim, and most of it means what it means in Nim. [How it differs from regular Nim](#how-it-differs-from-regular-nim) is the part to read first.

**Requirements:** Nim 2.4, with its compiler sources (see [Layout](#layout)).

```sh
nimble build
./nimtocy examples/codec_context.nim          # writes codec_context.c
./nimtocy -o:build src/*.nim                  # writes build/*.c
./nimtocy -o:generated -p:. av include        # whole trees: generated/av/..., generated/include/...
./nimtocy --check -p:examples examples/filters.nim  # type-check with `nim check`
./nimtocy --check:on -p:examples examples/*.nim     # type-check, then write C
nimble test
```

Translate a project in one run, by naming its files or directories together: the modules they import are then read once, and one run reports every file's errors. `-p:DIR` adds a search path (to find `libav.nim`, say). An output file whose content would not change is not rewritten, so the C compiler rebuilds only what did change.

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

`nimtocy -p:examples examples/codec_context.nim` writes `codec_context.c`:
a heap type `CodecContext`, with `options` a public `dict` attribute and
`_shared_options` a Python object field; a vtable slot for `init`, which
`VideoCodecContext` may override; and `wrapCodecContext` as a C function
taking `AVCodecContext *` and `const AVCodec *`.

The example is [`examples/codec_context.nim`](examples/codec_context.nim).

## How It Differs from Regular Nim

The source is real Nim: NimToCy reads it with Nim's own parser, and `--check` runs Nim's own `nim check` over it. Where Nim and Python disagree, NimToCy follows Nim or rejects the code. What changes is what the code runs on. There is no Nim runtime, so memory and containers are Python's; a module adds a vocabulary for Python's side; and a few of Nim's features take a different shape, or are errors, because a Python module can't express them.

### There Is no Nim Runtime

- **Memory is Python's:** reference counted and collected by Python's GC, not Nim's ARC/ORC. A `ref object` is a Python heap type, and `=destroy` is its destructor. Nim's other hooks, `=copy`, `=sink`, `=dup` and `=wasMoved`, have nothing to hook into, and are errors.
- **The GC can clear fields before `=destroy` runs.** In a reference cycle, Python's GC sets an object's fields to `None` before it frees it, so `=destroy` is checked: it may read a Python field only after testing it for `nil`, unless the class is marked `{.noGcClear.}` (a cycle made only of such objects then can't be broken, and leaks). It may not pass the object to anything NimToCy can't follow (Python, C, another module's procs), which could keep a reference to it or use its fields.
- **`string` is Nim's, and `PyStr` is Python's `str`.** A `string` is Nim's value: a length, a capacity and a buffer of UTF-8 bytes, with a NUL after the last, copied and moved as a `seq` of C values is. So `len("é!")` is 3, `s[i]` is a byte (a `char`), `s[i] = c` and `setLen` change it in place, and `s.add c` in a loop takes linear time. Comparison is bytewise. `cstring(s)` is its buffer, not a copy. A `PyStr` is a `str` and keeps Python's semantics: its `len` counts code points. `+` on either is an error, as in Nim; join them with `&`.
  - **Where they meet, the bytes are UTF-8 with `surrogateescape`, both ways.** A `string` becomes a `str` where it leaves for Python: a `def`/`cpdef` result, an argument where a `PyStr` or `PyObject` is expected, a `{.public.}` or `{.readonly.}` field, `echo`, an item stored into a list, dict, set or tuple, and an f-string. A `str` becomes a `string` where it comes in: a `def`/`cpdef` parameter (a `TypeError` if it is not a `str`), a `PyStr` or `PyObject` assigned to a `string`, and an item read from a container. A byte that is not UTF-8 is a lone surrogate in the `str` (`"\udcc8"`), and becomes that byte again on the way back. A string literal where a `PyStr` is expected is an interned constant, made when the module is imported.
  - **A `seq[string]` is Nim's; other containers of strings are Python's.** A `seq[string]` is a seq of Nim strings, each its own: copied with the seq and freed with it, as Nim's are (so is a `seq` of seqs, `seq[seq[int]]`, an `array[N, string]` and a `varargs[string]`). It is a list of `str` only where it crosses to Python. A `Table[string, V]`, `HashSet[string]` or a tuple that holds a string is a dict, set or tuple of `str`, each item converted where it crosses. A class's `string` field is Nim's, owned by the object. A plain `object` (or an array) that holds Python objects or strings owns them, as a tuple does: a copy takes references of its own, and an unset one starts as Nim's default (`""` of a string). One that holds a `seq` of C values owns it too: a copy copies it, and it is freed with the object. A `seq` of one, or an array of more than 16 of them, is not done yet.
  - `$x` is a `string`, and `echo` prints strings.
- **Tables and sets are references.** `Table`, `OrderedTable` and `HashSet` are Python's `dict` and `set`, so, unlike Nim's, they are not copied on assignment: copy one with `PyDict(d)` or `PySet(s)` where Nim would. A `seq` is Nim's own layout, a length and a buffer of items, of any items (`seq[int]`, `seq[string]`, `seq[PyObject]`, ...): of Python objects, a reference each, which the seq holds.
- **The standard library is not there.** Python's is, through `py/` imports (`from py/os import fspath`). Of Nim's, NimToCy gives Python these, each only where its module is imported, as in Nim:
  - `std/math`: the procs of floats that Nim imports from C's `<math.h>` (`sqrt`, `ln`, `pow`, `sin`, `arctan2`, `floor`, `round`, ...) are C's, cimported from `libc.math`, with the `f` ones (`sqrtf`) for `float32`. So `round` rounds half away from 0 and gives a float, as Nim's does, not Python's, which rounds half to even and gives an int.
  - `std/strutils`: its procs and iterators of Nim's strings, compiled from Nim's own source where the module uses them, with `std/parseutils`'. `toUpperAscii` and `toLowerAscii` are C's, and of a `PyStr` too.
  - `std/algorithm`: `sorted`, `reversed`, `sort`, `reverse`, `isSorted`, `lowerBound`, `upperBound` and `binarySearch`, of Python's lists; and of a seq, array or openArray of numbers, chars, bools, enums or strings, in C, comparing as `system.cmp` does (`sort` is Nim's merge sort, step for step). With a `cmp` proc of the module's, only Python's.
  - `std/sequtils`: `zip` and `unzip`, from Nim's own source, of seqs and openArrays of C values (not yet of strings or Python objects, whose tuples a seq can't hold yet). Python's `zip` is not a builtin.
  - `std/bitops`: `bitand`, `bitor`, `bitxor` and `bitnot`, always `&`, `|`, `^` and `~`.
  - `std/strformat`: `&"..."` and `fmt"..."` are f-strings, with Python's format specifications (`&"{x!r:>8}"`), imported or not. Importing it is allowed, but Nim's own module is left out, as its `&` would make each one ambiguous.
  - `Inf`, `NegInf` and `NaN` are C's `INFINITY`, `-INFINITY` and `NAN`.

  Other procs of Nim's library, such as `sequtils.map`, can't be called when the module runs. A `const` or `static` may still call them: they run when translating.
- **Exceptions are Python's.** Nim's names for them are Python's classes: `CatchableError` and `Defect` are `Exception`, `IndexDefect` `IndexError`, `OverflowDefect` `OverflowError`, `DivByZeroDefect` `ZeroDivisionError`, `AssertionDefect` `AssertionError`, `RangeDefect` `ValueError` (an integer converted into a range it is not in, `Natural` say, as Nim checks it), `NilAccessDefect` `AttributeError`, `ObjectConversionDefect` `TypeError`, and `ValueError`, `KeyError`, `OSError`, `IOError` and `EOFError` their own names. Nim's other defects are `Exception`. Any of Python's exception classes may be raised and caught too (`raise TypeError("...")`, `raise X from cause`).
- **`echo` is `print`,** of the items' `str`, side by side (`sep=""`).

### What a Module Adds

A module of declarations, [`src/nimtocy/cy.nim`](src/nimtocy/cy.nim), is imported implicitly when the checker reads the source. It is Python's side, written as Nim:

- **Python's types:** `PyObject` (any object), `PyDict`, `PyList`, `PySet`, `PyTuple`, `PyBytes`, `PyInt`, `PyFloat`, `PyBool`, and typed forms (`PyListOf[T]`, `PyDictOf[K, V]`, `OrNone[T]`, `PyUnion[A, B]`, `(A, B)`), `MemoryView[T]`, `Iterator[T]`, `PyKwargs`.
- **Python's names for a proc:** `{.def.}` is a Python function or method, `{.cpdef.}` both a C function and a Python one, and a plain `proc` a C function, which Python can't call.
- **Python's special methods** are spelled `` `=name` ``: `` `=init` `` is `__init__`, `` `=repr` `` `__repr__`; `$`, `len`, `` `[]` `` and `contains` are `__str__`, `__len__`, `__getitem__` and `__contains__`.
- **Class and field pragmas:** `{.public.}`, `{.readonly.}`, `{.property.}`, `{.pyclass.}`, `{.final.}`, `{.noGcClear.}`, `{.noPythonNew.}`, `{.exceptval: v.}` and others.
- **C's `const`:** Nim has no `const` qualifier, so it is a type: `ptr Const[T]` is `const T *`.
- **The GIL:** `{.nogil.}`, `{.withGil.}`, and `releaseGil:` and `acquireGil:` blocks.
- **Python's imports:** `import py/numpy as np` and `from py/os import fspath` are Python's `import`s. `import m` and `from m import X` of a Nim module are declarations only, and `from libav as lib import X` reads `X` as `lib.X`.

C libraries are declared in Nim's usual FFI style (`importc`, `header`).

### Python's Syntax in Nim Source

Some of Python's syntax is valid Nim syntax, and the checker accepts it with Python's meaning, so a module can say what Nim can't express:

- In a `{.def.}` proc, `[a, b]` is Python's list, of any values (a list of like C values is still a C array), and `let t = (a, b)`, of no type, Python's tuple. Elsewhere, in a plain or `cpdef` proc and at the top level, they are Nim's: `let x = [a, b]`, of no type, is a `seq` (`seq[string]` of strings), another `[a, b]` an array, and `(a, b)` a tuple. A type said, `let t: (int, string)` or `let x: seq[T]`, is always Nim's. Where a `PyList` or `PyListOf[C]` is expected (`var x: PyList = [y]`, a result, an argument), an array or seq of objects is converted to a list of them. `{a, b}` and `{k: v}` are Python's set and dict, of any values. In `x in {1, 2}` of int literals, the set is Python's where `x` is a Python object, so any ints work (`-4`, `300`), and Nim's own where `x` is a number.
- `with x as y:`, `global x`, `del x`, `raise E from e`, `a is b` and `a isnot b`, `yieldFrom x`, `a[i, j]`.
- Python's builtins: `isinstance`, `getattr`, `hasattr`, `str`, `dict`, `list`, `bytes`, `range(n)` as a value, and calls with `*args` and `**kwargs`. `print`, `sorted` and `reversed` need `from py/builtins import ...`, since Nim's `echo` and `std/algorithm` are there.
- Nim has no `b"..."`, and nor does NimToCy: a string literal is bytes where bytes are expected (a `PyBytes`, the argument of a bytes method other than `decode`), and the C string where a `char *` is. Elsewhere, write `PyBytes("...")`. `pyOr(a, b)`/`pyAnd(a, b)` are Python's value-returning `or` and `and`.
- `(var y = f(); y != nil)` declares `y` inside an expression: Python's `(y := f()) is not None`.

Python's comprehensions (`[x for x in xs]`) are not Nim syntax: write the loop. A loop that only fills a new list, set or dict becomes a comprehension in the output anyway (see **Loops**).

### Nim That Takes Another Shape

A Python module can't express everything a Nim module can. These work, but differently from regular Nim, or only in a narrower form:

- **One Python function per name:** a Python module has one function of each name, so two `{.def.}` or `{.cpdef.}` procs of one name in one module are an error, and so are two names that differ only in case or `_`, which Nim treats as one. C procs overload as in Nim.
- **`C(x)` of a class:** where `x` is of a class that `C` derives from, or one that derives from `C`, it is Nim's conversion, the object itself, not a call of the class: `Base(sub)` is `sub`, and `Sub(base)` checks that the object is a `Sub` (TypeError if not; `nil` passes). Any other `C(x)` calls the class, as Python does.
- **Only `method` dispatches:** a `method` is a vtable slot in its class, which a subclass overrides. A `proc` of a class is a plain function of the module, which Nim picks by the declared type of its argument, not by the object's class.
- **Default arguments** are made at each call, as in Nim, not once as Python makes them. A `{.def.}` proc's default that needs a temporary (a call that may raise, a new object) is not compiled yet: make the value in the body.
- **Templates, macros and converters** are Nim's, expanded before nimc compiles the module, and a `{.compileTime.}` proc runs when compiling. Generic procs are Nim's too: see **Generic procs** below.
- **`var` parameters of Python types** (`acc: var PyObject`) need a C proc (not `{.def.}`): the body reads and writes `acc[]` through a pointer, and callers must pass a variable, which changes as the proc runs. Python callers can't pass a variable, so `var` on a `{.def.}` or `{.cpdef.}` proc is an error, and so is `var` of a Python type on a `method` or an iterator, or `var` of a C array.
- **`cpuEndian`** is read from Python's `PY_BIG_ENDIAN` where the C compiler runs, not folded to the translating machine's byte order.
- **`isMainModule` is false:** an extension module is imported.
- **Closures** are Nim's: a proc keeps the variables its closures read in an environment it and they share.

### Nim That Is an Error Here

Some code that Nim compiles is an error, because its answer is already known or because Python would read it another way:

- A comparison whose answer the types decide, such as `s == 3` of a `str`, `u < 0` of an unsigned `u`, or `x == nil` of a C number.
- A negative literal index, `x[-1]`, on a list, str or C array.
- `` `=del` `` without a key on a class (a `ref object`, not a `{.pyclass.}`): use `=destroy` instead.
- A `when` condition that is no `bool`, such as a number or a string.

Not supported yet: a proc whose result is an `array` of Python objects or seqs, a `seq` of arrays (or of objects that hold seqs or Python objects), a `seq` that a closure shares, a class made with its fields named (`C(f: v)`), comprehension syntax, and Nim's other hooks.

## Reference

### Types

| Nim | C | Python |
|---|---|---|
| `int` / `uint` | `Py_ssize_t` / `size_t` | `int` |
| `cint`, `cuint`, `clong`, `clonglong`, `cuchar`, ... | the C type | `int` |
| `int8`, `uint8`, `int16`, ... `uint64` | `int8_t`, `uint8_t`, `int16_t`, ... `uint64_t` | `int` |
| `float`/`float64`, `float32` | `double`, `float` | `float` |
| `char` | `unsigned char`: `0 .. 255` to Python, as Nim's `ord` has it; C's `char` where a pointer or array holds it (a `cstring`'s) | `int` |
| `bool` | C99 `bool` | `bool` |
| `bint` | `int` | `bool` |
| `ptr T`, `pointer`, `cstring` | `T *`, `void *`, `char *` | |
| `Const[T]` | `const T` | |
| `array[N, T]` | `T x[N]`; a proc's result, a struct of it (C returns no array), whose one member is the array | a list of its numbers, or the str of its chars |
| `string` | a length, a capacity and a buffer of UTF-8 bytes, NUL-ended, as Nim's | `str`, by UTF-8 with `surrogateescape` |
| `PyObject`, `PyDict`, `PyList`, `PyStr`, `PyTuple`, `PyBytes`, `Table[K, V]`, `HashSet[T]` | `PyObject *` | `object`, `dict`, `list`, `str`, ... (a `seq` is a value; a `PyList`, dict or set a reference: see [Statements and expressions](#statements-and-expressions)) |
| `seq[T]` | a length and a buffer of items, as Nim's (of objects, references) | a `list` where Python gets or gives one |
| `openArray[T]`, `var openArray[T]`, `varargs[T]` of C values (a plain proc's parameter) | a pointer to the first item and their number, a view of the caller's array, seq or string, as Nim's | none: a `def` or `cpdef` proc takes a `seq` |
| `PyInt`, `PyBool`, a class imported from `py/`, a `{.pyclass.}`, a union, `Iterator[T]` | `PyObject *` | `int`, `bool`, ... |
| `PyFloat` | `double` | `float` |
| `type X = ref object [of B]` | a heap type, with a C struct of its fields | a class `X(B)` |
| `type X = object` | `struct X` | |
| `type X = enum` | a C enum | `int` |
| `type X {.size: 1.} = enum` | kept in that many bytes, as Nim keeps it, so a struct with one has C's layout (`{.size: 2.}` `unsigned short`, `8` `unsigned long long`, signed where a value is negative) | `int` |
| `set[E]`, `E` an enum of the module's (no explicit values, at most 64 members) | a bit set, as in Nim: `uint8_t` for up to 8 members, then `uint16_t`, `uint32_t`, `uint64_t`. `s.incl a` is `s \|= 1`, `a in s` is `(s & 1) != 0`; `+`, `*`, `-` are `\|`, `&`, `& ~` | `int` |
| `type X = cint` | `typedef int X` | |
| `OrNone[T]`, `PyUnion[A, B]`, `PyListOf[T]`, `PyDictOf[K, V]`, `(A, B)` | `PyObject *` | `T \| None`, `A \| B`, `list[T]`, `dict[K, V]`, `tuple[A, B]` |
| `MemoryView[T]`, `MemoryViewC[T]` | a buffer view | a buffer of `T`s, any or C-contiguous |

**Fields:** as in Nim, a field of an exported class can be used from another module only if it is declared `x*`; using a field without `*` from another module is an error. A field is visible to Python only with `{.public.}` (read and write) or `{.readonly.}`, and such a field needs no `*`.

### Procs

| Nim | What Python sees |
|---|---|
| `proc` / `func` | A C function, which Python can't call. If exported with `*`, other modules of the project can. |
| `{.cpdef.}` | A C function, and a Python one too |
| `{.def.}` | A Python function |
| `{.inline.}`, `{.nogil.}`, `{.raises: [].}` | An inline C function; one that runs without the GIL; one that raises nothing, so its callers check no error |
| `method m(self: C, ...)` | A vtable slot of class `C`; see [Python-level constructs](#python-level-constructs) for how methods map. |
| `let PyDunderAll = [...]` | `__all__ = [...]` |
| `` `=x` ``, `x` one of Python's special names (its data model's methods, and attributes such as `name`, `qualname`, `module`, `doc`, `dict`, `mro`) | `__x__`. `` x.`=name` `` is `x.__name__`; ``proc `=lt`(self: C; other: auto): bool`` is `__lt__(self, other)`, a Python method without `{.def.}`; ``proc `=new`(cls: typedesc[C]; ...)`` is `__new__(cls, ...)`; a field `` `=weakref`: PyObject `` makes a class weakly referenceable. Python's spelling is kept (`=class_getitem`, not `=classGetitem`), and any other `` `=x` `` is `__x__` too, but Nim's own hooks (`=copy`, `=sink`, `=dup`, `=wasMoved`), which are errors. |
| `proc f(...): T {.compileTime.}` | Not emitted. The proc is plain Nim, run by `nim` when translating; each call `f(args)` is replaced by its result (a number, bool or string literal). |
| `template`, `macro`, `converter` | Not emitted: Nim expands them where they are used. A template whose arguments are all `static` gives a constant, e.g. `MKTAG('a', 'v', 'c', '1')` is `828601953`. |
| `x.className`, `x.classModule` | `x.__class__.__name__`, `x.__class__.__module__` |
| On a class: `` `$` ``, `len`, `` `[]` ``, `` `[]=` ``, `` `=del`(self, key) ``, `contains`, `iterator items`, ``proc `=getbuffer`(self: C; view: ptr Py_buffer; flags: cint)``, ``proc `=releasebuffer`(self: C; view: ptr Py_buffer)`` | `__str__`, `__len__`, `__getitem__`, `__setitem__`, `__delitem__`, `__contains__`, `__iter__`, and the buffer protocol's `__getbuffer__`, `__releasebuffer__` |
| `proc f(...): T {.def.}` | `T` converted to Python on return, when it is a C type |
| `proc x(self: C): T {.def, property.}` with a doc comment | The docstring ends with `:type: T`, as Python sees `T` (`int`, `float`, `bool`, `str \| None`, a class name), unless the comment has its own `:type:` line or `T` is `auto`, `PyObject` or a pointer. A hand-written `:type:` may be more specific, but it is an error for it to disagree with `T` about `None`. |
| ``proc `=init`(self: C, ...)``, ``proc `=cinit`(self: C, ...)`` | `__init__`, and the C-level constructor that runs when the object is made, before `__init__` (neither is a Nim hook, but they are named like one). `` super().`=init`(args) `` calls the base's `__init__`. |
| `C(x)` | Nim's conversion when `x` is of a class related to `C`, the object itself. Otherwise Python's call, which makes a new `C` of `x`, even when `x` is a `PyObject` that is a `C` already; `cast[C](x)` or a parameter typed `C` takes it as one. |
| `new(C)` | Nim's `new`: the object with its fields zero (`nil`, `0`, `None`), running no `=cinit` (its own or its bases') and no `=init`. |
| `type C {.noPythonNew.} = ref object ...` | A class Python can't make: `C()` raises `TypeError: cannot create 'm.C' instances`, as do its subclasses' calls, Python's own subclasses included (`Py_TPFLAGS_DISALLOW_INSTANTIATION`). Nim code makes one with `new(C)`, in any module. Use it instead of a `=cinit` that raises. |
| ``proc `=destroy`(self: C)`` | The class's destructor; see [Destructors and the GC](#destructors-and-the-gc) |
| ``proc `=del`(self: C)`` | An error on a class (a `ref object`): free resources in `=destroy` instead. On a `{.pyclass.}` it is `__del__`; with a key, `` `=del`(self, key) `` is `__delitem__`. |
| `result` | Declared with Nim's zero value (`0`, `NULL`, an empty list/dict/set/string, else `None`) and returned at the end. |
| Trailing expression, also inside `if`/`case` | Returned |
| Default arguments | Made at each call, as in Nim; see [Nim that takes another shape](#nim-that-takes-another-shape). |
| `{.raises: [...].}` | Checked, as in Nim: a proc may raise only what it lists. A call into Python, a Python value's truth, iterating or unpacking one, and taking one as a C type may each raise `Exception`. An override may raise only what the method it overrides allows. An imported C function reports an exception only through an error value (`{.exceptval: v.}`), or declares `{.raises: [].}`. |

### Statements and Expressions

- **Locals:** a local is typed as Nim types it: `var i = 0` is an `int`, a `Py_ssize_t`, `var done = false` a `bool`, and `var s = "x"` a Nim `string`. Other literals (a list, in a `{.def.}` proc) are Python objects.
- **Literals:** `nil` is `NULL` where a pointer is expected and `None` elsewhere.
- **Pointers:** `addr x`, `p[]`, `cast[T](x)` and a conversion `cint(x)` (or `x.cint`) are C's `&x`, `*p` and casts.
- **Type tests:** `x of T` is `isinstance(x, T)`. As in Nim, `T` must be an object type: a class, or one of cy.nim's `PyObject` types (`PyInt`, `PyList`, ...). Test names imported from Python with `isinstance`. Inside `if x of Kid:` (or `x of Kid and ...`), a variable `x` of a class above `Kid` is a `Kid`, so its fields and procs are `Kid`'s, unexported ones included; not where the branch assigns to `x`.
- **Operators:** `and`/`or`/`not`/`xor` are bitwise on integers and logical otherwise, as in Nim: `flags and MASK` is `flags & MASK`, and `not MASK` is `~MASK`. Test a mask with `(x and M) != 0` or `== 0`, since `not` on an integer flips its bits. `div`, `mod` and `shl`/`shr` are Nim's. Strings are joined with `&` and `&=`; as in Nim, `+` and `+=` on a `str`, `bytes` or `bytearray` are errors.
- **`round(x, places)`** is Nim's, `round(x * 10^places) / 10^places`, so `round(2.675, 2)` is 2.68 (2.675 × 100 is 267.5 in a double), where Python's decimal rounding gives 2.67.
- **Blocks:** `block:` is its statements, in a scope of their own, and `break name` leaves it, as in Nim. `let v = block: ...`, `v = block: ...` and `return block: ...` take the block's last expression; such a block can't be left by `break`.
- **Scope:** a local belongs to the block that declares it, as in Nim. Using it after that block has ended (a `var` in one branch of an `if`, assigned in the other; a loop variable after its loop) is an error, though Python would allow it: declare it before the block. `releaseGil:` and `acquireGil:` are templates, not blocks, so what they declare stays visible.
- **Assertions:** `assert c, msg` is Python's `assert`: off when Python runs with `-O`, condition and all, as Nim's is with `--assertions:off`. The module reads `sys.flags.optimize` as it starts; C built with `-DNIMTOCY_WITHOUT_ASSERTIONS` drops it. `doAssert` is always on, as in Nim: `if not c: raise AssertionError(msg)`. Either raises `AssertionError` with the message alone, not Nim's text of the condition.
- **Immutability:** as in Nim, parameters (but `sink` ones), `let`s and loop variables can't be assigned, nor can what they hold by value: a field or item of a C struct or array, or a list, which `add`, `xs[i] = v`, `del xs[i]` and Python's in-place methods (`append`, `extend`, `insert`, `pop`, `remove`, `clear`, `sort`, `reverse`) change. To change a copy, shadow it: `var x = x` (for a list, `x = list(x)`).
- **A `seq` is a value, a `PyList` a reference:** a `seq[T]` or `bytearray` is a value, as in Nim. Storing one that something else holds (a parameter, field, item, global or `lent` result) copies it: `var b = a`, `b = a`, `Box(items: a)`, `xs.add a`, a `sink` argument, and returning a parameter or a field; and a parameter's or a `let`'s is not changed. Nothing is copied where Nim would move instead: a new value, or the proc's own variable read for the last time (not in a loop it outlives, nor by a closure or a `defer`). Nor is a location that gets a new value on the next line (`let b = self.xs` then `self.xs = []`). A `PyList` or `PyListOf[T]` is a reference, as Python's list is and as cy.nim declares it: never copied, and a parameter's may be changed (`xs.add 1` changes the caller's list). Copy one with `PyList(xs)`.
- **A `seq`** (`seq[int]`, `seq[cdouble]`, `seq[char]`, `seq[bool]`, `seq[Color]` of a C enum, `seq[ptr T]` of C pointers, `seq[PyObject]` or of a class), or of strings or seqs, is not a list: as in Nim, it is a length and a pointer to its capacity and items, allocated with `PyMem_*`, in a C struct that the function holding it frees as it ends (a generator's when it is let go). Indexes are checked, with Nim's messages, as `IndexError`. `newSeq`, `newSeqOfCap`, `@[...]`, `@arr`, `len`, `high`, `add`, `setLen`, `pop`, `delete`, `insert`, `del`, `&`, `&=`, `==`, `in`, `$`, `[]`, `[]=`, slices, `for x in s`, `for i, x in s`, `mitems` and `mpairs` work on one; `s.toPy` makes a list. A def proc takes any iterable of the items for a seq parameter and returns a list for a seq result.
- **An `openArray` of C values** (`openArray[int]`, `var openArray[Pt]`, `varargs[cint]`), a plain proc's parameter as in Nim, is a view: a pointer to the first item and their number, of an array, a seq or a string (`openArray[char]`), a literal (`total([1, 2, 3])`), another openArray, or a run of any of these (`toOpenArray(x, a, b)`, checked as Nim checks it). Nothing is copied; a `var` one writes into the caller's items. `xs[i]`, `xs[^k]` (checked as a seq's, as `IndexError`), `xs[i] = v`, `len`, `high`, `low`, `for x in xs`, `for i, x in xs`, `mitems`, `mpairs`, `@xs` and `xs[a .. b]` (seqs, copies) work on one. An openArray of Python objects is a view of their references. A `def` or `cpdef` proc can't take one (Python passes a seq), and an openArray of `string`s is not done yet.
- **Generic procs** of C values are Nim's: each list of type arguments a proc is called with, inferred (`packedRow(cast[ptr uint16](p), ...)`) or explicit (`packedRow[uint32](...)`), is an instance that Nim types, which nimc writes as a C function of its own (`__ntc_f_mod_packedRow__u16`), in each module that uses it, its own copy (as Nim makes one for each module); one calls another's, and its own. A type parameter may be constrained (`T: uint8 | uint16 | uint32`, `SomeInteger`, `SomeFloat`, `enum`) or not, and a type argument is a number, a bool, a character, an enum, a pointer, or a C struct, array or tuple of those. `ptr T`, `ptr UncheckedArray[T]`, `array[N, T]`, `openArray[T]`, `var T`, a `T` result, `sizeof(T)` and `when T is uint8:` work as in Nim, and a `{.noalias.}` parameter is `restrict` in each instance. A generic `def` or `cpdef` proc is an error (Python has no type arguments), and so are a generic method and a generic iterator; an instance of Python objects (a `PyObject`, a class, a `string`, a seq of them) or of a seq is not done yet. Some of Nim's library is compiled the same way, from its own Nim, of C values: `sum`, `prod`, `cumsummed`, `max` and `min` of a seq, array or openArray, `find`, `count`, `deduplicate`, `floorDiv` and `floorMod`. All of `std/monotimes`, `std/times` and `std/winlean`'s procs, generic or not, are compiled so too, as they are used: `getMonoTime()`, `MonoTime`'s comparisons, `ticks` and `$`, `Duration`s (`b - a`, `initDuration`, `inMilliseconds`, `+`, `-` and `$`), and `getTime()` and `toUnix`. Of `when nimvm:`, the `else` is what runs. Each tests the system, so a module that imports one is compiled for each (see `when` of the system). One that nimc can't compile yet is an error where the module uses it (`$` of a `Time`, which makes a `DateTime`, an object that inherits).
- **`{.cursor.}`:** as in Nim, a local declared `{.cursor.}` borrows its value: `var c {.cursor.} = xs` and `c = ys` copy nothing, and the cursor is never freed or moved from, so storing what it reads elsewhere (`var b = c`, `result = c`) copies it. It is unchecked, as Nim's is: the owner must outlive the cursor, and a seq must not grow or shrink through either while the cursor reads it. A new value it is given (`let c {.cursor.} = f()`) is held until the cursor gets another. For a Python object, its reference counting is skipped.
- **`sink` and `lent`:** a `sink T` parameter is the proc's own, which it may change; callers copy into it unless their last read moves it (Python callers pass their own). A `lent T` result is the location itself, not a copy: as in Nim, one reached from the first parameter or a global, or through a class instance (`self.items`). A caller that stores it copies it; one that only reads it (`len(b.items())`) doesn't.
- **Dicts and sets are references,** as lists are: `PyDict`, `PySet`, their `Of` forms and `PyKwargs` are Nim's `TableRef` and `ref HashSet`, never copied, as in Python: a getter that returns a field's dict hands the caller that dict (`container.metadata["title"] = ...`). `Table`, `OrderedTable` and `HashSet` become the same `dict` and `set`, so they are references too; copy one with `PyDict(d)` or `PySet(s)` where Nim would.
- **Conditions:** as in Nim, a C pointer or a class instance is not a `bool`: test it with `== nil` or `!= nil`. A Python value (`PyObject`, `PyList`, `PyStr`, ...) keeps Python's truthiness, so `if xs:` tests for an empty list. Where a class has `=bool` or `len`, which Python's truth test would call, call it yourself.
- **`var` parameters:** a C proc (or an imported C function) may take `x: var T` of a C type, passed by reference as Nim does: a pointer that the body reads and writes. The argument must be a variable that may be changed. A module's C proc may also take `var` of a Python type (`acc: var PyObject`, `b: var Box`), given a variable or a field, as a `PyObject **`. Python callers can't pass a variable, so `var` on a def or cpdef proc is an error. A `method`'s or an iterator's `var` of a Python type, and a `var` C array, are errors too.
- **Discarding:** as in Nim, a value may not be thrown away silently. A call or expression used as a statement is an error when it has a value; write `discard f(x)`, or mark the proc `{.discardable.}` when callers usually ignore its result (an error-checking helper, say). Only what NimToCy can type is checked: a call into Python (an untyped or `auto` callee) is not.
- **Comparisons the types decide:** a comparison whose answer the types already give is an error. That covers `==`/`!=` of values that are never equal: a `str` with a number, `bytes`, a `list` or another builtin (`s == 3`), two of Python's unlike builtins (`list` and `dict`), two unlike enums, an enum or C number with a `str`, a pointer with a Python object, and two `{.final.}` classes without `=eq` when neither derives from the other. It also covers `nil` compared with a value that is never nil: a C number, `bool` or enum, or a parameter of `PyStr`, `PyList` and the like (a field, or a variable declared without a value, may hold None). An integer compared with a literal it can never reach is an error too: `u == -1` or `u < 0` of an unsigned `u`, `i == 300` of an `int8`. And so is `c of Dog` when `c` is a `Cat` and neither class derives from the other (a class has one base). A class that is not final, or that defines `=eq`, may equal anything.
- **Limits:** `high(T)` and `low(T)` of an integer type are C's names for them: `high(int32)` is `INT32_MAX`, `low(cint)` is `INT_MIN`, `high(int)` is `PTRDIFF_MAX` (a `Py_ssize_t`), and `low` of an unsigned type is `0`.
- **Loops:** `for i in a..b`, `a..<b`, `countup` and `countdown` count with a C integer. `for i, x in xs` and `xs.pairs` are Nim's `pairs`: a class's own `pairs` iterator, a dict's items, and of a list, tuple, `str`, `bytes`, `bytearray` or C array, a C integer index with each item. Python's `enumerate` is not declared, as Nim has none: `for i, x in xs` is it. Two loop variables over a value of unknown type unpack its items, as in Python. `for a, b in xs.items` of tuples (a seq's, an array's or an openArray's) names each one's fields, lent as Nim's are: a string or object is not copied. Three or more loop variables unpack as Python does in a `{.def.}` proc only. `mitems` and `mpairs` work over a C array, not yet over a `seq`.
- **Indexing:** `x[a..b]`, `x[a..<b]`, `x[a..^1]` and `x[^1]` are slices and indexes. As in Nim, `^1` is the last item and `^0` is out of bounds. In a C array of `N`, `a[^k]` is `a[N - k]`; a pointer has no end to count from, so `p[^1]` is an error. A negative literal index, `x[-1]`, is an error on a list, tuple, `str`, `bytes`, `bytearray`, C array or memoryview, where Python would count from the end but Nim would fail. It is still allowed on a pointer (C pointer arithmetic) and on a dict or other Python object, where it may be a key.
- **`when`:** the branch Nim would compile is chosen when translating, and only it is compiled, in statements, expressions, object fields and at module level (where a branch may declare procs and types). A condition may use `defined(X)` (set with `-d:X`, as with `nim`), the module's consts and `{.compileTime.}` procs, and `isMainModule`, which is false (an extension module is imported). `declared` and `compiles` are Nim's. A condition that is no `bool` (a number, a string, arithmetic) is an error.
- **`when` of the system:** a module that tests the system it is compiled for (`defined(windows)`, `posix`, `macosx`, `linux`, `hostOS`, ...) is compiled once for each of Windows, macOS and Linux (`--os`), as Nim compiles it there, and their C is merged into one file: what they share once, what differs under `#if defined(_WIN32)`, `defined(__APPLE__)` or neither (Linux's, which other Unix systems get too). So one C builds on each, each branch where Nim would take it. An error in one system's branch says which (`(for windows)`). `nimc --os:windows` writes one system's C alone. The CPU (`defined(amd64)`) is still the host's.
- **Computed when translating:** a `const` whose value calls Nim's procs (`const primes = sorted([7, 2, 5, 3])`, `"b a".split(' ').sorted`) is computed by `nim`, as Nim computes it when compiling, and written as its value. So is `static(e)`. A `static:` block, at module level or in a proc, runs when translating: a failed `doAssert` is an error, and what it echoes is shown. A value Nim computes is a number, bool, string or character, or a seq, array or tuple of them. A const that holds a Python literal (`["b", "a"]`, a list of strs, or tuples) is a Python object, made when the module is imported; one made with a call is an error: use `let`.
- **`cpuEndian`:** unlike other consts, Nim folds it to the byte order of the host that is translating, which may differ from the one that later builds the C. So it (and a comparison with `bigEndian`/`littleEndian`) is read instead from Python's own `PY_BIG_ENDIAN` (`Python.h`), decided where the C compiler runs.
- **Overloads:** Nim picks among procs of one name by their arguments, as in Nim; but a Python module has one name per function, so two def or cpdef procs of one name in one module are an error, and so are two Python methods of one name in one class (Python keeps only the last), including names that differ only in case or `_`, which Nim treats as one. A property's setter `` `x=` `` may share its getter's name.

A name that Nim can't tell apart from another (`py_result`/`pyResult`, or `result`) must be spelled differently in the Nim source.

### Destructors and the GC

When a class instance in a reference cycle is collected, the GC first clears its fields that hold Python objects, setting them to `None`, and only then runs `=destroy`. A field's declared class does not hold then, so reading a C field or calling a method through it would read `None`'s memory. NimToCy therefore checks `=destroy`, and every proc or method it passes the object to:

- A field holding a Python object may only be compared with `nil`, tested for truth or assigned, unless a test has shown it is not `nil`: inside `if self.f != nil:` (or `if self.f:`), or after `if self.f == nil: return`.
- The object may not be passed to anything NimToCy can't follow (Python, C, another module's procs), which could keep a reference to it or use its fields.

```nim
proc `=destroy`(self: Holder) =
  discard self.cache.len   # Error: `self.cache` is a Python object, which `=destroy` of Holder may find cleared to None: ...
  if self.cache != nil:
    self.cache.clear()     # fine
```

Two ways out: test the field for `nil` first, or mark the class `{.noGcClear.}`, so that the GC leaves its fields alone. A cycle made only of `{.noGcClear.}` objects then can't be broken, and leaks. `{.noGcClear.}` only keeps each field pointing at its object: a dict or list it holds that is collected in the same pass is still emptied by the GC. So don't keep a C resource only in a Python container (a pointer stored as an int in a dict, say) for `=destroy` to free; give it an object of its own whose `=destroy` frees it. The check doesn't see objects reached through C, such as one stored in a C struct and passed back to a callback.

### Python-Level Constructs

| Nim | Python |
|---|---|
| `method m(self: C; ...) {.base.}`, where `C` is a class of the module | a slot in `C`'s vtable: a subclass overrides it with `method m(self: D; ...)`. With `{.cpdef.}`, Python can call it too. |
| `proc m(self: C; ...)` | a plain C function of the module, called as `m(x)` or `x.m()`, which Nim picks by the argument's declared type. Only `method` makes a vtable entry. A cpdef `proc` of `C` is a Python method of `C` too. |
| `proc m(self: C; ...) {.def.}` | a Python method of `C`. Nim's calls (`x.m()`, `m(x)`, on `x` of a class) call its C body directly: as in Nim, only `method` dispatches dynamically, so a Python subclass's `m` is Python's to call. A subclass's `proc m {.def.}` is an error (Nim's calls through `C` would run `C`'s): declare both with `method`. Named arguments are passed in the parameters' order, as Nim evaluates them. |
| `proc p(self: C): T {.def, property.}`, ``proc `p=`(self: C; v: T) {.def.}`` | a Python property of `C`; Nim's reads of `x.p` and assignments to it call its C getter and setter directly. A subclass's property of the same name is an error: have `C`'s call a `method` that the subclass overrides. |
| `{.property.}`, special methods (`=init`, `$`, `len`, ...) | a Python method of `C`, which Python, not a vtable, dispatches (a special method declared with `method` is one too). |
| `proc f(_: typedesc[C])`, called `C.f()`; `proc f(cls: typedesc[C]) {.classmethod.}` | a static method; a class method, whose `cls` is the class it is called on (maybe a subclass). `=init_subclass` and `=class_getitem` are class methods without the pragma, and `=new` takes `cls` with none, as in Python. |
| `type P {.pyclass.} = ref object of B` (or `{.bases: [A, B].}`) | a plain Python `class`; fields with defaults are class attributes. With no base, decorator or `__init__` of its own, an `__init__` taking the other fields is generated. |
| `{.exceptval: v.}`, `{.exceptvalCheck: v.}`, `{.final.}` | a C function that returns `v` on error (always, or where `PyErr_Occurred` says so); a class that can't be subclassed |
| `auto` parameter / return | any object, or the type of each call's argument (see [Type checking](#type-checking)) |
| `args: varargs[T]`, `kw: PyKwargs`, `_: KwOnly`, `_: PosOnly` | `*args`, `**kw`, `*`, `/` |
| `iterator` | a generator; `yieldFrom x` is `yield from x` |
| `&"{x!r:>8}"` | f-strings |
| `"..."` where bytes are expected, `PyBytes("...")` | bytes literals (a constant) |
| `with x as y:`, `global x`, `del x`, `raise E from e` | the Python statements |
| `(var y = f(); y != nil)`, `(let y = f(); y)` | `(y := f()) is not None`, `(y := f())`. `(var y: cint = f(); y > 0)` gives it a C type. |
| nested procs, `from py/m import x` inside a proc | nested functions, local imports |

### C Declarations

C libraries are declared in Nim's standard FFI style, which the Nim checker understands natively:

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

- **Which declarations are extern:** anything with `importc`, given directly or through `{.push.}`. Procs, `object`/`enum` types, type aliases and `var`s are all supported. Each `header` is included by the C that uses it.
- **C names:** `importc: "struct X"` (or `"enum X"`, `"union X"`) is a tagged type; without a tag, the name is a typedef. `importc: "name"` gives a C name that differs from the Nim name.
- **C's enums:** a member of an imported enum is written by its C name, as Nim doesn't know its value. An array sized by one (`array[AV_PIX_FMT_NB, T]`) is declared with that name, so its length is C's. Reading all its items (a `for`, `@`, a list for Python) is an error, and so is an array indexed by the whole enum. Nim computes `len` and `high` of such an array from its own ordinal, so compare an index with the member instead.
- **`dynlib`:** a function of Windows' own libraries (`dynlib: "kernel32"`, as Nim's library binds `QueryPerformanceCounter`) is declared by `<windows.h>`, which is included, and called through a pointer of Nim's signature of it, so `var uint64` passes where C's takes a `LARGE_INTEGER *`. Any other `dynlib` (one Nim loads when the program starts) is not supported yet.
- **Other pragmas:** `{.varargs.}` is C's `...`, and `{.raises: [].}` says the function raises nothing.
- **Object results:** an imported function that returns a Python object (`proc PyUnicode_EncodeFSDefault(u: PyObject): PyBytes {.importc, header: "Python.h".}`) gives a new reference, and NULL means it raised. One that returns a borrowed reference (`PyTuple_GetItem`) says `{.borrowed.}`, and the caller takes a reference of its own.
- **Declaration-only modules:** a module with nothing but declarations, like [`examples/libav.nim`](examples/libav.nim), produces no module of its own. Other modules `from libav as lib import ...` it, and the Nim checker reads the same file.

### GIL Annotations

| Nim | Meaning |
|---|---|
| `proc f() {.nogil.}` | may run without the GIL |
| `proc cb() {.withGil.}` (callbacks from C threads) | takes the GIL on entry |
| `releaseGil:` block | releases the GIL for its body |
| `acquireGil:` block (inside a released region) | takes it back |
| `nogil` on extern functions | may be called without the GIL |

The blocks aren't called `nogil:`/`gil:` because a template named `nogil` would shadow the `{.nogil.}` pragma inside `{.push.}`.

The Nim checker doesn't model the GIL: code without it must not touch Python objects. See [`examples/filters.nim`](examples/filters.nim).

## Type Checking

`nimtocy --check file.nim` runs `nim check` with [`src/nimtocy/cy.nim`](src/nimtocy/cy.nim) imported implicitly. That module describes NimToCy's vocabulary to the checker:
- the Python types (`PyObject`, `PyDict`, ...), with permissive operators, attribute access and conversions;
- `Const[T]`;
- the NimToCy pragmas (`cpdef`, `def`, `readonly`, `public`, `nogil`, `withGil`, `property`, `pyclass`, `exceptval`, ...) and helper types (`OrNone`, `PyListOf`, `KwOnly`, ...);
- the GIL blocks.

The checker catches Nim's mistakes, such as wrong argument types, misspelled fields, missing arguments to C functions and undeclared names (see `tests/checkerrors/`). NimToCy's own rules (see [How it differs](#how-it-differs-from-regular-nim)) are nimc's, on the tree Nim typed, once the checker has passed (see `tests/errors/`).

`--check:on` translates and checks in the same run, and writes nothing for a file the checker finds an error in. Either way, all the files of a run are checked by one `nim check`, which reads each module once, and a check that passed isn't run again until a file, an option or the Nim compiler changes.

What the checker accepts beyond regular Nim:

- **Reading the source:** the checker reads each module as its imports, its types in one type section, a forward declaration of each proc, then the rest (with Nim's experimental `codeReordering`), so declarations can come in any order. A file that another one `include`s is checked as part of that one. Where the checker rewrites a line (as for `CPyClass`), columns after that point are off by what it added. `NIMTOCY_KEEP_CHECK=1` leaves the files Nim read in the temp dir, with `nim-command.txt` and `nim-output.txt`.
- **Cython's modules:** `libc/...` and `cpython/...` have no `.nim` file. The checker gets declarations for the common ones from [`src/nimtocy/stubs/`](src/nimtocy/stubs).
- **Modules that import each other** are read as one module, and each message is reported at the line of the file it is from. So within a cycle, a name that one module doesn't export is visible to the others, two of them can't declare a type or variable of one name, and a class of another that a file names without importing it is still undeclared. A name that two of them each keep to themselves (a type, a variable or a proc of no class) gets a name of its own in each (`cinitSentinelIn3`). A method of a base class may be overridden in a module of the cycle that comes first, an iterator may loop over another's, and each module that does `import py/m` has its own `m`.
- **Names:** `import m as name` gives only `name.x`, so a module's names do not clash with what a `from ... import` gives; a module may import from itself; an `{.anonymous.}` enum's name may be used again in another file; and `` `_ Name` `` is a name like any other.
- **Python's statements:** Python's exception classes and `raise ValueError("...")`, `raise X from cause`, f-strings (`&"{x!r}"`, which may name what is declared below them), `with`, `global`, `del`, `yieldFrom`, `a is b` and `a isnot b` of any two values, `a[i, j]`, `NotImplemented`, and a call of a Python object whose result is left unused. `except X` and `except (X, Y)` of a class that a module makes or imports from Python catch any exception; the names are still checked, and what is no class is an error.
- **Python's literals:** `{a, b}` and `{k: v}` are Python's, of any values, and so is `[a, b]` in a `{.def.}` proc (elsewhere, Nim's: see above, but where a `PyList` or `PyListOf[C]` is expected, as a proc's result, it is one, of items of `C`, a subclass's, or `nil`; and as a Python call's argument, `f([a, b])`, it is one list). Comprehensions and generator expressions (`[for ...]`, `{for ...}`, `(for ...)`) are errors, since they are not Nim: write the loop (see **Loops**). A list of like C values is still a C array, and a list or set of like Python values is a `PyListOf` or `PySetOf` them (a list of tuples, a `PyList`: a `PyListOf[T]` or `PyTupleOf[T]` holds Python objects or classes only). Of a Python set, `s.incl x` is `s.add(x)` and `s.excl x` is `s.discard(x)`, as Nim names them. `[nil]` goes where any list is expected. `newPyList(n)` is a list of `n` Nones, as `newSeq(n)` is a seq of `n` default items, and `newPyListOf[C](n)` a `PyListOf[C]` of them.
- **Python's builtins:** `isinstance`, `getattr`, `hasattr`, `str`, `dict`, `list`, `bytes`, `property(getter)`, and `range(n)` as a value. `PyDict(x)` inside an f-string is the class called. `print` is declared only by `from py/builtins import print`; Nim's `echo` needs no import. So are `sorted` and `reversed` (`from py/builtins import sorted`): a Nim file has `std/algorithm`'s instead.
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

## The C Backend

`nimtocy` writes C with `nimc`, which `nimble build` builds beside it. nimc compiles the Nim itself, from the tree that Nim's own semantic pass types. One `name.c` serves three targets, picked by what the build defines (and, failing that, by `<patchlevel.h>`'s version: `Py_TARGET_ABI3T` on 3.15's headers or later, the full API below):

1. **abi3t**, Python 3.15's stable ABI for free-threaded builds ([PEP 803](https://peps.python.org/pep-0803/)): one binary that every CPython from 3.15 on loads, with the GIL or without.
2. **The limited API of 3.12** (`-DPy_LIMITED_API=0x030C0000`), against 3.12's headers: one binary that 3.12, 3.13 and 3.14 (with the GIL) all load.
3. **The full API**, no limited macro, against a free-threaded Python's headers (`Py_GIL_DISABLED`): one binary for that one build.

```sh
./nimtocy -o:build pkg                     # build/pkg/**/name.c
cc -shared -fPIC -I"$(python3.15 -c 'import sysconfig; print(sysconfig.get_paths()["include"])')" \
   build/pkg/name.c -o build/pkg/name.abi3t.so   # macOS: add -undefined dynamic_lookup
```

Give all the files of a project in one run: their modules call each other's procs. Each `name.c` is one self-contained file: it includes `Python.h` and the C headers the module names. Link it with whatever C libraries the module wraps. On abi3t it exports `PyModExport_name` ([PEP 793](https://peps.python.org/pep-0793/)) and declares that it needs no GIL, and the built file's suffix is `.abi3t.so` (`.pyd` on Windows). On the other two targets it is a multi-phase module (`PyInit_name` returning `PyModuleDef_Init(&def)`), with the suffix `.abi3.so` for target 2 or the version's own (`.cpython-314t-darwin.so`, say) for target 3. `NIMTOCY_NO_PYINIT_EXPORT`, defined at the build, keeps `PyInit_name` out of the binary's exported symbols on targets 2 and 3, for linking many modules into one binary under a renamed entry point each, as PyAV's `setup.py` does for its bundle; on abi3t, `-D"PyMODEXPORT_FUNC=PySlot *"` does the same for `PyModExport_name`.

The APIs that 3.12's and 3.13's headers lack (`PyDict_GetItemRef`, `PyObject_GetOptionalAttr[String]`, `PyObject_HasAttrWithError`, `PyList_GetItemRef`, `PyIter_NextItem`, `PyUnicode_Equal`, the critical sections, `%T`/`%N` in `PyErr_Format`) are shimmed in runtime.h behind version checks. `Py_tp_vectorcall` (3.13+ in the limited API) is left out of a type's slots below that, which still construct through `tp_new`/`tp_init`. On target 2, 3.12's headers make `Py_INCREF`, `Py_DECREF`, `Py_XINCREF`, `Py_XDECREF`, `Py_NewRef` and `Py_XNewRef` calls into Python; runtime.h makes them inline again, as the full API has them, for 64-bit builds (a debug Python's total of references is then off). `-DNIMTOCY_CALL_REFCOUNT` keeps the calls. Two bugs in 3.12's and 3.13's `PyType_FromMetaclass` are worked around there: it takes a `Py_RELATIVE_OFFSET` `__weaklistoffset__`/`__dictoffset__`/`__vectorcalloffset__` at face value, with no offset added for where a class's own fields start (patched by hand before such a type is made); and a class with a relative `__dictoffset__` raises a `SystemError` from `PyObject_GenericGetAttr` on a missing attribute while its instance dict is unset (worked around with the class's own `tp_getattro`/`tp_setattro`). On Windows, target 3 also needs `/DPy_GIL_DISABLED=1` on the compiler's command line: the prebuilt `pyconfig.h` there links the `t`-suffixed import library (`python314t.lib`) only when the build defines the macro.

- `--directive:c_string_type=str --directive:c_string_encoding=utf8` (Cython's directive names, kept for compatibility): a `char *` becomes a `str`, and a `str` a `char *`.
- Each module has a `__test__` of its properties' docstrings that have examples, so doctest finds those, which it can't find on an extension type; it finds a function's or a method's itself, so each runs once.
- Modules may import each other's classes, as Python's may import each other's names: a base module may make a subclass of a module that imports it back (`new(Sub)`, `Sub(x)`). A class of such a module, which this one doesn't derive from, is looked up when a function first uses it if that module hadn't made it yet as this one started; using it in the module's own top-level code before then stops Python with a fatal error, where Python would raise.
- Tracebacks cite the `.nim` file, by proc and line.
- A closure is Nim's: it shares the variables it reads with the proc that made it.
- Modules keep their state in C variables: no subinterpreters, no reloading.
- Modules linked into one binary (a bundle) share one copy of the runtime's cold helpers: with GCC or Clang, outside Windows, they are weak hidden symbols. A module linked alone keeps all of them, unless LTO drops what it doesn't use; `-DNIMTOCY_STATIC_RUNTIME` makes them static again.

## Layout

```
src/nimtocy.nim            CLI
src/nimtocy/parse.nim      wrapper over compiler/parser
src/nimtocy/imports.nim    finds what a run's files import, for the checker
src/nimtocy/check.nim      `--check`: runs `nim check` with cy.nim
src/nimtocy/cy.nim         declarations for the Nim checker (embedded)
src/nimtocy/cytypes.nim    Python's object and exception types, for cy.nim
src/nimtocy/stubs/         Cython's libc/ and cpython/ modules, for the checker (embedded)
src/nimc.nim               `nimc`: Nim to C
src/nimtocy/nimc/          its front end (Nim's semantic pass) and its C
  emit.nim, classes.nim      code generation, of procs and of classes
  rules.nim, rules_*.nim     NimToCy's rules beyond Nim's, on the typed tree
  stdpxd.nim, pxdparse.nim   Cython's libc/ and cpython/ modules, as C declarations
  runtime.h                  the C that every generated file starts with (embedded)
examples/                  codec-context and GIL examples, libav bindings in Nim
tests/cases/               feature tests (+ *_check.py behavior checks)
tests/errors/              the errors of NimToCy's rules, as nimc reports them
tests/checkerrors/         mistakes `--check` must catch
tests/nimc/                the .pxd parser, on its own (`nim r tests/nimc/tpxd.nim`)
tests/bench/               nimc's C, timed
```

`nimble test` runs the Nim checker over every example and case, and nimc over each of `tests/errors`, whose messages must be those expected. It compiles every case and example with nimc; with a C compiler and a Python 3.15 or later (`NIMTOCY_PYTHON_ABI3T`, else `python3.15t` and `python3.15`), it builds the test cases as `.abi3t.so` once and runs the checks with each of those Pythons. The same C is then built again for the other two targets, each skipped when its Python is missing: `-DPy_LIMITED_API=0x030C0000` against a 3.12's headers (`NIMTOCY_PYTHON_312`, else `python3.12`; run by it, and by 3.13 and 3.14 too, `NIMTOCY_PYTHON_313`/`NIMTOCY_PYTHON_314`, when found), and the full API against a free-threaded 3.14's headers (`NIMTOCY_PYTHON_314T`, else `python3.14t`) and a GIL 3.14's (`NIMTOCY_PYTHON_314`, else `python3.14`). Last, it times `tests/bench/guard.nim` built by nimc, with the first of those Pythons that has the GIL, and prints the table. It runs its programs as many at once as there are processors, builds nimc again only when a source of it changed, and stops if another tester is running, since they share build directories in the temp dir.

The compiler's parser comes from the Nim sources. `config.nims` uses the running compiler's tree if it is complete. Otherwise (Homebrew ships it without `dist/`) it falls back to the nimble `nim` package of the same version (`nimble install nim@2.4.4`).
