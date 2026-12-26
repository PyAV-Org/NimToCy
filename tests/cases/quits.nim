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

# `addExitProc`: what runs as the process ends, the last added first, by
# Python's `atexit` (while Python still runs): a closure, and a C function.
import std/exitprocs

var exitCount = 0

proc exitNoconv() {.noconv.} =
  echo "noconv ", exitCount

proc atExit*(k: int) {.def.} =
  exitCount = k
  addExitProc(exitNoconv)
  let label = "closure " & $k
  addExitProc(proc () =
    exitCount += 1
    echo label, " ", exitCount)
