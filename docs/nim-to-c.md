# Nim to C: design

Status: done, 2026-12-16. Every stage below is built; see also the
[Stage 0 findings](#stage-0-findings). A follow-up, [Three targets, one
C](#three-targets-one-c), later made nimc's one C serve 3.12's limited API
and a free-threaded 3.14's full API too, not abi3t alone. Since 2026-12-18
the Cython backend and `translate.nim` are gone: `imports.nim` finds what
the files import, and NimToCy's rules beyond Nim's are nimc's own, checked
on the typed tree (`nimc/rules*.nim`). Where this document says what "the
translator" does, read it as the record of what nimc kept from it.

## Goal

Compile NimToCy's Nim straight to C for Python's stable ABI (abi3t, 3.15+),
without going through the Cython `.py` first. The semantics are Nim's.
Memory is Python's: reference counts and Python's GC, no Nim runtime, no
ARC/ORC.

Today the C backend compiles the translator's Cython output, so it has to
keep Cython's rules even where Nim's differ. Some rules can't be written in
Cython at all:

- **Immutable types.** A Cython extension type's attributes can be
  reassigned (`Point.norm = f`). A Nim object type's procs are fixed.
- **Static dispatch.** In Nim, `p.norm()` with `p: Point` calls Point's
  `norm`. Only a `method` dispatches dynamically. A Cython `def` method is
  looked up by name on every call.
- **Nim's typing.** The translator re-derives types with its own heuristics
  (`typeOfExpr`, `pyValue`, `cValue`). Each gap is a bug: `cython.cdiv` of a
  Python object, `mod` of an untyped loop variable. Nim's own checker
  already types every expression exactly.
- **Errors at the source.** Tracebacks name `.py` lines, not `.nim` lines.

## What stays

- **The runtime.** `runtime.h`: abi3t-only calls, vectorcall wrappers,
  `__ntc_parse`, generators, the function type, tracebacks, the fast paths
  for builtins.
- **The C emitter's discipline.** `Val` (code, type, temporary, owned
  reference), `objTmp`/`cTmp`/`release`/`later`, `chk` and the error
  labels, the unbound-local flow analysis.
- **Class machinery.** `gdecl.nim`'s type specs, slots, vtables, GC
  traverse and clear, `tp_new`/`tp_dealloc`, properties, special-method
  slots.
- **Python-visible behavior.** Module and class names, argument parsing,
  exceptions, `__test__`, docstrings.
- **The Cython backend.** It stays for wheels before 3.15 (PyAV ships
  3.12 abi3 and 3.14t). See [Two backends](#two-backends-one-semantics).

## Today

```
.nim --(Nim parser)--> PNode --translate.nim--> .py + .pxd text
     .py + .pxd --pyparse/pxdparse--> pyast + model --gen*.nim--> .c
.nim + cy.nim --check.nim rewrites--> nim check   (--check only)
```

`translate.nim` (6.9k lines) does two jobs: it decides what the Nim means
(types, overloads, effects), and it writes that meaning as Cython. The C
backend (6.2k lines in `cgen/`) then reads the Cython back.

## Proposal: compile Nim's typed tree

```
.nim + cy.nim --Nim sem (compiler as library)--> typed PNode --nimc--> .c
```

1. **Front end: Nim's semantic pass.** Run the Nim compiler's `sem` in
   process over the source and `cy.nim`, as `--check` does now through
   `nim check`. Every call in the result names its proc (`nkSym` to a
   `PSym`), every expression has a `PType`, templates and generics are
   expanded, and overloads are resolved.

2. **Python API in `cy.nim`, declared once.** Each Python-facing proc in
   `cy.nim` says what C it is, with a pragma that works like `importcpp`:

   ```nim
   proc add*(a: PyList; x: PyObject) {.capi: "PyList_Append(#1, #2)", raises: [Exception].}
   proc len*(a: PyList): int {.capi: "PyList_Size(#1)".}
   ```

   The pragma is `capi`, not `c`, which a proc or a parameter might be
   named. `#n` is argument n as an object (a C value boxed), and `$n` its
   C value. `cy.nim` then becomes the one description of the Python API,
   for the checker and for the backend alike. What doesn't fit a pattern (a fast
   path, `str()` of a C integer) names a `runtime.h` function.

