# onaz:net/http

A reusable HTTP/1.1 client over `core:net`, with TLS 1.3 from
`core:crypto/tls` and a TLS 1.2 fallback (`onaz:crypto/tls12`) when the
server refuses 1.3. One `Conn` carries a TCP or TLS connection and is reused
for keep-alive requests. Bodies stream into a caller buffer; nothing here
decompresses, handles cookies, uses proxies, or follows redirects. Calls
block, within socket timeouts: dial applies a 30 s connect window
(`CONNECT_TIMEOUT`, or `dial_with_timeout` for an explicit one) and
30 s read/write windows (`READ_TIMEOUT`/`WRITE_TIMEOUT`, retunable
with `set_timeouts`/`set_read_timeout`); an expired window surfaces
as `Http_Error.Timed_Out` on plain and TLS connections alike.

Import it as `import "onaz:net/http"` with `-collection:onaz=<repo>/packages`.

## Example

```odin
import "onaz:net/http"

conn: http.Conn
defer http.close(&conn)
if err := http.dial(&conn, url); err != nil {
	return err
}
if err := http.send(&conn, http.Request{method = .GET, url = url}); err != nil {
	return err
}
resp, err := http.read_head(&conn)
if err != nil {
	return err
}
defer http.free_response(resp)
buf := make([]byte, 32768)
defer delete(buf)
for {
	n, done, berr := http.read_body(&conn, buf)
	copy_to_destination(buf[:n])
	if berr != nil || done {
		return berr
	}
}
```

After `dial`, a `Conn` must never be copied (it owns a `tls.Socket`).
`http.reusable(&conn)` tells whether it can carry the next request to the
same origin.

## API

- `Method` — enum: GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS, TRACE,
  CONNECT. `method_string(method) -> string`.
- `Header{name, value: string}`.
- `Byte_Range{start: u64, end: Maybe(u64)}` — inclusive end, as in
  `Range: bytes=start-end` (`end == nil` asks for `bytes=start-`).
- `Request{method, url: string, headers: []Header, range: Maybe(Byte_Range), body: []u8}` —
  headers are written in the given order after `Host`; `Range`,
  `Connection: Keep-Alive` and `Content-Length` (when `body != nil`) are
  generated, so supplying `Host`, `Content-Length` or `Range` as a header
  is rejected. Userinfo in `url` is never sent; see `parse_url`.
- `Response{status: u16, reason: string, headers: []Header,
  content_length: Maybe(u64), chunked, keep_alive: bool,
  content_range: Maybe(Content_Range)}` — allocated by `read_head` with
  your allocator, freed by `free_response(resp, allocator)`.
  `header_value(resp, name)` / `header(resp, name)` look up values
  case-insensitively.
- `Content_Range{start, end, total: Maybe(u64)}` — nil span for
  `bytes */total`, nil total for `*`.
- `Conn` — one connection; `Conn{}` is a valid closed state.
  `dial(conn: ^Conn, url, allocator) -> Error`
  (30 s connect/read/write windows; `dial_with_timeout(conn, url,
  timeout, allocator)` for an explicit connect window),
  `set_timeouts(conn, read, write) -> Error`,
  `set_read_timeout(conn, timeout) -> Error`,
  `send(conn, req) -> Error`, `read_head(conn, allocator) -> (Response, Error)`,
  `read_body(conn, buf) -> (n: int, done: bool, err: Error)`,
  `close(conn)`, `reusable(conn) -> bool`.
- `parse_url(url) -> (Parsed_Url, Error)` — allocation-free split (strings
  slice into the input). `Parsed_Url` exposes `userinfo`, `username`,
  `password` and `has_password` so the caller can build an `Authorization`
  header; the package never sends userinfo.
- `resolve_location(base_url, location, allocator) -> (string, Error)` —
  resolves a `Location` value against the base URL (absolute,
  scheme-relative, absolute-path, query-only and relative references,
  dot-segments removed, fragment dropped). The caller decides whether to
  follow it.
- `Error :: union #shared_nil {Http_Error, net.Network_Error, tls.Error,
  runtime.Allocator_Error}`.

## Behaviour and limits

- Plain `http://` and `https://` (TLS 1.3 first; on a version refusal
  only, one fresh-connection retry with TLS 1.2, remembered per
  host:port for the process; certificate failures never retry).
  Default ports 80/443,
  IPv6 literal hosts supported.
- Bodies: `Content-Length`, chunked (extensions and trailers handled,
  sizes may split across packets) and read-until-close. `HEAD` and
  204/304 responses have no body. 1xx interims (except 101) are skipped.
- Keep-alive: HTTP/1.1 unless the response says `Connection: close`;
  HTTP/1.0 only with `Connection: keep-alive`. Until-close bodies and
  unfinished bodies are never reusable.
- Untrusted input is bounded: response head capped at 256 KiB and 128
  headers, chunk-size lines at 8 KiB, and `Content-Length` /
  `Content-Range` / chunk sizes parsed with checked arithmetic. Malformed
  bytes produce an `Error`, never a panic. After any error the connection
  is unusable; close it.

## Tests

Loopback tests (a thread serving canned responses) cover keep-alive reuse,
chunked bodies split across writes, until-close, HEAD/204, ranges,
oversized heads and malformed input. They need no internet. A live HTTPS
test exists only behind `-define:HTTP_LIVE_TESTS=true`; run it with
`odin test` on this package plus that define.