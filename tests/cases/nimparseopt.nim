## `std/parseopt`, compiled from its Nim: a command line's options and
## arguments, read as native Nim reads them (see nimparseopt_check.py).
import std/parseopt

proc parsed*(args: seq[string]): seq[string] {.def.} =
  ## each option and argument, by `next`
  var p = initOptParser(args, shortNoVal = {'v'}, longNoVal = @["verbose"])
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdShortOption, cmdLongOption:
      if p.val == "": result.add "opt:" & p.key
      else: result.add "opt:" & p.key & "=" & p.val
    of cmdArgument: result.add "arg:" & p.key

proc viaIter*(args: seq[string]): seq[string] {.def.} =
  ## by the `getopt` iterator of a parser, and what is left of it
  var p = initOptParser(args)
  for kind, key, val in p.getopt():
    result.add $kind & ":" & key & ":" & val
  result.add $p.remainingArgs.len

proc rest*(args: seq[string]; stopAt: int): seq[string] {.def.} =
  ## the arguments left after `stopAt` of them are read
  var p = initOptParser(args)
  for i in 0 ..< stopAt: p.next()
  p.remainingArgs

proc ofLine*(line: string): seq[string] {.def.} =
  ## a command line as one string, which `parseCmdLine` splits (of no
  ## quotes: each system has its own)
  var p = initOptParser(line)
  for kind, key, val in p.getopt():
    result.add $kind & ":" & key & ":" & val