3. **Back end: `nimc`.** It walks the typed tree and emits C. Its object
   layer is its own, modelled on `Gen`'s: `Gen`'s helpers are tied to the
   Python AST, and `nimc` has none. It shares `runtime.h` with the C
   backend. `pyparse`, `pxdparse` and `pyast` aren't used.

4. **Dynamic values.** Operations on `PyObject`/`PyDyn` (attributes,
   calls, operators) become generic Python calls (`PyObject_GetAttr`,
   `PyObject_Vectorcall`, `PyNumber_*`), as they do now.

### Mapping

| Nim | C |
|---|---|
| `proc` with C types only | a static C function; `{.raises: [].}` means no error return |
| `proc` with `{.def.}` | a C function, plus a vectorcall wrapper in the method table |
| `proc` on a class, called from Nim | a direct C call (static dispatch) |
| `method` | a vtable slot; a Python override is checked for, as `cpdef` is now |
| `ref object of RootObj` | a heap type from a spec; fields in the object struct |
| `iterator` | a generator object (`__ntc_gen`), the frame state in a struct |
| `raise` / `try` | Python exceptions, error labels (as today) |
| `seq`-like `PyList` | a Python list; copy on assignment, unless moved (`sink`, last read) |
| `div`, `mod` of C integers | C's `/`, `%`, unchecked (as `-d:danger`) |
| generics, templates | templates expanded by `sem`; generic procs are not compiled yet (an error) |

## Semantics that change

Each of these is a decision for you.

1. **Procs on a class dispatch statically.** *(Built, for both
   backends, in the translator: 3e27510 and after.)* A Nim caller of `p.norm()`
   runs Point's `norm`, even when `p` is a Python subclass that overrides
   it. Python callers still look it up by name. That's Nim's rule; `method`
   keeps dynamic dispatch. This is the `defCalls` speedup: no method lookup,
   no argument parsing, no boxing of the result.

   **Cython can express this too.** Emit the body as a module-level
   `@cython.cfunc` (`_Point_norm(self: Point)`) and the `def` method as a
   wrapper that calls it, then point Nim callers at `_Point_norm`. The
   translator can do this today for both backends, before any of `nimc`
   exists.

2. **Types are immutable** (`Py_TPFLAGS_IMMUTABLETYPE`). `Point.x = ...`
   raises `TypeError`. Static methods then go into the method table
   (`METH_STATIC`), not onto the type with `PyObject_SetAttr` after it is
   made. Cython can't express this, so its wheels would still allow the
   assignment.

3. **Tracebacks name `.nim` files and lines.**

4. **Integer arithmetic stays unchecked.** It's Nim's `-d:danger` form, as
   it is now. Overflow and range checks could become an option later.

## Two backends, one semantics

PyAV would ship the Cython backend's output for 3.12 abi3 and 3.14t, and
`nimc`'s for 3.15 abi3t. A program shouldn't behave differently by wheel.
Rules:

- **Where Cython can express a rule, the translator adopts it too.**
  Static dispatch (decision 1) and the comprehensions made from loops are
  examples.
- **Where it can't** (immutable types), the difference is accepted only
  where a correct program can't see it: reassigning a class attribute is
  outside the subset.
- **Features only `nimc` could compile** (generics, templates, macros) stay
  errors in the source until the Cython backend is retired.

## The checker's rewrites

`check.nim` edits the source before `nim check`, so that Python's dynamic
habits type-check in Nim:

- converters from `PyDyn` to each class;
- procs for member names that several classes share (`nimtocy_shared.nim`);
- a twin proc for each `def` iterator;
- `pyKwCall` for keyword calls;
- tuple unpacking of objects;
- renames.

These shims shape the typed tree that `nimc` would read. Each needs one of:

- **(a)** `nimc` recognizes it and emits the dynamic operation it stands
  for;
- **(b)** it moves into `cy.nim` as ordinary declarations, which is better.

Stage 0 lists them and picks one for each.

## Testing

- **A third backend in the tester.** `tests/cases/*.nim` with their
  `*_check.py` already run under Cython and the C backend. `nimc` would run
  the same checks, plus `tests/errors` for its own errors.
- **Differential runs.** The same check script against the Cython build and
  the `nimc` build.
- **PyAV.** Its test suite, on free-threaded and GIL 3.15, as each stage
  can build more of it.
