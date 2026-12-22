## `&"..."` and `fmt"..."` with no import of `std/strformat`: what each
## gives is what native Nim's gives (see nimstrformat_check.py).

type
  Shade = enum light, dark
  Pt = object
    x, y: int

proc basics*(x: int, s: string, y: float): seq[string] {.def.} =
  result.add &"{x} and {s} {y}"
  result.add fmt"{x} and {s} {y}"
  result.add &"[{x:>6}] [{x:<6}] [{x:^6}] [{s:>5}] [{s:<5}] [{s:^6}]"
  result.add &"[{x:*>6}] [{s:-^8}] [{x:06}] [{x:+}] [{x: }] [{-x:+05}]"
  result.add &"{x:x} {x:X} {x:b} {x:o} {x:#x} {x:#b} {x:08b} {x:d}"
  result.add &"{y:.2f} {y:8.3f} {y:e} {y:.1e} {y:g} {y:<8.2f}| {y:+.1f} {y:010.3f}"
  result.add &"{y} {1.0} {1e20} {0.1 + 0.2}"
  result.add &"{x + 1} {s.len} {s & s} {x * 2 + 1:>5} {(x, s)} {@[x, 1]}"
  result.add &"{x=} {s=} {x + 1 = }"
  result.add &"{{lit}} {x} }}{{"
  result.add &"{s:.1} {s:5.1}| {s:s}"
  result.add &"{'a'} {true} {x > 3} {s[0]}"
  result.add &"""{x} "q" {s}"""
  block:
    let r: string = &"{x}"
    result.add r & r
  result.add "a" & &"{x}" & "b" & fmt"{s}"
  # (Nim's own values, of no format: Nim's `$` of each)
  let p = Pt(x: 1, y: 2)
  result.add &"{dark} {p} {[1, 2]} {{'a', 'b'}} {(a: x, b: s)} {@[s, s]} {x == 42}"

proc plain(x: int, s: string): string =
  # (in a proc that is no `def`: a Nim string, as `std/strformat` gives)
  &"{s}:{x:03}:{x=}"

proc viaPlain*(x: int, s: string): string {.def.} = plain(x, s)
