# onaz:net/dial

A timed TCP connect: core:net's dial_tcp blocks in connect(2)
with no window, so a peer that drops SYNs holds the caller for the
kernel's retry span (about two minutes). This package does a
non-blocking connect waited out to a deadline (poll on Linux/macOS,
select on Windows, then the SO_ERROR verdict) and returns a
blocking-mode socket ready for io. On top of that it races resolved
addresses Happy-Eyeballs style (RFC 8305) with per-attempt and
overall deadlines and a cross-thread cancellation token.

Import it as import "onaz:net/dial" with
-collection:onaz=<repo>/packages.

## API

- dial_tcp_timed(endpoint, timeout) -> (socket, err)
  -- connect to endpoint, giving up with Dial_Error.Timed_Out
  when the attempt exceeds timeout. The returned socket is
  blocking again, with TCP_NODELAY set. Dialing does not resolve
  hostnames; resolve first.
- dial_host(host, port, options, allocator) -> (socket, err)
  -- resolve host through core:net (A and AAAA; an IP literal
  short-circuits DNS), interleave the families IPv6-first per
  RFC 8305 (at most MAX_RACE_ENDPOINTS = 32), and race them:
  the first attempt starts at once, the next after stagger
  (default DEFAULT_STAGGER = 250 ms) while earlier ones are
  still pending, the first success wins and the rest are closed.
- dial_endpoints(endpoints, options) -> (socket, err)
  -- the same race over a caller-ordered endpoint list (invalid
  endpoints are skipped; none valid is Dial_Error.Invalid).
- Dial_Options{overall_timeout, attempt_timeout, stagger, cancel}
  -- zero fields take defaults: attempt_timeout falls back to a
  positive overall_timeout, then DEFAULT_ATTEMPT_TIMEOUT
  (30 s); overall_timeout <= 0 means no overall deadline beyond
  the per-attempt ones; a negative stagger races sequentially
  (next attempt only after the previous fails).
- Cancel_Token -- zero value is valid and not cancelled.
  cancel_token_cancel(tok) triggers it from any thread (safe
  concurrently, nil-safe); cancel_token_is_cancelled(tok) reads
  it. While a token is attached the race loop caps its waits
  at 10 ms slices, so a triggered dial returns
  Dial_Error.Cancelled promptly. The caller owns the token and
  keeps it alive until the dial returns.
- Dial_Error -- None, Timed_Out, Refused, Unreachable,
  Invalid (bad endpoint), Io (everything else), Cancelled,
  Resolve_Failed (a hostname with no A/AAAA answer). A plain
  enum; callers map it onto their own error type. When every
  attempt fails, the error of the last attempt to fail is
  returned; overall-deadline expiry is Timed_Out.
  onaz:net/http maps these onto its Http_Error / net errors.

## Platform files

One set of connect primitives per OS, selected at compile time
(netdial_linux.odin, netdial_windows.odin,
netdial_darwin.odin): dial_begin starts a non-blocking
connect, dial_wait_any waits for the first connect-ready socket
among a set, and dial_finish takes the SO_ERROR verdict and
finalizes the socket. The timed single connect and the Happy
Eyeballs race are portable code over those primitives
(netdial.odin, race.odin). netdial_fallback.odin covers
other OSes with the blocking core:net dial (its window is the
kernel's, and racing degrades to sequential attempts).

## Memory

No globals. The only allocation from the caller's allocator is the
endpoint slice, which dial_host frees before returning. A name
lookup works in a private heap-backed arena that is destroyed
before the call returns, and context.temp_allocator is never
touched. Running out of memory returns Dial_Error.Io.
