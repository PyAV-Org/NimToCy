## Compares `pyparse.parsePython`'s dump of every `.py` file in the test and
## PyAV corpora (plus a set of inline edge cases) against Python's own `ast`,
## dumped the same way by `pydump.py`. Run with:
##   nim r --hints:off tests/cgen/tparse.nim
import std/[os, osproc, strutils, strformat]
import "../../src/nimtocy/cgen/pyparse"

const python = "/opt/homebrew/bin/python3.15"
const pydump = currentSourcePath.parentDir / "pydump.py"
const pyavDir = "/Users/wyatt/projects/PyAV/generated"

var failures = 0
var total = 0

proc shortDiff(a, b: string): string =
  let la = a.splitLines
  let lb = b.splitLines
  for i in 0 ..< max(la.len, lb.len):
    let x = if i < la.len: la[i] else: "<missing>"
    let y = if i < lb.len: lb[i] else: "<missing>"
    if x != y:
      return &"  line {i+1}:\n    nim: {x}\n    py:  {y}"
  "  (no line-level diff found; lengths differ: " & $la.len & " vs " & $lb.len & ")"

proc checkFile(path: string) =
  inc total
  let src = readFile(path)
  var nimDump: string
  try:
    nimDump = dump(parsePython(src, path))
  except ParseError as e:
    echo "FAIL (parse error) ", path, ": ", e.msg
    inc failures
    return
  let (pyOut, code) = execCmdEx(python & " " & pydump.quoteShell & " " & path.quoteShell)
  if code != 0:
    echo "FAIL (python error) ", path, ":\n", pyOut
    inc failures
    return
  if nimDump.strip(leading = false) != pyOut.strip(leading = false):
    echo "FAIL (mismatch) ", path
    echo shortDiff(nimDump, pyOut)
    inc failures

proc checkSnippet(name, src: string) =
  let path = getTempDir() / "tparse_" & name & ".py"
  writeFile(path, src)
  checkFile(path)

proc expectReject(name, src: string) =
  inc total
  try:
    discard parsePython(src, "<" & name & ">")
    echo "FAIL (should have been rejected) ", name
    inc failures
  except ParseError:
    discard

for f in walkFiles(currentSourcePath.parentDir / "../expected/*.py"):
  checkFile(f)

if dirExists(pyavDir):
  for f in walkDirRec(pyavDir):
    if f.endsWith(".py"): checkFile(f)
else:
  echo "(PyAV corpus absent; skipping)"

# ---------------------------------------------------------------------------
# edge cases

checkSnippet("strings", """
a = r"raw\nstring"
b = b"bytes\x00\xff"
c = rb"rawbytes\n"
d = "adjacent" "strings" f"and {1+1}"
e = f"{a!r}:{b!s:>10}" f"tail"
f2 = '''triple
quoted'''
g = "\x41\u0042\U00000043"
h = "\101\102"
i = f"{{literal braces}} {1}"
j = "a" "b" "c"
""")

checkSnippet("lambdas", """
f = lambda x, y=1, *a, z, **kw: x + y
g = lambda: 0
h = sorted(items, key=lambda x: (x.a, -x.b))
""")

checkSnippet("comprehensions", """
a = [x for x in range(10) if x % 2 == 0 if x > 2]
b = {x: y for x in range(3) for y in range(3) if x != y}
c = {x for x in range(5)}
d = (x * 2 for x in range(5))
e = [x for row in matrix for x in row]
""")

checkSnippet("starargs", """
def f(*args, **kwargs):
    return args, kwargs

print(*a, sep="")
d = {**a, "x": 1, **b}
t = (*a, *b, 1)
l = [*a, 1, *b]
f(1, 2, *a, x=1, **kw)
""")

checkSnippet("walrus", """
if (n := len(a)) > 10:
    pass
while (chunk := read()):
    process(chunk)
y = [y := f(x), y**2, y**3]
""")

checkSnippet("compare_chain", """
a = 1 < 2 < 3
b = not a in c
c2 = a is not None
d = a not in b
e = -x ** 2
g2 = a.b(c)[d]
h2 = x[1:2, ::3]
i2 = (a if b else c)
""")

checkSnippet("decorators", """
@foo
@bar.baz(1, 2)
def f():
    pass

@property
def g(self):
    return self._g
""")

checkSnippet("try_finally", """
try:
    risky()
except (ValueError, TypeError) as e:
    handle(e)
except Exception:
    raise
else:
    ok()
finally:
    cleanup()

try:
    x()
finally:
    y()
""")

checkSnippet("with_items", """
with open("a") as f, open("b") as g:
    pass

with lock:
    pass
""")

checkSnippet("semicolons", """
a = 1; b = 2; c = a + b
if True: x = 1; y = 2
""")

checkSnippet("backslash", """
x = 1 + \
    2 + \
    3
""")

checkSnippet("bigints", """
a = 123456789012345678901234567890
b = 0xFF_FF_FF_FF_FF_FF_FF_FF
c = 0o17
d = 0b1010_1010
e = 1_000_000
f2 = .5
g2 = 5.
h2 = 1e10
i2 = 1_0.5e-1_0
""")

checkSnippet("assign_forms", """
a = b = c = 1
x, (y, z) = 1, (2, 3)
[p, q] = [1, 2]
n = 0
n += 1
n -= 1
n *= 2
n //= 2
n **= 2
n >>= 1
n <<= 1
n &= 1
n |= 1
n ^= 1
def gen():
    x = yield 1
    y = yield from other()
    return x, y

del a, b, (c)
m: int
k: int = 5
""")

checkSnippet("misc", """
class Foo(Base, metaclass=Meta):
    x: int
    y: int = 0

    def __init__(self):
        global g
        nonlocal_test = 1
        del self.x
        assert self.y == 0, "bad"
        yield 1
        yield from gen()
        return

def outer():
    def inner():
        nonlocal z
        z = 1
    z = 0
    inner()
    return z
""")

checkSnippet("slices", """
a = x[:]
b = x[1:]
c = x[:1]
d = x[::2]
e = x[1:2:3]
f2 = x[..., 1]
g2 = x[a, b]
""")

checkSnippet("nested_fstrings", """
width = 10
x = 1
s = f"{x:{width}d}"
t = f"{x:{width}.{2}f}"
""")

# ---------------------------------------------------------------------------
# rejected syntax

expectReject("async_def", "async def f():\n    pass\n")
expectReject("await_expr", "def f():\n    return await g()\n")
expectReject("match_stmt", "match x:\n    case 1:\n        pass\n")
expectReject("except_star", """
try:
    pass
except* ValueError:
    pass
""")
expectReject("debug_fstring", "x = f\"{a=}\"\n")
expectReject("imaginary", "x = 1j\n")

echo &"tparse: {total - failures}/{total} passed"
if failures > 0: quit(1)
