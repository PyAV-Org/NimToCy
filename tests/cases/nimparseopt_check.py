"""`std/parseopt` gives what native Nim 2.4.4 gives: each row is a proc of
nimparseopt.nim, its arguments, and Nim's own result. (No row is of no
arguments at all: Nim then reads the program's own, which a library has
none of.)"""
import nimparseopt as m

ROWS = [
    ["parsed",["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"],["opt:v","opt:out=dir","opt:x=3","arg:file.nim","opt:verbose","arg:last","opt:a=b"]],
    ["viaIter",["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"],["cmdShortOption:v:","cmdLongOption:out:dir","cmdShortOption:x:3","cmdArgument:file.nim:","cmdLongOption:verbose:","cmdArgument:last:","cmdShortOption:a:","cmdShortOption:b:","0"]],
    ["rest",["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"],0,["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"]],
    ["rest",["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"],1,["--out:dir","-x=3","file.nim","--verbose","last","-ab"]],
    ["rest",["-v","--out:dir","-x=3","file.nim","--verbose","last","-ab"],2,["-x=3","file.nim","--verbose","last","-ab"]],
    ["parsed",["--","-x","a b"],["opt:=-x","arg:a b"]],
    ["viaIter",["--","-x","a b"],["cmdLongOption::","cmdShortOption:x:","cmdArgument:a b:","0"]],
    ["rest",["--","-x","a b"],0,["--","-x","a b"]],
    ["rest",["--","-x","a b"],1,["-x","a b"]],
    ["rest",["--","-x","a b"],2,["a b"]],
    ["parsed",["-abc","--k=","x:y"],["opt:a=bc","opt:k=x:y"]],
    ["viaIter",["-abc","--k=","x:y"],["cmdShortOption:a:","cmdShortOption:b:","cmdShortOption:c:","cmdLongOption:k:x:y","0"]],
    ["rest",["-abc","--k=","x:y"],0,["-abc","--k=","x:y"]],
    ["rest",["-abc","--k=","x:y"],1,["-abc","--k=","x:y"]],
    ["rest",["-abc","--k=","x:y"],2,["-abc","--k=","x:y"]],
    ["ofLine","-a --b:c d",["cmdShortOption:a:","cmdLongOption:b:c","cmdArgument:d:"]],
    ["ofLine","  x  -y=z ",["cmdArgument:x:","cmdShortOption:y:z"]],
    ["ofLine","--q a:b c",["cmdLongOption:q:","cmdArgument:a:b:","cmdArgument:c:"]],
]

for name, *args, want in ROWS:
    got = getattr(m, name)(*args)
    assert got == want, (name, args, got, want)
print("ok")
