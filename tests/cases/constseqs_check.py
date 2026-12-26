import constseqs as m

for _ in range(200):
    # a constant's seqs: read, and copied by a variable that grows its own
    assert m.oneSum() == 31
    assert m.pairCount("io") == 2 and m.pairCount("none") == 0
    assert m.pairCount("both") == 3 and m.pairCount("x") == -1
    assert m.pairJoined() == (
        "io:read=read<stdio.h>false:write=write<stdio.h>false;"
        "os:path=os_path*true;"
        "both:read=read<stdio.h>false:write=write<stdio.h>false:path=os_path*true;"
        "none;"), m.pairJoined()
    assert m.rowSum() == 1620 and m.nestedText() == "ab|c|"
    assert m.ruleText() == "xpq123,y4,", m.ruleText()
    assert m.grown() == 3326, m.grown()
    assert m.asTable("both", "path") == "os_path"
    assert m.asTable("io", "write") == "write" and m.asTable("io", "x") == "?"
    # `@` of an array
    assert m.fromConst(1) == "amd64!riscv644amd643amd64", m.fromConst(1)
    assert m.fromConst(0) == "amd64!riscv644one1amd64"
    assert m.fromLocal(4) == "x?y4x#y4", m.fromLocal(4)
    assert m.ofInts() == 3581 and m.ofTuples() == "a!1bb2c3a"
    assert m.ofObjects(2) == 10233 and m.ofSeqs() == 3122
print("ok")
