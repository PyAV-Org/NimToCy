## An object's `case` (Nim's object variants), of a class and of an object
## that is a value: each branch's fields have their own place, and one of
## a branch the object is not of is as it began.
type
  Kind = enum kInt, kStr, kList, kPair, kNone
  Node = ref object
    line: int
    case kind: Kind
    of kInt: intVal: int
    of kStr: strVal: string
    of kList: sons: seq[Node]
    of kPair:
      left, right: Node
    else: discard
  Shape = object
    name: string
    case round: bool
    of true: radius: float
    of false:
      w, h: float
      tags: seq[string]

proc newInt(v, line: int): Node = Node(kind: kInt, intVal: v, line: line)
proc newStr(s: string): Node = Node(kind: kStr, strVal: s)
proc newList(xs: varargs[Node]): Node =
  result = Node(kind: kList)
  for x in xs: result.sons.add x

proc total(n: Node): int =
  case n.kind
  of kInt: n.intVal
  of kStr: n.strVal.len
  of kList:
    var t = 0
    for s in n.sons: t += total(s)
    t
  of kPair: total(n.left) * total(n.right)
  of kNone: 0

proc text(n: Node): string =
  case n.kind
  of kInt: $n.intVal
  of kStr: "\"" & n.strVal & "\""
  of kList:
    var parts: seq[string]
    for s in n.sons: parts.add text(s)
    var r = "["
    for i, p in parts:
      if i > 0: r.add ", "
      r.add p
    r & "]"
  of kPair: "(" & text(n.left) & " . " & text(n.right) & ")"
  of kNone: "none"

proc tree(k: int): Node =
  result = newList(newInt(k, 1), newStr("abc"), Node(kind: kNone))
  result.sons.add Node(kind: kPair, left: newInt(2, 2), right: newList(newInt(3, 3), newStr("xy")))
  result.sons[0].intVal += 10
  result.sons[1].strVal.add "!"

proc treeTotal*(k: int): int {.def.} = total(tree(k))
proc treeText*(k: int): string {.def.} = text(tree(k))
proc treeLines*(k: int): int {.def.} =
  let t = tree(k)
  t.sons[0].line * 10 + t.sons[3].left.line + ord(t.kind) * 100

proc area(s: Shape): float =
  if s.round: 3.0 * s.radius * s.radius
  else: s.w * s.h

proc shapes*(k: int): string {.def.} =
  var all = @[Shape(name: "c", round: true, radius: float(k)),
              Shape(name: "r", round: false, w: 2.0, h: float(k), tags: @["a", "b"])]
  var copy = all[1]
  copy.tags.add "c"
  copy.name.add "2"
  all.add copy
  var s = ""
  for sh in all:
    s.add sh.name & ":" & $int(area(sh)) & ":" & $(if sh.round: 0 else: sh.tags.len) & ";"
  s

proc kinds*(): string {.def.} =
  var s = ""
  for n in [newInt(1, 0), newStr("s"), newList(), Node(kind: kNone)]:
    s.add $n.kind & " "
  s
