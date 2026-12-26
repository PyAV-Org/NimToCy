"""`quit` ends the process: each row is run in a Python of its own, which
must end with the code, having written what Python and Nim wrote."""
import os
import subprocess
import sys

import quits as m

HEAD = (
    "import atexit, sys, quits as m\n"
    "atexit.register(lambda: print('atexit ran'))\n"
    "sys.stdout.write('unflushed ')\n"
)
ROWS = [
    ("m.leave(3)", 3, "unflushed before\natexit ran\n", ""),
    ("m.leaveSaying('bye', 0)", 1, "unflushed atexit ran\n", "bye\n"),
    ("m.leaveSaying('oops', 7)", 7, "unflushed atexit ran\n", "oops\n"),
    ("m.leaveQuietly()", 0, "unflushed atexit ran\n", ""),
    ("print(m.maybe(1)); m.maybe(-1)", 4, "unflushed 2\natexit ran\n", "negative\n"),
    # (`addExitProc`'s, before the one registered first)
    ("m.atExit(5); m.leave(2)", 2,
     "unflushed before\nclosure 5 6\nnoconv 6\natexit ran\n", ""),
]
env = dict(os.environ, PYTHONPATH=os.path.dirname(os.path.abspath(m.__file__)))
for code, status, out, err in ROWS:
    done = subprocess.run(
        [sys.executable, "-c", HEAD + code + "\nprint('not reached')\n"],
        capture_output=True, text=True, env=env,
    )
    got = (done.returncode, done.stdout, done.stderr)
    assert got == (status, out, err), (code, got)
assert m.maybe(1) == 2
print("ok")
