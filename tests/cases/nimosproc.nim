## `std/osproc`, with the `std/streams` and `std/strtabs` it works with,
## compiled from their Nim for each system: processes started, fed, read
## and ended as native Nim does it (see nimosproc_check.py). The program
## run is Python itself, `s` (a path of no spaces: a command line is the
## shell's to read).

import std/[osproc, os, strutils, streams, strtabs, algorithm]

proc run*(x: int, s: string): seq[string] {.def.} =
  block:
    let row = $execCmd(s & " -c \"import sys; sys.exit(5)\"") & " " & $execCmd(s & " -c \"pass\"")
    result.add row
  block:
    let row = (let (o, c) = execCmdEx(s & " -c \"print('out'); import sys; print('err', file=sys.stderr); sys.exit(2)\""); o.replace("\r\n", "\n") & $c)
    result.add row
  block:
    let row = (let (o, c) = execCmdEx(s & " -c \"print('out'); import sys; print('err', file=sys.stderr)\"", options = {poUsePath}); o.strip & "|" & $c)
    result.add row
  block:
    let row = (let (o, c) = execCmdEx(s & " -c \"import sys; print(sys.stdin.read().upper())\"", input = "fed in"); o.strip & "|" & $c)
    result.add row
  block:
    let row = (var env = newStringTable(); for k, v in envPairs(): env[k] = v; env["NTC_PROBE"] = "yes"; let (o, c) = execCmdEx(s & " -c \"import os; print(os.environ['NTC_PROBE'])\"", env = env); o.strip & "|" & $c)
    result.add row
  block:
    let row = (let (o, c) = execCmdEx(s & " -c \"import os; print(os.path.basename(os.getcwd()))\"", workingDir = getTempDir()); $(o.strip == lastPathPart(getTempDir().strip(leading = false, chars = {DirSep}))) & "|" & $c)
    result.add row
  block:
    let row = execProcess(s, args = ["-c", "import sys; print(sys.argv[1:])", "a b", "c"], options = {poStdErrToStdOut}).strip
    result.add row
  block:
    let row = execProcess(s & " -c \"print(6 * 7)\"").strip
    result.add row
  block:
    let row = execProcess(s, args = ["-c", "import sys; print('e', file=sys.stderr); print('o')"], options = {}).strip & "|" & execProcess(s, args = ["-c", "import sys; print('e', file=sys.stderr)"], options = {poStdErrToStdOut}).strip
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "print('x' * 3)"]); let o = p.outputStream.readAll; let c = p.waitForExit; let again = p.peekExitCode; p.close; o.strip & " " & $c & " " & $again)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "print('a'); print('b'); print('c')"]); var got: seq[string]; for l in p.lines: got.add l; let c = p.waitForExit; p.close; $got & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "print('a'); print('b'); import sys; sys.exit(4)"]); let (ls, c) = p.readLines; p.close; $ls & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import sys; print(sys.stdin.readline().strip()[::-1])"]); p.inputStream.write("abc\n"); p.inputStream.flush; let o = p.outputStream.readLine; let c = p.waitForExit; p.close; o & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import sys; print('E', file=sys.stderr); print('O')"], options = {}); let o = p.outputStream.readAll.strip; let e = p.errorStream.readAll.strip; let c = p.waitForExit; p.close; o & e & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import sys; print('E', file=sys.stderr)"], options = {poStdErrToStdOut}); let o = p.outputStream.readAll.strip; let c = p.waitForExit; p.close; o & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import sys; sys.stdin.read()"]); let r1 = p.running; let pk = p.peekExitCode; p.inputStream.close; let c = p.waitForExit; let r2 = p.running; let id = p.processID > 0; p.close; $r1 & $pk & $c & $r2 & $id)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import time; time.sleep(30)"]); p.kill; let c = p.waitForExit; p.close; $(c != -1))
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import time; time.sleep(30)"]); p.terminate; let c = p.waitForExit; p.close; $(c != -1))
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "import time; time.sleep(30)"]); let c = p.waitForExit(100); p.close; $(c != -1))
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "print('q')"]); let c = p.waitForExit; let h = p.hasData; let o = p.outputStream.readAll.strip; p.close; $h & o & $c)
    result.add row
  block:
    let row = (let p = startProcess(s & " -c \"print(1 + 1)\"", options = {poEvalCommand}); let o = p.outputStream.readAll.strip; let c = p.waitForExit; p.close; o & $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "pass"], options = {poParentStreams}); let c = p.waitForExit; p.close; $c)
    result.add row
  block:
    let row = (let p = startProcess(s, args = ["-c", "pass"]); let ok = int(p.inputHandle) != int(p.outputHandle); let c = p.waitForExit; p.close; $ok & $c)
    result.add row
  block:
    let row = (try: (let p = startProcess(s & "-none", args = ["x"]); p.close; "started") except OSError: "oserror")
    result.add row
  block:
    let row = $execProcesses([s & " -c \"import sys; sys.exit(1)\"", s & " -c \"pass\"", s & " -c \"import sys; sys.exit(3)\""], options = {}, n = 2)
    result.add row
  block:
    let row = $(countProcessors() > 0)
    result.add row
  block:
    let row = (var st = newStringStream("line one\nline two\n\nlast"); var got: seq[string]; var l = ""; while st.readLine(l): got.add l; $got & $st.atEnd & $st.getPosition)
    result.add row
  block:
    let row = (var st = newStringStream(); st.write("abc"); st.write(42); st.writeLine("x", "y"); st.write('z'); st.setPosition(0); let all = st.readAll; st.setPosition(1); all.len.`$` & st.readStr(2) & st.peekStr(1) & $st.readChar & $st.peekChar & $st.atEnd)
    result.add row
  block:
    let row = (var st = newStringStream(); st.write(int32(x)); st.write(1.5); st.write(uint8(7)); st.setPosition(0); $st.readInt32 & " " & $st.readFloat64 & " " & $st.readUint8 & " " & $st.atEnd & " " & $st.data.len)
    result.add row
  block:
    let row = (var got: seq[string]; for l in newStringStream("a\r\nb\nc").lines: got.add l; $got)
    result.add row
  block:
    let row = (let path = getTempDir() / "ntc_probe_stream.txt"; var f = newFileStream(path, fmWrite); f.writeLine("first"); f.write("second"); f.close; var r = openFileStream(path); let a = r.readLine; let b = r.readAll; let e = r.atEnd; r.close; removeFile(path); a & "|" & b & "|" & $e & "|" & $(newFileStream(path / "none", fmRead) == nil))
    result.add row
  block:
    let row = (var t = newStringTable({"B": "2", "a": "1"}); t["c"] = "3"; let h = t.hasKey("a"); t.del("B"); var ks: seq[string]; for k, v in t: ks.add k & "=" & v; ks.sort(); $ks & $t.len & $h & t.getOrDefault("zz", "dflt") & $("c" in t) & t["a"])
    result.add row
  block:
    let row = (var t = newStringTable(modeCaseInsensitive); t["Key"] = "v"; var u = newStringTable("a", "1", "b", "2", modeStyleInsensitive); t["KEY"] & $t.len & u["A"] & $u.len & "$a-${b}-$$" % u)
    result.add row
