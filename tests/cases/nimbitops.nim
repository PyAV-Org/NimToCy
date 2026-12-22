## `std/bitops`, compiled from its Nim (in Nim, by no C compiler's
## builtins): what each proc gives is what native Nim gives (see
## nimbitops_check.py).

import std/bitops

proc basics*(x: int, n: int): seq[string] {.def.} =
  result.add $bitand(x, 0xF0) & " " & $bitor(x, 1) & " " & $bitxor(x, 0xFF) & " " & $bitnot(x) & " " & $bitand(x, 0xF0, 0x30) & " " & $bitor(x, 1, 2, 256) & " " & $bitxor(x, 1, 2)
  result.add $countSetBits(x) & " " & $popcount(x) & " " & $parityBits(x) & " " & $countLeadingZeroBits(x) & " " & $countTrailingZeroBits(x) & " " & $firstSetBit(x) & " " & $fastLog2(x)
  result.add $countSetBits(0xF0'u8) & " " & $countLeadingZeroBits(1'u16) & " " & $countTrailingZeroBits(8'u32) & " " & $firstSetBit(0'u64) & " " & $fastLog2(1000'i32) & " " & $popcount(-1'i16) & " " & $parityBits(7'u8)
  result.add $rotateLeftBits(0b1001_0110'u8, 3) & " " & $rotateRightBits(0b1001_0110'u8, 3) & " " & $rotateLeftBits(1'u32, 31) & " " & $rotateRightBits(1'u64, 1) & " " & $rotateLeftBits(0xABCD'u16, n) & " " & $rotateLeftBits(uint(x), n)
  result.add $reverseBits(0b1001_0110'u8) & " " & $reverseBits(1'u16) & " " & $reverseBits(1'u32) & " " & $reverseBits(6'u64)
  block:
    var v = x
    v.setBit(0)
    v.clearBit(2)
    v.flipBit(6)
    result.add $v & " " & $v.testBit(0) & " " & $v.testBit(2)
  block:
    var v = x
    v.setBits(0, 1)
    v.clearBits(4, 5)
    v.flipBits(6, 7, 8)
    result.add $v
  block:
    var v = x
    v.setMask(0b11)
    v.clearMask(0b1100)
    v.flipMask(0b1_0000_0000)
    v.mask(0xFFF)
    result.add $v
  block:
    var v = x
    v.setMask(0 .. 1)
    v.clearMask(2 .. 3)
    v.flipMask(8 .. 9)
    v.mask(0 .. 11)
    result.add $v
  result.add $x.masked(0xF0) & " " & $x.masked(2 .. 5) & " " & $x.setMasked(0b11) & " " & $x.setMasked(0 .. 2) & " " & $x.clearMasked(0xF0) & " " & $x.clearMasked(4 .. 7) & " " & $x.flipMasked(0xFF) & " " & $x.flipMasked(0 .. 3)
  block:
    var v = x
    v.bitslice(2 .. 5)
    result.add $v & " " & $x.bitsliced(2 .. 5) & " " & $x.bitsliced(n .. n + 2) & " " & $toMask[int](2 .. 4) & " " & $toMask[uint8](0 .. 7)
  block:
    var v = 0b1010'u8
    v.setBit(7)
    v.clearMask(0b10'u8)
    v.flipBits(0, 1)
    result.add $v & " " & $v.testBit(7) & " " & $v.masked(0xF0'u8) & " " & $bitnot(v) & " " & $v.bitsliced(4 .. 7)
  result.add $countSetBits(-x) & " " & $bitnot(-x) & " " & $countLeadingZeroBits(-1) & " " & $bitand(-x, 0xFFFF) & " " & $firstSetBit(-x) & " " & $parityBits(-x)
  result.add $(x shl n) & " " & $(x shr n) & " " & $(x and 0x0F) & " " & $(x or 1) & " " & $(x xor 0xFF) & " " & $(not x) & " " & $ashr(-x, n) & " " & $(uint8(x) shl 4)

proc zeros*(): seq[int] {.def.} =
  # (of zero: 0, as Nim's documentation has it)
  @[countLeadingZeroBits(0), countTrailingZeroBits(0), firstSetBit(0), fastLog2(0),
    firstSetBit(0'u8), countTrailingZeroBits(0'u16), countSetBits(0)]
