import os

import nimterminal as m

# (each as C's `isatty` of the process's own, whatever runs the check)
assert m.ttyIn() == os.isatty(0), (m.ttyIn(), os.isatty(0))
assert m.ttyOut() == os.isatty(1), (m.ttyOut(), os.isatty(1))
assert m.ttyErr() == os.isatty(2), (m.ttyErr(), os.isatty(2))
print("ok")
