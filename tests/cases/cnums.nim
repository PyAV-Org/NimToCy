# C's declarations, for a module that imports them under a name.
{.push header: "stdint.h", importc, nogil.}
type int_fast16_t* = cint
{.pop.}

{.push header: "stdio.h", importc, nogil.}
proc putchar*(c: cint): cint
{.pop.}
