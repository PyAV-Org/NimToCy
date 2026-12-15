# Nim to C: design

Status: proposal, 2026-12-15. Nothing here is built yet.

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
   proc add*(a: PyList; x: PyObject) {.c: "PyList_Append(#1, #2)", raises: [Exception].}
   proc len*(a: PyList): int {.c: "PyList_Size(#1)".}
   ```

   `cy.nim` then becomes the one description of the Python API, for the
   checker and for the backend alike. What doesn't fit a pattern (a fast
   path, `str()` of a C integer) names a `runtime.h` function.

3. **Back end: `nimc`.** It walks the typed tree and emits C through the
   existing `Gen` helpers. The `Ty` model (`model.nim`) is built from
   `PType`, not parsed from `.pxd` text. `pyparse`, `pxdparse` and `pyast`
   aren't used.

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
| generics, templates | instantiated by `sem`: one C function per instance |

## Semantics that change

Each of these is a decision for you.

1. **Procs on a class dispatch statically.** A Nim caller of `p.norm()`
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

0. **Spike: sem in process.** Run the compiler's semantic pass from
   NimToCy on `tests/cases/cints.nim` plus `cy.nim`, and print the typed
   tree. Measure the time it adds. List the checker's rewrites and decide
   (a) or (b) for each. Prototype the `{.c: ...}` pragma on ten `cy.nim`
   procs.
1. **C-only code.** Module init, procs on C scalars, pointers, arrays,
   structs and enums, and `importc`. Target: `cints`, `carrays`.
2. **Python objects.** `PyObject`, `PyList`, `PyDict`, `PyStr`, and `def`
   procs with their wrappers. Also exceptions, `{.raises.}`, `try`, `with`,
   f-strings.
3. **Classes.** Layout, fields, static-dispatch procs, methods
   (vtable/override), properties, special methods, GC, `=destroy`.
   Immutable types.
4. **Iterators and closures.** Generators; closures over locals; lambdas.
5. **Modules.** Imports between modules: C functions and types, imported
   at module start as today. PyAV builds.
6. **Switch.** PyAV's 3.15 abi3t wheel uses `nimc`. The current C backend
   (`--c`) is retired once `nimc` covers what it does.

## Open questions

- **Compiler as a library.** Which Nim versions do we support (2.2,
  2.4)? The compiler API isn't stable between them.
- **Compile time.** `sem` over `cy.nim` for each module, or once per run
  with a shared module graph?
- **Nim's own transforms.** Should `nimc` use Nim's lambda lifting and
  closure-iterator passes? They assume Nim's runtime, so the plan above
  writes its own, reusing the current generator code.
- **`--check`.** Once `nimc` runs `sem` itself, `--check` is the same
  front end without a back end. Should the two share one implementation?
