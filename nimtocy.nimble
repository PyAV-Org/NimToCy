# Package

version       = "0.1.0"
author        = "nimtocy contributors"
description   = "Translate Nim syntax into Cython (pure-Python mode .py + .pxd)"
license       = "MIT"
srcDir        = "src"
installExt    = @["nim", "h"]
bin           = @["nimtocy", "nimc"]

# Dependencies

# The `nim` package provides the compiler's own parser (`compiler/parser`).
requires "nim >= 2.4.0 & < 2.5.0"

task test, "Run the golden-file tests":
  exec "nim r --hints:off tests/tester.nim"
