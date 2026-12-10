## A codec context wrapping FFmpeg, written as valid Nim.

from libav as lib import AVCodecContext, AVCodecParserContext, AVCodec,
  AVMEDIA_TYPE_VIDEO

type
  HWAccel* = ref object
    deviceType* {.public.}: cint

  CodecContext* = ref object of RootObj
    `ptr`: ptr AVCodecContext
    parser: ptr AVCodecParserContext
    options* {.public.}: PyDict
    sharedOptions {.exportc: "_shared_options".}: PyObject

  VideoCodecContext* = ref object of CodecContext

method init(self: CodecContext; ctx: ptr AVCodecContext;
            codec: ptr Const[AVCodec]) {.base, exportc: "_init".} =
  self.ptr = ctx
  self.options = PyDict()

proc wrapCodecContext*(c_ctx: ptr AVCodecContext; c_codec: ptr Const[AVCodec];
                       hwaccel: HWAccel): CodecContext =
  ## Build an av.CodecContext for an existing AVCodecContext.
  var pyCtx: CodecContext
  if c_ctx.codec_type == AVMEDIA_TYPE_VIDEO:
    pyCtx = VideoCodecContext()
  else:
    pyCtx = CodecContext()

  py_ctx.init(c_ctx, c_codec)
  return pyCtx
