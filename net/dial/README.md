# onaz:net/dial

A timed TCP connect: `core:net`'s `dial_tcp` blocks in `connect(2)`
with no window, so a peer that drops SYNs holds the caller for the
kernel's retry span (about two minutes). This package does a
non-blocking connect waited out to a deadline (poll on Linux/macOS,
select on Windows, then the SO_ERROR verdict) and returns a
blocking-mode socket ready for io.

Import it as `import "onaz:net/dial"` with
`-collection:onaz=<repo>/packages`.

## API

- `dial_tcp_timed(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error)`
  — connect to `endpoint` (build one with `net.resolve` or an
  `net.Endpoint{address, port}` literal), giving up with
  `Dial_Error.Timed_Out` when the attempt exceeds `timeout`.
  The returned socket is blocking again, with TCP_NODELAY set.
  Dialing does not resolve hostnames; resolve first.
- `Dial_Error` — `None`, `Timed_Out`, `Refused`, `Unreachable`,
  `Invalid` (bad endpoint), `Io` (everything else). A plain enum;
  callers map it onto their own error type. `onaz:net/http` maps
  `Timed_Out` to its `Http_Error.Timed_Out` and the rest onto
  `net.Dial_Error` values.

## Platform files

One definition of `dial_tcp_timed` per OS, selected at compile
time (`netdial_linux.odin`, `netdial_windows.odin`,
`netdial_darwin.odin`); `netdial_fallback.odin` covers other OSes
with the blocking `core:net` dial (its window is the kernel's).
No other state: the package allocates nothing and keeps no
globals.
