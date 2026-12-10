# Locate the Nim compiler sources so `import compiler/...` works.
#
# The compiler's parser is not part of the stdlib. Some Nim installs (e.g.
# Homebrew) ship `compiler/` without its vendored `dist/` dependencies, so we
# prefer the running compiler's tree only when it is complete, and otherwise
# fall back to the `nim` package installed by nimble (`nimble install nim`).
import std/[os, strutils, algorithm]

proc usable(root: string): bool =
  fileExists(root / "compiler" / "parser.nim") and
    dirExists(root / "dist" / "checksums")

proc compilerRoot(): string =
  let own = getCurrentCompilerExe().parentDir.parentDir
  if usable(own): return own
  var nimbleDir = getEnv("NIMBLE_DIR")
  if nimbleDir.len == 0: nimbleDir = getHomeDir() / ".nimble"
  var found: seq[string]
  for sub in ["pkgs2", "pkgs"]:
    for d in listDirs(nimbleDir / sub):
      if d.extractFilename.startsWith("nim-") and usable(d): found.add d
  found.sort()
  if found.len > 0: return found[^1]
  ""

let root = compilerRoot()
if root.len > 0:
  switch("path", root)
else:
  echo "nimtocy: Nim compiler sources not found; run `nimble install nim`"
