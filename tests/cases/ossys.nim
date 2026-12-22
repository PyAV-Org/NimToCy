## `std/os`, its system calls: files, directories, the environment and
## the current directory, Nim's own procs compiled from their Nim for each
## system. An error of the system is Python's `OSError` (see
## ossys_check.py).
import std/os

proc cwd*(): string {.def.} = getCurrentDir()
proc chdir*(p: string) {.def.} = setCurrentDir(p)
proc exists*(p: string): PyTuple {.def.} = (fileExists(p), dirExists(p), symlinkExists(p))
proc env*(k: string): PyTuple {.def.} = (getEnv(k), getEnv(k, "none"), existsEnv(k))
proc setEnv*(k, v: string) {.def.} = putEnv(k, v)
proc unsetEnv*(k: string) {.def.} = delEnv(k)
proc envNames*(): PyList {.def.} =
  result = PyList()
  for k, v in envPairs(): result.add k
proc dirs*(): PyTuple {.def.} = (getHomeDir(), getTempDir(), getConfigDir())
proc absolute*(p: string): PyTuple {.def.} = (absolutePath(p), absolutePath(p, "/base"), expandTilde(p))
proc relative*(p, base: string): PyTuple {.def.} = (relativePath(p, base), isRelativeTo(p, base))
proc expanded*(p: string): string {.def.} = expandFilename(p)
proc size*(p: string): int {.def.} = int(getFileSize(p))
proc mkdir*(p: string) {.def.} = createDir(p)
proc mkdirOnce*(p: string): bool {.def.} = existsOrCreateDir(p)
proc rmdir*(p: string) {.def.} = removeDir(p)
proc rm*(p: string) {.def.} = removeFile(p)
proc tryRm*(p: string): bool {.def.} = tryRemoveFile(p)
proc cp*(a, b: string) {.def.} = copyFile(a, b)
proc cpPerm*(a, b: string) {.def.} = copyFileWithPermissions(a, b)
proc cpTo*(a, d: string) {.def.} = copyFileToDir(a, d)
proc cpDir*(a, b: string) {.def.} = copyDir(a, b)
proc mv*(a, b: string) {.def.} = moveFile(a, b)
proc mvDir*(a, b: string) {.def.} = moveDir(a, b)
proc same*(a, b: string): bool {.def.} = sameFile(a, b)
proc link*(a, b: string) {.def.} = createSymlink(a, b)
proc hardlink*(a, b: string) {.def.} = createHardlink(a, b)
proc readlink*(a: string): string {.def.} = expandSymlink(a)
proc perms*(a: string): int {.def.} = cast[int](getFilePermissions(a))
proc readOnly*(a: string) {.def.} = setFilePermissions(a, {fpUserRead})
proc writable*(a: string) {.def.} = setFilePermissions(a, {fpUserRead, fpUserWrite})
proc exe*(a: string): string {.def.} = findExe(a)
proc info*(a: string): PyTuple {.def.} =
  let i = getFileInfo(a)
  (ord(i.kind), int(i.size), i.linkCount, cast[int](i.permissions))
proc newer*(a, b: string): bool {.def.} = fileNewer(a, b)
proc hidden*(a: string): bool {.def.} = isHidden(a)
proc listing*(a: string): PyList {.def.} =
  result = PyList()
  for k, p in walkDir(a): result.add (ord(k), p)
proc listingRel*(a: string): PyList {.def.} =
  result = PyList()
  for k, p in walkDir(a, relative = true): result.add (ord(k), p)
proc glob*(a: string): PyList {.def.} =
  result = PyList()
  for p in walkFiles(a): result.add p
proc globDirs*(a: string): PyList {.def.} =
  result = PyList()
  for p in walkDirs(a): result.add p
proc globAll*(a: string): PyList {.def.} =
  result = PyList()
  for p in walkPattern(a): result.add p
proc tree*(a: string): PyList {.def.} =
  result = PyList()
  for p in walkDirRec(a): result.add p
proc treeDirs*(a: string): PyList {.def.} =
  result = PyList()
  for p in walkDirRec(a, yieldFilter = {pcDir}, relative = true): result.add p
proc firstOf*(a: string): string {.def.} =
  for k, p in walkDir(a):
    return p
  ""
proc pid*(): int {.def.} = getCurrentProcessId()
proc nap*(ms: int) {.def.} = sleep(ms)
proc quoted*(a: string): string {.def.} = quoteShell(a)
proc shell*(a: string): int {.def.} = execShellCmd(a)
proc fails*(code: int; info: string) {.def.} = raiseOSError(OSErrorCode(code), info)
proc caught*(p: string): int {.def.} =
  try:
    discard getFileSize(p)
    result = 0
  except OSError:
    result = 1

# The program's file and its command line (Nim's of a dynamic library: on
# Posix it has none), names and shell quoting, a file's times, and what
# else `std/os` has of a file.
import std/times

proc appFile*(): string {.def.} = getAppFilename()
proc appDir*(): string {.def.} = getAppDir()
proc paramTotal*(): int {.def.} = paramCount()
proc paramAt*(i: int): string {.def.} = paramStr(i)
proc paramList*(): seq[string] {.def.} = commandLineParams()
proc parsedCmd*(c: string): seq[string] {.def.} = parseCmdLine(c)
proc validName*(p: string): bool {.def.} = isValidFilename(p)
proc quotedArg*(p: string): seq[string] {.def.} =
  @[quoteShellPosix(p), quoteShellWindows(p), quoteShellCommand(@[p, "x"])]

proc stamps*(p: string): seq[float] {.def.} =
  @[getLastModificationTime(p).toUnixFloat, getLastAccessTime(p).toUnixFloat,
    getCreationTime(p).toUnixFloat]
proc stamp*(p: string; t: float) {.def.} = setLastModificationTime(p, fromUnixFloat(t))
proc admin*(): bool {.def.} = isAdmin()
proc execBit*(p: string; on: bool): bool {.def.} =
  if on: inclFilePermissions(p, {fpUserExec})
  else: exclFilePermissions(p, {fpUserExec})
  fpUserExec in getFilePermissions(p)
proc sameContent*(a, b: string): bool {.def.} = sameFileContent(a, b)
proc appDirs*(): seq[string] {.def.} = @[getCacheDir(), getDataDir(), getCacheDir("app")]
proc lastError*(): string {.def.} = osErrorMsg(OSErrorCode(2))
proc fileInfo*(p: string): seq[string] {.def.} =
  let i = getFileInfo(p)
  @[$i.kind, $i.size, $(i.linkCount >= 1), $(fpUserRead in i.permissions),
    $i.lastWriteTime.toUnix, $(i.blockSize > 0)]
proc copiedTree*(a, b: string) {.def.} = copyDirWithPermissions(a, b)
