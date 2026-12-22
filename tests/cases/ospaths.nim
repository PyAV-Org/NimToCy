## `std/os`, its paths: Nim's own procs, compiled from their Nim for each
## system. What each gives is what a native Nim program gives there (see
## ospaths_check.py).
import std/os

proc joined*(a, b: string): PyTuple {.def.} = (a / b, joinPath(a, b), joinPath(a, b, "c"), a /../ b)
proc split*(p: string): PyTuple {.def.} =
  let (dir, name, ext) = splitFile(p)
  let (head, tail) = splitPath(p)
  (dir, name, ext, head, tail)
proc parts*(p: string): PyTuple {.def.} =
  (extractFilename(p), lastPathPart(p), parentDir(p), tailDir(p), searchExtPos(p))
proc tests*(p: string): PyTuple {.def.} = (isAbsolute(p), isRootDir(p))
proc exts*(p, e: string): PyTuple {.def.} = (changeFileExt(p, e), addFileExt(p, e))
proc normal*(p: string): PyTuple {.def.} =
  var q = p
  normalizePath(q)
  (normalizedPath(p), q, normalizePathEnd(p), normalizePathEnd(p, true))
proc relative*(p, base: string): PyTuple {.def.} = (cmpPaths(p, base), unixToNativePath(p))
proc parents*(p: string): PyList {.def.} =
  result = PyList()
  for d in parentDirs(p): result.add d
  for d in parentDirs(p, fromRoot = true, inclusive = false): result.add d
proc seps*(): PyTuple {.def.} = ($DirSep, $AltSep, $PathSep, $CurDir, ParDir, ExeExt, DynlibFormat, FileSystemCaseSensitive)
