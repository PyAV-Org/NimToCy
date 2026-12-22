# What a native Nim 2.4.4 program gives of the same procs.
import json, sys, time
import nimtimes as m

T = 1700000000
expected = json.loads(r"""
{
"mk": 1709164800,
"parts": [
2023,
11,
14,
22,
13,
20,
0,
1,
317
],
"shifted": 1702858400,
"gap": "1 month, 2 weeks, 2 days, 7 hours, 6 minutes, and 40 seconds",
"before": true,
"week": "46 22",
"cal": "Thursday29true59",
"dur": "4 minutes and 15 seconds 75005",
"formats": [
"2023-11-14T22:13:20Z",
"2023-11-14 22:13:20",
"2023-11-14T22:13:20Z",
"Tue, 14 Nov 2023",
"23/11/14 22",
"Tuesday 14 November 23 10:13:20 PM 000 x Z Z 000000 2023 2023",
"2023-11-14 22:13:20",
"Etc/UTCtrue",
"20231700000000.0"
],
"parsed": [
"1700000000",
"1699920000",
"2023-11-14T22:13:20Z Tuesday 317",
"2023-11-14T20:13:00Z",
"250000000",
"29",
"true"
],
"more": [
"28333333",
"21 seconds3 seconds and 500 milliseconds-7 seconds7 seconds",
"7 years, 7 months, 7 weeks, 3 minutes, -2 seconds, and 5 milliseconds",
"500true9223372036854775807-15250284452471 weeks, -3 days, -15 hours, -30 minutes, and -8 seconds",
"2023-11-14T22:13:20Z2023-11-14T22:13:20Z",
"2023-11-15T00:08:20Z2023-11-13T22:13:20Z",
"falsetruefalse",
"true-1133444736000000000",
"[0, 0, 0, 20, 13, 22, 5, 2810]1170000025200",
"7 years and 3 days-7 hours[0, 0, 0, 7, 0, 0, 0, 0, 0, 0]",
"Plus1 2023-11-14T23:13:20+01:00 23:13 +01:00",
"truetrue",
"2020532024-01-08T01:02:03Z",
"2023NovemberMarchWednesdaytrue"
],
"errors": [
"Failed to parse '2023-13-01' with format 'yyyy-MM-dd'. Failed on pattern 'MM'",
"Failed to parse 'nope' with format 'yyyy-MM-dd'. Failed on pattern 'yyyy'",
"Failed to parse '2023-02-30' with format 'yyyy-MM-dd'. 2023-02-30 is not a valid date",
"'q' is not a valid pattern"
]
}
""")
args = dict(mk=(2024, 2, 29), parts=(T,), shifted=(T, 3), gap=(T, T + 4000000),
            before=(T, T + 1), week=(T,), cal=(2024, 2, 29), dur=(75,),
            formats=(T, "yy/M/d H"), parsed=("2023-11-14 22:13:20", "yyyy-MM-dd HH:mm:ss"),
            more=(T, 7))
errors = expected.pop("errors")
for name, want in expected.items():
    got = getattr(m, name)(*args[name])
    if name == "more":
        # (the local zone is the machine's: `==` of a UTC time and a local
        # one is by their zones' names)
        got[6] = got[6].replace("false", "?", 1).replace("true", "?", 1)
        want[6] = want[6].replace("false", "?", 1).replace("true", "?", 1)
    assert got == want, (name, got, want)

# what does not parse: Nim's TimeParseError, a ValueError of its message
for x, msg in zip(["2023-13-01", "nope", "2023-02-30"], errors):
    try: m.bad(x)
    except ValueError as e: assert str(e) == msg, (str(e), msg)
    else: assert False
try: m.formats(1, "yyyy q bad")
except ValueError as e: assert str(e) == errors[3]
else: assert False

# the clocks, and the local zone: Python's
c = m.clocks()
assert abs(c[0] - time.time()) < 5 and abs(c[2] - time.time()) < 5, c
# (the process's own: coarse on Windows, where a new process may have none yet)
assert 0 <= c[1] <= time.process_time() + 1, c
for t in (T, 1720000000, 0):
    lt = time.localtime(t)
    assert m.localParts(t) == [lt.tm_year, lt.tm_mon, lt.tm_mday, lt.tm_hour, lt.tm_min,
                               -lt.tm_gmtoff, lt.tm_isdst], (t, m.localParts(t))
