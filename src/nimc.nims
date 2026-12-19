# nimc links in the compiler's semantic pass, which wants this defined
switch("define", "nimcore")
# nimc runs on one thread: with threads, each allocation looks up its
# thread's allocator (slow on macOS). refc, which Nim tests its compiler
# with too, runs its semantic pass faster than orc.
switch("threads", "off")
switch("mm", "refc")
