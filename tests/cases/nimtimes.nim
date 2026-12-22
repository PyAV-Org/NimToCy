## `std/times`, compiled from its Nim: `Time`, `Duration`, `DateTime` (a
## value, its `Timezone` Nim's `ref`), `TimeInterval`, `format` and `parse`.
## What each proc gives is what a native Nim program gives of the same
## code (see nimtimes_check.py); the local zone's is what Python's is.
import std/times

proc mk*(y, m, d: int): int {.def.} = dateTime(y, Month(m), d, zone = utc()).toTime.toUnix.int
proc parts*(t: int): seq[int] {.def.} =
  let d = fromUnix(t).utc
  @[d.year, d.month.ord, d.monthday, d.hour, d.minute, d.second, d.nanosecond, d.weekday.ord, d.yearday]
proc shifted*(t, n: int): int {.def.} = (fromUnix(t).utc + n.days + 2.hours + initTimeInterval(months = 1)).toTime.toUnix.int
proc gap*(a, b: int): string {.def.} = $between(fromUnix(a).utc, fromUnix(b).utc)
proc before*(a, b: int): bool {.def.} = fromUnix(a) < fromUnix(b) and fromUnix(a).utc <= fromUnix(b).utc
proc week*(t: int): string {.def.} = $fromUnix(t).utc.getIsoWeekAndYear.isoweek.int & " " & $toParts(initDuration(seconds = t))[Hours]
proc cal*(y, m, d: int): string {.def.} = $getDayOfWeek(d, Month(m), y) & $getDaysInMonth(Month(m), y) & $isLeapYear(y) & $getDayOfYear(d, Month(m), y)
proc dur*(n: int): string {.def.} = $initDuration(seconds = n, minutes = 3) & " " & $(initDuration(seconds = n) + initDuration(milliseconds = 5)).inMilliseconds
proc formats*(t: int; f: string): seq[string] {.def.} =
  let d = fromUnix(t).utc
  result.add $d
  result.add d.format("yyyy-MM-dd HH:mm:ss")
  result.add fromUnix(t).format("yyyy-MM-dd'T'HH:mm:sszzz", utc())
  result.add d.format(initTimeFormat("ddd, d MMM yyyy"))
  result.add d.format(f)
  result.add d.format("dddd d MMMM yy h:m:s tt fff 'x' z zz ffffff UUUU YYYY")
  result.add getDateStr(d) & " " & getClockStr(d)
  result.add $d.timezone & $(d.timezone == utc())
  result.add fromWinTime(toWinTime(fromUnix(t))).utc.format("yyyy") & $fromUnix(t).toUnixFloat
proc parsed*(s, f: string): seq[string] {.def.} =
  result.add $parse(s, "yyyy-MM-dd HH:mm:ss", utc()).toTime.toUnix
  result.add $parseTime(s[0 .. 9], "yyyy-MM-dd", utc()).toUnix
  let d = parse(s, f, utc())
  result.add $d & " " & $d.weekday & " " & $d.yearday
  result.add $parse("Tue, 14 Nov 2023 10:13 PM +02:00", "ddd, d MMM yyyy hh:mm tt zzz").utc
  result.add $parse("5/3/07 1.250", "d/M/yy s'.'fff", utc()).nanosecond
  result.add $(parse("2024-03-01", "yyyy-MM-dd", utc()) - parse("2024-02-01", "yyyy-MM-dd", utc())).inDays
  result.add $(parse("2024-03-01", "yyyy-MM-dd", utc()) < now())
proc bad*(s: string): string {.def.} = $parse(s, "yyyy-MM-dd", utc())

proc more*(t, n: int): seq[string] {.def.} =
  result.add $convert(Seconds, Minutes, t)
  result.add $(initDuration(seconds = n) * 3) & $(initDuration(seconds = n) div 2) & $(-initDuration(seconds = n)) & $abs(initDuration(seconds = -n))
  result.add $(n.weeks + n.years + n.months + 3.minutes - 2.seconds + 5.milliseconds)
  result.add $initTime(t, 500).nanosecond & $(initTime(t, 0) == fromUnix(t)) & $high(Time).toUnix & $low(Duration)
  result.add $fromUnix(t).inZone(utc()) & $fromUnix(t).utc.inZone(local()).utc
  var d = fromUnix(t).utc
  d += 2.hours
  d -= initDuration(minutes = 5)
  result.add $d & $(fromUnix(t).utc - 1.days)
  result.add $fromUnix(t).utc.isLeapDay & $fromUnix(t).utc.isInitialized & $default(DateTime).isInitialized
  result.add $(fromUnix(t).utc == fromUnix(t).local) & $cmp(fromUnix(t), fromUnix(t + 1)) & $fromUnix(t).toWinTime
  result.add $toParts(initDuration(seconds = t)) & $initDuration(days = n).inWeeks & $initDuration(nanoseconds = t).inMicroseconds & $initDuration(hours = n).inSeconds
  result.add $initTimeInterval(years = n, days = 3) & $(-initTimeInterval(hours = n)) & $toParts(initTimeInterval(seconds = n))
  let zone = newTimezone("Plus1", proc (t: Time): ZonedTime = ZonedTime(utcOffset: -3600, isDst: false, time: t),
    proc (t: Time): ZonedTime = ZonedTime(utcOffset: -3600, isDst: false, time: t))
  result.add zone.name & " " & $fromUnix(t).inZone(zone) & " " & fromUnix(t).format("HH:mm zzz", zone)
  result.add $(getTime() - fromUnix(t) > initDuration(seconds = 1)) & $(now() - 1.hours < now())
  result.add $initDateTime(1, mJan, 2021, 0, 0, 0, utc()).getIsoWeekAndYear.isoyear.int & $getWeeksInIsoYear(2020.IsoYear) & $initDateTime(dMon, 2.IsoWeekRange, 2024.IsoYear, 1, 2, 3, 0, utc())
  result.add $fromUnix(t).utc.year & $fromUnix(t).utc.month & $Month(3) & $WeekDay(2) & $(mJan < mFeb)

# The clocks and the local zone: the system's.
proc clocks*(): seq[float] {.def.} = @[epochTime(), cpuTime(), getTime().toUnixFloat]
proc localParts*(t: int): seq[int] {.def.} =
  let d = fromUnix(t).local
  @[d.year, d.month.ord, d.monthday, d.hour, d.minute, d.utcOffset, d.isDst.ord]
