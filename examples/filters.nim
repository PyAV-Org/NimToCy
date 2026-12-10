## GIL handling: `nogil` procs, `releaseGil:` / `acquireGil:` blocks and
## `withGil` callbacks.

from libav as lib import AVFilter, avfilter_filter_pad_count, avfilter_version

proc padCount(f: ptr Const[AVFilter]): cuint {.nogil, raises: [].} =
  avfilter_filter_pad_count(f, 0) + avfilter_filter_pad_count(f, 1)

proc logLevel(level: cint) {.withGil, raises: [].} =
  ## Called from C threads: takes the GIL itself.
  echo "libav log level ", level

proc filterInfo*(f: ptr Const[AVFilter]): PyDict =
  var total: cuint
  releaseGil:
    total = padCount(f)
    if total == 0:
      acquireGil:
        echo "filter has no pads"
  result = PyDict()
  result["pads"] = total
  result["version"] = avfilter_version()
