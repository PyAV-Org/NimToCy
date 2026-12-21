# nimext

nimext turns Nim into Python extension modules. You write a `.nim` file, typed and checked by Nim's own checker, and get a module that Python imports. nimext writes C itself, one self-contained `name.c` per module. It supports Python 3.12 and later. 

**Requirements:** Nim 2.4, with its compiler sources.

```sh
git clone https://github.com/PyAV-Org/nimext.git
cd nimext && nimble build
./nimext examples/codec_context.nim          # writes codec_context.c
./nimext -o:build src/*.nim                  # writes build/*.c
./nimext -o:generated -p:. av include        # whole trees: generated/av/..., generated/include/...
./nimext check -p:examples examples/filters.nim  # the errors alone: writes nothing
nimble test
```

## Example

```nim
# counter.nim
type Counter* = ref object of RootObj
  count: cint                    # a C field: Python can't see it
  name* {.readonly.}: PyStr      # a read-only Python attribute

proc `=init`(self: Counter, name: PyStr) =
  self.name = name

proc bump*(self: Counter, by: cint = 1): cint {.def.} =
  ## Add `by` and return the new count.
  self.count += by
  self.count

proc total*(counters: PyListOf[Counter]): int {.def.} =
  for c in counters:
    result += c.count
```

From python:

```
>>> from counter import Counter, total
>>> a = Counter("a")
>>> a.bump()
1
>>> a.bump(5)
6
>>> total([a, Counter("b")])
6
```

Declarations are enforced:

```
>>> a.name
'a'
>>> a.name = "z"
AttributeError: attribute 'name' of 'counter.Counter' objects is not writable
>>> a.count
AttributeError: 'counter.Counter' object has no attribute 'count'
>>> total([1])
TypeError: Cannot convert int to counter.Counter
```

## Python's GC and Lifetimes

Objects (even Nim Objects) are reference counted and collected by Python's GC. A `ref object` is a Python heap type, and `=destroy` is its destructor. Nim's other hooks (`=copy, =sink, =dup, =wasMoved`) have nothing to hook into and are errors.

When an object in a reference cycle is collected, the GC first sets its Python-object fields to None, then runs =destroy. So nimext checks =destroy, and every proc it passes the object to. A Python field may be read only after testing it for nil. A field `` `=weakref`: PyObject`` makes a class weakly referenceable.

A local marked `{.cursor.}` borrows a Python object without counting a reference unchecked.

## GIL Annotations

These mark where code runs with or without Python's GIL.

| Nim | Meaning |
|-----|---------|
| `proc f() {.nogil.}` | May run without the GIL |
| nogil on C declarations (`{.push header: "...", importc, nogil.}`) | May be called without the GIL |
| ` proc cb() {.withGil.}` | takes the GIL on entry |
| `releaseGil:` block | Releases the GIL for its body |
| `acquireGil:` block, inside a released region | Takes it back |

nimext doesn't model the GIL.

## Targets

One C file can build many outputs, based on what the C build defines

| Target | How to pick it | File suffix |
|--------|----------------|-------------|
| The full API | The default with headers older than 3.15 | e.g. `.cpython-314t-darwin.so` |
| The limited API | e.g. `-DPy_LIMITED_API=0x030C0000` for 3.12 | `.abi3.so` |
| `abi3t`, the free-threaded stable ABI ([PEP 803](https://peps.python.org/pep-0803/)) | the default with 3.15's headers or later | `.abi3t.so` |

