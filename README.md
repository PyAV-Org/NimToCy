# NimToCy

NimToCy turns Nim into Python extension modules. You write a `.nim` file, in Nim, typed and checked by Nim's own checker, and get a module that Python imports. NimToCy writes C itself, one self-contained `name.c` per module, for Python 3.15's free-threaded stable ABI, `abi3t`. See [The C backend](#the-c-backend).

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

Translate a project in one run, by naming its files or directories together: the modules they import are then read once, and one run reports every file's errors. `-p:DIR` adds a search path (to find `libav.nim`, say). An output file whose content would not change is not rewritten, so the C compiler rebuilds only what did change. The results of compile-time evaluation (`when`, `{.compileTime.}`) are kept in the temp dir between runs; `NIMTOCY_NO_CACHE=1` turns that off.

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

The source is real Nim: NimToCy reads it with Nim's own parser, and `--check` runs Nim's own `nim check` over it. Where Nim and Python disagree, NimToCy follows Nim or rejects the code. What changes is what the code runs on. There is no Nim runtime, so memory, strings and containers are Python's; a module adds a vocabulary for Python's side; and a few of Nim's features take a different shape, or are errors, because a Python module can't express them.

### There Is no Nim Runtime

- **Memory is Python's:** reference counted and collected by Python's GC, not Nim's ARC/ORC. A `ref object` is a Python heap type, and `=destroy` is its destructor. Nim's other hooks, `=copy`, `=sink`, `=dup` and `=wasMoved`, have nothing to hook into, and are errors.
- **The GC can clear fields before `=destroy` runs.** In a reference cycle, Python's GC sets an object's fields to `None` before it frees it, so `=destroy` is checked: it may read a Python field only after testing it for `nil`, unless the class is marked `{.noGcClear.}` (a cycle made only of such objects then can't be broken, and leaks). It may not pass the object to anything NimToCy can't follow (Python, C, another module's procs), which could keep a reference to it or use its fields.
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

- **Python's types:** `PyObject` (any object), `PyDict`, `PyList`, `PySet`, `PyTuple`, `PyBytes`, `PyInt`, `PyFloat`, `PyBool`, and typed forms (`PyListOf[T]`, `PyDictOf[K, V]`, `OrNone[T]`, `PyUnion[A, B]`, `(A, B)`), `MemoryView[T]`, `Iterator[T]`, `PyKwargs`.
- **Python's names for a proc:** `{.def.}` is a Python function or method, `{.cpdef.}` both a C function and a Python one, and a plain `proc` a C function, which Python can't call.
- **Python's special methods** are spelled `` `=name` ``: `` `=init` `` is `__init__`, `` `=repr` `` `__repr__`; `$`, `len`, `` `[]` `` and `contains` are `__str__`, `__len__`, `__getitem__` and `__contains__`.
- **Class and field pragmas:** `{.public.}`, `{.readonly.}`, `{.property.}`, `{.pyclass.}`, `{.final.}`, `{.noGcClear.}`, `{.exceptval: v.}` and others.
- **C's `const`:** Nim has no `const` qualifier, so it is a type: `ptr Const[T]` is `const T *`.
- **The GIL:** `{.nogil.}`, `{.withGil.}`, and `releaseGil:` and `acquireGil:` blocks.
- **Python's imports:** `import py/numpy as np` and `from py/os import fspath` are Python's `import`s. `import m` and `from m import X` of a Nim module are declarations only, and `from libav as lib import X` reads `X` as `lib.X`.

C libraries are declared in Nim's usual FFI style (`importc`, `header`).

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

- **One proc per name:** a Python module has one function of each name. Procs of one name may be imported from different modules, and a call goes to the one whose first parameter is nearest the argument's class, but two procs of one name in one module are an error. So are two names that differ only in case or `_`, which Nim treats as one.
- **`C(x)` of a class:** where `x` is of a class that `C` derives from, or one that derives from `C`, it is Nim's conversion, the object itself, not a call of the class: `Base(sub)` is `sub`, and `Sub(base)` checks that the object is a `Sub` (TypeError if not; `nil` passes). Any other `C(x)` calls the class, as Python does.
- **Only `method` dispatches:** a `method` is a vtable slot in its class, which a subclass overrides. A `proc` of a class is a plain function of the module, and a `proc` named like a method of the class or its base is an error.
- **Default arguments** must be constants, conversions of constants (`cint(3)`) or `seq`s of them (`@[]`, `@[1, 2]`). Python makes a default once, when the function is defined, and Nim at each call, so a default that calls a proc or makes an object, list, dict, set or bytearray is an error: make the value in the body.
- **Templates and compile-time procs** are not emitted: a `{.compileTime.}` proc's calls, and a template's whose arguments are all `static`, are replaced by their values. Other templates are errors.
- **`var` parameters of Python types** (`acc: var PyObject`) need a C proc (not `{.def.}`): the body reads and writes `acc[]` through a pointer, and callers must pass a variable, which changes as the proc runs. Python callers can't pass a variable, so `var` on a `{.def.}` or `{.cpdef.}` proc is an error.
- **`cpuEndian`** is read from Python's `PY_BIG_ENDIAN` where the C compiler runs, not folded to the translating machine's byte order.
- **`isMainModule` is false:** an extension module is imported.
- **Closures** are Nim's: a proc keeps the variables its closures read in an environment it and they share.

### Nim That Is an Error Here

Some code that Nim compiles is an error, because its answer is already known or because Python would read it another way:

- A comparison whose answer the types decide, such as `s == 3` of a `str`, `u < 0` of an unsigned `u`, or `x == nil` of a C number.
- A negative literal index, `x[-1]`, on a list, str or C array.
- `` `=del` `` without a key on a class (a `ref object`, not a `{.pyclass.}`): use `=destroy` instead.
- `declared` and `compiles` in a `when`, whose evaluation doesn't see the module's other declarations.

Not supported yet: `mitems` and `mpairs`, a `seq` field or a module's `seq`, a `seq` that a closure shares, comprehension syntax, and Nim's other hooks.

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

## The C Backend

Python 3.15 has a stable ABI for free-threaded builds, `abi3t` ([PEP 803](https://peps.python.org/pep-0803/)): one extension binary that every CPython from 3.15 on loads, with the GIL or without. `nimtocy` writes C for it with `nimc`, which `nimble build` builds beside it. nimc compiles the Nim itself, from the tree that Nim's own semantic pass types (see [docs/nim-to-c.md](docs/nim-to-c.md)):

```sh
./nimtocy -o:build pkg                     # build/pkg/**/name.c
cc -shared -fPIC -I"$(python3.15 -c 'import sysconfig; print(sysconfig.get_paths()["include"])')" \
   build/pkg/name.c -o build/pkg/name.abi3t.so   # macOS: add -undefined dynamic_lookup
```

Give all the files of a project in one run: their modules call each other's procs. Each `name.c` is one self-contained file: it includes `Python.h` and the C headers the module names. It asks for the limited API of 3.15 (`Py_TARGET_ABI3T`), exports `PyModExport_name` ([PEP 793](https://peps.python.org/pep-0793/)) and declares that it needs no GIL. Link it with whatever C libraries the module wraps, and give the result the suffix `.abi3t.so` (`.pyd` on Windows).

- `--directive:c_string_type=str --directive:c_string_encoding=utf8` (Cython's directive names, kept for compatibility): a `char *` becomes a `str`, and a `str` a `char *`.
- Each module has a `__test__` of the docstrings with examples, so doctest finds the examples of a class's properties.
- Tracebacks cite the `.nim` file, by proc and line.
- A closure is Nim's: it shares the variables it reads with the proc that made it.
- Modules keep their state in C variables: no subinterpreters, no reloading.
- Modules linked into one binary (a bundle) share one copy of the runtime's cold helpers: with GCC or Clang, outside Windows, they are weak hidden symbols. A module linked alone keeps all of them, unless LTO drops what it doesn't use; `-DNIMTOCY_STATIC_RUNTIME` makes them static again.

## Layout

```
src/nimtocy.nim            CLI
src/nimtocy/parse.nim      wrapper over compiler/parser
src/nimtocy/types.nim      Cython type model (still used internally: see below)
src/nimtocy/translate.nim  finds a file's imports and reports its errors
src/nimtocy/check.nim      `--check`: runs `nim check` with cy.nim
src/nimtocy/cy.nim         declarations for the Nim checker (embedded)
src/nimtocy/cytypes.nim    Python's object and exception types, for cy.nim
src/nimtocy/stubs/         Cython's libc/ and cpython/ modules, for the checker (embedded)
src/nimc.nim               `nimc`: Nim to C (docs/nim-to-c.md)
src/nimtocy/nimc/          its front end (Nim's semantic pass) and its C
  emit.nim, classes.nim      code generation, of procs and of classes
  stdpxd.nim, pxdparse.nim   Cython's libc/ and cpython/ modules, as C declarations
  runtime.h                  the C that every generated file starts with (embedded)
tools/cy2nim.py            one-time converter: pure-Python-mode Cython (.py + .pxd) -> .nim
tools/cycompare.py         compares a port's generated .py with the Cython it replaced
examples/                  codec-context and GIL examples, libav bindings in Nim
tests/cases/               feature tests (+ *_check.py behavior checks)
tests/errors/              translator error-reporting tests
tests/checkerrors/         mistakes `--check` must catch
tests/nimc/                the .pxd parser, on its own (`nim r tests/nimc/tpxd.nim`)
tests/bench/               nimc's C, timed
```

`translate.nim` still generates Cython-style `.py`/`.pxd` text internally (the
code the Cython backend used to write), but nothing reads or writes it now:
`nimc` only uses `translate()` to find a file's imports and to report
translation errors, which still define what NimToCy accepts beyond regular
Nim. Replacing that code generation with something nimc can use directly is
future work.

`nimble test` checks the error messages and runs the Nim checker over every example and case. It compiles every case and example with nimc; with a C compiler and a Python 3.15 or later (`NIMTOCY_PYTHON_ABI3T`, else `python3.15t` and `python3.15`), it builds the test cases as `.abi3t.so` once and runs the checks with each of those Pythons. Last, it times `tests/bench/guard.nim` built by nimc, with the first of those Pythons that has the GIL, and prints the table. It runs its programs as many at once as there are processors, builds nimc again only when a source of it changed, and stops if another tester is running, since they share build directories in the temp dir.

The compiler's parser comes from the Nim sources. `config.nims` uses the running compiler's tree if it is complete. Otherwise (Homebrew ships it without `dist/`) it falls back to the nimble `nim` package of the same version (`nimble install nim@2.4.4`).
