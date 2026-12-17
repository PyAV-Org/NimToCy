# A field that only a subclass has is found on a base-class instance only
# where Python can see it: a `{.readonly.}` or `{.public.}` field, or a
# method. A plain C field is not on the object for Python, so reading it
# through the base class is Nim's error, not an AttributeError at run time.
type
  Frame* = ref object of RootObj
    raw*: cint
  VideoFrame* {.final.} = ref object of Frame
    itsDeviceId*: cint
    shown* {.readonly.}: cint

proc deviceOf*(f: Frame): cint {.def.} =
  f.itsDeviceId

proc shownOf*(f: Frame): cint {.def.} =
  f.shown

proc castFirst*(f: Frame): cint {.def.} =
  cast[VideoFrame](f).itsDeviceId
