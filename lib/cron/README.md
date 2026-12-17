# onaz:cron

Pure-Odin, WASM-safe, **zero-allocation** cron expression parser and
scheduler. A parsed `Schedule` is a 32-byte value of integer bitmasks
(`u64`/`u32`/`u16`/`u8`); parsing, matching and searching never allocate
and never call an OS time API.

## Usage

```odin
import "onaz:cron"

s, err := cron.parse("*/15 9-17 * * MON-FRI")
if err != .None {
	// handle parse error
}
if cron.matches(s, unix_sec) {
	// ...
}
next, nerr := cron.next_after(s, unix_sec)   // strictly > unix_sec
prev, perr := cron.prev_before(s, unix_sec)  // strictly < unix_sec
buf: [8]i64
n, nerr2 := cron.next_n(s, unix_sec, buf[:])
```

## Syntax

- 5-field: `minute hour day-of-month month day-of-week` via `parse`.
- 6-field: `second minute hour day-of-month month day-of-week` via
  `parse_with_seconds` (seconds range `0-59`).
- Items: `*`, ranges (`1-5`), lists (`1,3,5`), steps (`*/15`,
  `10-50/10`, `5/15`), and names (`JAN`..`DEC`, `SUN`..`SAT`,
  case-insensitive). Weekday `0` and `7` both mean Sunday.
- Macros: `@yearly`, `@annually`, `@monthly`, `@weekly`, `@daily`,
  `@midnight`, `@hourly`.

## Matching semantics

Vixie cron DOM/DOW rules: when both day-of-month and day-of-week are
restricted, a day matches if **either** matches; when either field is
`*` (or begins with `*`), both conditions are ANDed.

## Bounds and errors

Searches run in UTC over years `1..9999` and stop after one 400-year
Gregorian cycle (capped at 9999) with `.No_Match`, so impossible dates
such as `0 0 31 2 *` terminate quickly. All errors come from
`Error`; no panics on malformed input. The zero `Schedule` is valid and
matches nothing.