- **Benchmarks.** The existing suite, against Cython abi3 and the current
  C backend.

## Stages

0. **Spike: sem in process.** Done; see the findings. What it leaves
   before Stage 1, **`cy.nim` for a back end**: dynamic templates that
   keep their operations (done: 80a9203); the `{.c: ...}` pragma, with
   errors and references, on the procs Stages 1 and 2 use. `--check` must
   pass as before.
1. **C-only code.** Done (`src/nimc.nim`, `src/nimtocy/nimc/`). Procs on
   C scalars, pointers, arrays, structs (ours and a header's), enums and
   tuples; `importc` procs; `def` procs over C's numbers and tuples of
   them, converted as Cython converts them; loops over ranges, cy.nim's
   `range` and arrays. Module variables take their value from the typed
   declaration Nim keeps on each. A check doesn't keep other top-level
   statements typed, so for `nimc` the checker puts each (a `when` of
   statements too) in a proc of its own (`nimtocyTop…`), which the module
   calls when it starts. `nimble test` runs `cints`, `carrays`, `scalars`
   and `plain` with it. Not here because the translator has none of them
   either: object variants, and objects that inherit without `ref`.
2. **Python objects.** `PyObject`, `PyList`, `PyDict`, `PyStr`, and `def`
   procs with their wrappers. Also exceptions, `{.raises.}`, `try`, `with`,
   f-strings. Done so far: objects, literals, dynamic calls (keywords,
   `*args`, `**kwargs`), `raise` (and `from`), `try` with `except` and
   `finally`, `with`, f-strings, `{.raises: [].}` and module imports;
   `nimble test` runs `objects`, `raising`, `calls` and `comprehensions`
   with `nimc`. A
   `def` proc takes keywords, keyword-only parameters, `*args` and
   `**kwargs` as Python does. A proc that
   may raise says so by its result, as Cython's do. Each object a function
   holds is declared at its start and released at its end, so an error
   may leave from anywhere. Python's builtins that have no one C call
   are called as builtins (`{.capiBuiltin: "sorted"}`). `x.f()` of a
   Python object is its method, as the translator writes it, even where
   Nim resolves it to the module's `f`: Nim keeps no mark of the dot, so
   `nimc` reads it in the checker's text. Still to do: `{x=}` and formats
   made of values in f-strings, a `for` over a `str`'s characters, and the
   operations of `bytes` and slices that cy.nim declares.
3. **Classes.** Layout, fields, static-dispatch procs, methods
   (vtable/override), properties, special methods, GC, `=destroy`.
   Immutable types. Done (`nimc/classes.nim`, from the `counters`
   case): a heap type per class, its fields in a struct at an offset
   known once the type is made (abi3t's opaque layout), each object
   field None to start with and shown to the collector; `readonly` and
   `public` fields; `=cinit`, `=init` and `=destroy`; `def` procs of
   `self` as methods, and plain ones as functions that dispatch
   statically; `x of C`, which the checker now writes `x =?= C`
   (`pyIsInstance`) so that it is kept. A `PyList` is copied where it is
   stored as the translator copies it. `method`s (the `dispatch` case)
   are a vtable per class, its base's slots first; a cpdef one checks
   for a Python subclass's method of its name, and a slot's methods may
   all raise if one may. Properties, and `name=` setters, are getsets.
   Special methods (the `specials` case) fill the type's slots, each
   calling the method's Python function as the C backend's do; Nim's
   call of one is Python's operation, as the translator writes it, so a
   subclass's is found. A class's `items` (the `iters` case) is
   `__iter__`, a generator of the runtime's: its variables, and any C
   variable that may outlive a `yield`, are its frame's. A Python class
   (`{.pyclass.}`, the `pyclasses` case) is made as the module starts,
   as a `class` statement is: its procs are functions in its namespace,
   its fields attributes, and a call of its method is Python's, which
   finds a subclass's. It gets the `__init__` the translator writes.
   Static and class methods (the `statics` case): for nimc the checker
   reads a first parameter `typedesc[C]` as `PyClassOf[C]`, the class as
   a value, so that the body is typed (a proc of a `typedesc` is a
   generic one) and `C.f(x)` calls it; Python's are `METH_STATIC` and
   `METH_CLASS`. `C.name(args)`, `C.name` and `C[key]` keep what they
   are (`pyAs`), and a special method that fills no slot is a method.
   The `hooks` case: attribute hooks, descriptors, `pow`, the buffer
   protocol (its slots call the procs, as a `Py_buffer` is no Python
   value), `=weakref` (`__weaklistoffset__`), `{.final.}` and
   `{.noGcClear.}`. A Python class (the `pyextras` case) has its class
   attributes, properties, static and class methods, `items`, `=del`,
   `{.bases: [...]}`, `{.decorator: d.}`, and bases and decorators of
   Python's modules, which nimc reads from the source's `from py/m
   import x` (the checker has each a `PyObject`); `super()` is
   `super(C, self)`. Docstrings (the `docs` case) are the source's doc
   comments, as the translator reads them. What is left of classes is
   the translator's errors: `=new` and `=del` of an extension type.
4. **Iterators and closures.** Done (the `closures` case). A `def`
   iterator is a generator of the runtime's, as a class's `items` is: its
   parameters and variables are its frame's. A `for` over it, and a call
   where no loop is (the checker's twin, a proc of its name), use its
   object; `yieldFrom` is a call now, so nimc sees it; a bare `return`
   (the checker's `raise StopIteration`) ends it. Nim's closures, nested
   procs and `proc` values, are Nim's and not Python's lambdas: a proc
   keeps the variables its closures use in an env, a box made as it
   starts, which it and they share, so a closure sees a variable as it is
   when the closure runs. A nested proc takes the env last; a closure as a
   value (`proc (x: int): int`, which is a Python object to the
   translator) is a box of the function and the env, and every call of
   one may raise. For the same reason, the C backend now makes a cell of
   a variable that nested code reads and its function binds again, and of
   one a nested `def` declares `nonlocal`. Not done: a closure in a
   closure, one over a loop's variable or `result`, and nested iterators.
5. **Modules.** Imports between modules: C functions and types, imported
   at module start as today. PyAV builds. Done so far: `nimc` takes
   folders and checks its files as nimtocy's check does, the modules of an
   import cycle as one (each file's symbols are those from its lines). A
   module calls another's procs through the C functions it exports (by
   name and parameter types, checked by their C signature), and uses
   another's classes through their structs, its type imported as it
   starts (`__ntc_import_type`, which checks the struct's size); a
   subclass takes its base's slots and the base's vtable. A class whose
   base is local is made before the module imports the others, so the
   modules of a cycle find each other's. Which procs may raise is worked
   out over the whole run. The `mods_*`, `ring_*`, `shapes`/`tiles` and
   `cnums` groups test it, and `idioms` the Python and C that PyAV
   writes. Done: PyAV builds from nimc's C (51 modules, with
   `c_string_type=str` and `c_string_encoding=utf8`) and passes its
   tests, as many as its Cython build does (673 and 27 skipped). Where
   Nim's overloads resolve a form unlike the translator, nimc follows
   the translator: a comparison or index through cy.nim's converters is
   Python's, a store through a `char *` is C's, and `builtins.x` finds
   the proc's own import of `x` first. Each module has a
   `__test__` of its properties' examples, which doctest can't find
   itself (a function's it does, so those aren't in it twice).
   `PyTupleOf[C]` is now a type of its own, so a loop over one has `C`s.
6. **Switch.** PyAV's 3.15 abi3t wheel uses `nimc`. The current C backend
   (`--c`) is retired once `nimc` covers what it does. Done: nimc compiles
   every case, the examples and the bench, which times its C within 1.2
   times Cython's (and faster at most cases). `nimtocy --c` runs nimc,
   which `nimble build` builds beside it, so PyAV's `scripts/nimtocy.sh`
   is as it was, and PyAV so built passes its tests (673 and 27 skipped).
   `cgen/` is gone; nimc keeps its runtime and its `.pxd` parser.

## Three targets, one C

PyAV drops Cython entirely, rather than shipping its abi3 and 3.14t wheels
from Cython's own output as the "Two backends" plan above had it: one
`name.c` now serves three targets (the README's "The C Back End" has the
build commands and entry points):

1. abi3t, as before: `Py_TARGET_ABI3T`, exporting `PyModExport_name`.
2. `-DPy_LIMITED_API=0x030C0000` against 3.12's headers, run by 3.12, 3.13
   and 3.14 (the GIL): a classic multi-phase module, `PyInit_name`.
3. The full API, no limited macro, against a free-threaded 3.14's headers:
   the same classic multi-phase module as target 2's.

Picked by what the build defines; failing that, `<patchlevel.h>` first,
then abi3t on 3.15's headers or later, the full API below.

`runtime.h` shims what targets 2 and 3 lack that abi3t has (3.12's and
3.13's headers are missing some of what 3.14's and later add): `static
inline` functions and macros behind `__NTC_HAVE_313`/`__NTC_HAVE_314`
(from `Py_LIMITED_API`'s own value on a limited build, or `PY_VERSION_HEX`
otherwise), so the generated C calls the same names on every target.
`Py_tp_vectorcall` (3.13+ in the limited API) is left off a type's slots
below that: `C(args)` goes through `tp_new`/`tp_init` there, as it does
with no `=cinit` anyway. Two bugs of 3.12's and 3.13's own
`PyType_FromMetaclass` needed working around, found by building every
test case (and PyAV) for target 2 and watching real Pythons run them,
not by reading: a `Py_RELATIVE_OFFSET` `__weaklistoffset__`,
`__dictoffset__` or `__vectorcalloffset__` is taken at face value, as
`tp_weaklistoffset` (etc.) itself, with no offset added for where the
class's own fields start — unlike an ordinary member's offset, which the
same call does adjust; a bad write at `obj + that`, with no SystemError
or other sign of it, once a weakref (etc.) is made. Patched by hand, on
such a target, right before such a type is made (`runtime.h`'s
`__ntc_fix_relative_member(s)`): the base's own basicsize added to the
offset, `Py_RELATIVE_OFFSET` taken back off. Separately, a class with a
`Py_RELATIVE_OFFSET` `__dictoffset__` raises a `SystemError` from
`PyObject_GenericGetAttr` for any missing attribute while its instance
dict is still unset; worked around, below 3.14 only (3.14 fixes both),
with the function's own `tp_getattro`/`tp_setattro`, managing the dict by
hand.

`tests/tester.nim` builds every case (and PyAV) for all three targets now
(`NIMTOCY_PYTHON_312`/`_313`/`_314`/`_314T`, each skipped with its Python
missing), and PyAV's own tests pass on targets 2 and 3 too, with no
failures (675 passed, 25 skipped on target 2; 664 passed, 36 skipped on
target 3, the extra skips there only Pillow missing from that scratch
venv) against abi3t's own 673 passed, 27 skipped. Target 2's build also
passes PyAV's tests run by a plain-GIL 3.14 (657 passed, 43 skipped).

Windows (`build.ps1`) builds and runs the same cases for all three
targets too, with NuGet's `pythonarm64` 3.12/3.13/3.14 and
`pythonarm64-freethreaded` 3.14, matching the Mac's pass/fail counts.
Target 3 there needs `/DPy_GIL_DISABLED=1` on the command line: unlike
Unix's, the prebuilt Windows `pyconfig.h` only autolinks the `t`-suffixed
import library when the macro is defined by the build itself, not from
the headers alone.

## Stage 0 findings

`tools/semspike.nim` runs `sem` in process, with the arguments of the
`nim check` that `--check` runs, and prints each proc of a module with the
proc each call resolved to and its type. It needs `-d:nimcore`, and two
things `nim check` does: the `nimcheck` define, and a `prefixDir` where
Nim's `config/` and `lib/` are.

**It works.** Every case's typed tree matches the source, with no errors
where `nim check` has none:

| Module | `sem` | Procs |
|---|---|---|
| `tests/cases/cints.nim` | 0.41 s | all |
| `tests/cases/features.nim` | 0.66 s, 53 MB | 249 |
| PyAV `av/frame.nim` | 6.3 s (`nim check`: 6.1 s) | 697 |

**Compile time is the cost.** PyAV's FFmpeg bindings dominate: one
`--check` of all of PyAV (49 modules, one module graph) takes 9.3 s,
where translating it takes 1.2 s. A `nimc` build would take about 10 s,
unless the bindings' typed modules are cached between runs (Nim's IC, or
our own). One module graph per run is required; one per module would
cost 6 s each.

**`cy.nim`'s stand-ins lost what a back end needs** (fixed in 80a9203). Of its 505
declarations, 330 are typed procs with a `discard` body: those are already
option (b), declarations a pragma can give C. But the dynamic operations
are templates whose expansion drops the operation: `s.upper()` is
`pyResult()`, with no receiver and no name, and `o.x` is a `pyAttr` macro.
These must expand to calls that keep the receiver, the name and the
arguments (`pyCallMethod(s, "upper")`) before anything can read them.

**`cy.nim`'s type aliases survive.** A type keeps the name it was
written with on its symbol: `bint` is a `tyBool` named `bint`, `PyStr` a
`tyString` named `PyStr`, and a generic alias (`Const[cchar]`,
`PyDictOf[PyStr, int]`) a `tyGenericInst` of it. (`string` and `PyStr`
are one type to the translator anyway: Python's `str`.) The exception is
`OrNone[T]`: `--check` writes it `(T)`, so that a subclass goes where its
base is expected, and `nimc` reads it from the declaration as written.
`SPIKE_TYPES=1` prints what each parameter's type wraps.

**The `{.c: "..."}` pragma works,** prototyped on ten procs (`len`,
`contains`, `[]`, `[]=`, `$`, `==` and `+` of `PyObject`, `add` of
`PyList`, `keys` and `values` of `PyDict`): a custom pragma
(`template c*(pattern: string) {.pragma.}`) is on the proc symbol of each
typed call, and `#1`, `#2` expand to its typed arguments. It needs three
more things:

- **Parameter types, not `auto`.** `o == 3` passes `3: int` where C wants
  an object: the back end boxes an argument by the parameter's type, so a
  Python-facing parameter must say `PyObject`.
- **How an error is reported.** By the result's type: NULL for an object,
  -1 for an integer, `-1 && PyErr_Occurred()` where -1 is a value;
  `{.raises: [].}` for none.
- **Whose reference the result is.** New, unless the pragma says
  `borrowed` (`PyList_GetItemRef` is new; `PyTuple_GetItem` borrowed).

**The checker's rewrites,** each (a) `nimc` reads it, or (b) it becomes
declarations in `cy.nim`:

| Rewrite (`check.nim`) | What it does | Choice |
|---|---|---|
| `rewritePyImports` | `import py/math` is `let math = pyImport("math")` | (b): a typed `pyImport` call |
| `renameEdits` | a module-level name that clashes gets a suffix | (b): keeps working; `nimc` maps names back by the symbol |
| `fstringEdits` | names in an f-string are named first, for `codeReordering` | (a): `nimc` reads the f-string's typed parts |
| `genericDotEdits` | `x.name(args)` in a generic proc is `pyDotOf(x, name, args)` | (a), as a dynamic method call |
| `scopeEdits` | `pyAssignOne` declares a name Python's scope keeps | (a): an assignment to the proc's local |
| `callbackEdits` | a proc passed as a value gets `{.cdecl.}` | (b): what C sees already |
| `kwargsEdits` | a call with `**kwargs` names is `pyKwCall([...], call)` | (a): keyword arguments of a vectorcall |
| `sharedMembers` | a member two classes share is a proc of `PyDyn` | (a): a dynamic attribute or method call |
| `unpackEdits` | an object unpacked is `pyUnpack[S](x)`, a tuple | (a): Python's unpacking |
| `classesAsValues` | `PyDyn` converters to each class; `CPyClass` for a class as a value | (b) for the converters (a type check); (a) for `CPyClass` |
| `layOut` | one file per cycle, types first, forward declarations | (b): it orders, `nimc` needn't know |
| templates `.`, `.=`, `.()`, `()` of `PyObject` | dynamic attributes and calls | (a), once they keep their arguments (above) |

## Open questions

- **Compiler as a library.** Nim 2.4 only (decided): NimToCy requires it,
  and `config.nims` takes the compiler sources of the running `nim`'s
  version. The spike builds against it.
- **Compile time.** One module graph per run (see the findings); caching
  the bindings' typed modules is the open part.
- **Nim's own transforms.** Should `nimc` use Nim's lambda lifting and
  closure-iterator passes? They assume Nim's runtime, so the plan above
  writes its own, reusing the current generator code.
- **`--check`.** Once `nimc` runs `sem` itself, `--check` is the same
  front end without a back end. Should the two share one implementation?
