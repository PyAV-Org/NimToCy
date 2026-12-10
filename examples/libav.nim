## A slice of the libav C API, declared in Nim. Translates to `libav.pxd`
## (`cdef extern from` blocks); the Nim checker reads the same file when
## checking modules that `from libav as lib import ...`.
##
## Bindings use ordinary Nim FFI style: `importc` + `header` (here via
## `push`), `importc: "struct X"` for C structs, `incompleteStruct` for
## opaque ones, `nogil` on functions that may run without the GIL.

{.push header: "libavutil/avutil.h", importc.}

type
  AVMediaType* {.importc: "enum AVMediaType", size: sizeof(cint).} = enum
    AVMEDIA_TYPE_UNKNOWN = -1
    AVMEDIA_TYPE_VIDEO
    AVMEDIA_TYPE_AUDIO

  AVClass* {.importc: "struct AVClass", incompleteStruct.} = object

{.pop.}

{.push header: "libavcodec/avcodec.h", importc.}

type
  AVCodec* {.importc: "struct AVCodec".} = object
    name*: ptr Const[cchar]
    `type`*: AVMediaType

  AVCodecContext* {.importc: "struct AVCodecContext".} = object
    codec_type*: AVMediaType
    codec*: ptr Const[AVCodec]

  AVCodecParserContext* {.importc: "struct AVCodecParserContext",
                          incompleteStruct.} = object

proc avcodec_version*(): cuint {.nogil.}
proc avcodec_alloc_context3*(codec: ptr Const[AVCodec]): ptr AVCodecContext {.nogil.}
proc avcodec_free_context*(ctx: ptr ptr AVCodecContext) {.nogil.}

{.pop.}

{.push header: "libavfilter/avfilter.h", importc, nogil.}

proc avfilter_version*(): cuint
proc avfilter_configuration*(): ptr Const[cchar]
proc avfilter_license*(): ptr Const[cchar]

{.pop.}

{.push header: "libavfilter/avfilter.h", importc.}

type
  AVFilterPad* {.importc: "struct AVFilterPad", incompleteStruct.} = object

  AVFilter* {.importc: "struct AVFilter".} = object
    name*: ptr Const[cchar]
    description*: ptr Const[cchar]
    inputs*: ptr Const[AVFilterPad]
    outputs*: ptr Const[AVFilterPad]
    priv_class*: ptr Const[AVClass]
    flags*: cint

{.pop.}

{.push header: "libavfilter/avfilter.h", importc, nogil.}

proc avfilter_pad_get_name*(pads: ptr Const[AVFilterPad]; index: cint): ptr Const[cchar]
proc avfilter_pad_get_type*(pads: ptr Const[AVFilterPad]; index: cint): AVMediaType
proc avfilter_filter_pad_count*(filter: ptr Const[AVFilter]; is_output: cint): cuint

{.pop.}
