# nimext links in the compiler's semantic pass, which wants this defined
switch("define", "nimcore")
# nimext runs on one thread: with threads, each allocation looks up its
# thread's allocator (slow on macOS). refc, which Nim tests its compiler
# with too, runs its semantic pass faster than orc.
switch("threads", "off")
switch("mm", "refc")
# Nim's VM is one huge proc, which clang takes over a minute to optimize
# when it inlines into it what was not marked `inline`; nimext's own two
# largest modules take half again as long with that. nimext runs as fast without
# it. (MSVC has no such flag.)
when not defined(windows):
  for module in ["vm", "emit", "check"]:
    put module & ".always", "-fno-inline-functions"
# Nim's JavaScript backend and its documentation generator: not linked in
switch("define", "leanCompiler")
# An unoptimized nimext writes the same C about nine times slower
switch("define", "release")
