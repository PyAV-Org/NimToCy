## `quit`, which ends the process as Nim's does: Python is ended first (by
## `Py_Exit`), so what it has yet to write is written, and what it runs as
## it exits is run. Each is run in a process of its own: see quits_check.py.

proc leave*(code: int) {.def.} =
  echo "before"
  quit code

proc leaveSaying*(msg: string; code: int) {.def.} =
  if code == 0: quit msg
  quit msg, code

proc leaveQuietly*() {.def.} =
  quit()

proc maybe*(x: int): int {.def.} =
  if x < 0: quit "negative", 4
  x + 1
