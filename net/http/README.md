# onaz:net/http

A reusable HTTP/1.1 client over `core:net`, with TLS 1.3 from
`core:crypto/tls` and a TLS 1.2 fallback (`onaz:crypto/tls12`) when the
server refuses 1.3. One `Conn` carries a TCP or TLS connection and is reused
for keep-alive requests. Bodies stream into a caller buffer. An opt-in
connection pool, an RFC 6265 cookie jar and HTTP Basic auth helpers sit
on top; cookies and auth attach only when the caller supplies a
jar/credentials. Proxies are opt-in per dial (see below). Content-Encoding decoding (gzip/deflate)
is opt-in per request and off by default, and redirects are followed only
through the explicit `fetch_with_redirects` helper. Calls
block, within socket timeouts: dial applies a 30 s connect window
(`CONNECT_TIMEOUT`, or `dial_with_timeout` for an explicit one) and
30 s read/write windows (`READ_TIMEOUT`/`WRITE_TIMEOUT`, retunable
with `set_timeouts`/`set_read_timeout`); an expired window surfaces
as `Http_Error.Timed_Out` on plain and TLS connections alike.

Import it as `import "onaz:net/http"` with `-collection:onaz=<repo>/packages`.

## Two API tiers

- **Low-level parser: `onaz:net/http/parse`** (see `parse/README.md`).
  Pure, zero-copy, zero-allocation HTTP/1.x head parsing and in-place
  chunked decoding with no I/O. Use it when you already own the buffer and
  want only the grammar. Its example is `net/http/parse/example/main.odin`.
- **Connection client: `onaz:net/http`** (this package). One caller-owned
  `Conn` per thread: dial, send, read a head, stream a body into your fixed
  buffer, reuse over keep-alive. `read_head` buffers socket reads in the
  connection's receive buffer and calls `parse.parse_response`; the
  returned `Response` copies the reason and headers once into one owned
  storage block. `Header` aliases `parse.Header`.

## Example

The runnable example in `net/http/example/main.odin` uses a local loopback
server on 127.0.0.1 and needs no external network:

    odin run net/http/example -collection:onaz=.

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
- `Request{method, url: string, headers: []Header, range: Maybe(Byte_Range), body: []u8, decode_content_encoding: bool, max_decoded_bytes: u64}` —
  headers are written in the given order after `Host`; `Range`,
  `Connection: Keep-Alive`, `Content-Length` (when `body != nil`) and
  `Accept-Encoding: gzip, deflate` (only when decoding is opted in and
  the caller supplied none) are generated, so supplying `Host`,
  `Content-Length` or `Range` as a header is rejected. Userinfo in
  `url` is never sent; see `parse_url`. Decoding is ignored when
  `range` is set, so ranged downloads stay byte-exact.
- `Response{status: u16, reason: string, headers: []Header,
  content_length: Maybe(u64), chunked, keep_alive: bool,
  content_range: Maybe(Content_Range), content_encoding: Content_Encoding}` —
  `content_encoding` is the single encoding token (`Identity`, `Gzip`,
  `Deflate` or `Unsupported` for unknown/stacked encodings). `read_head`
  copies the reason and all header names/values plus the header array
  into one owned block allocated with your allocator; slices point into
  that block and remain valid until `free_response(resp, allocator)`.
  `header_value(resp, name)` / `header(resp, name)` look up values
  case-insensitively.
- `Content_Range{start, end, total: Maybe(u64)}` — nil span for
  `bytes */total`, nil total for `*`.
- `Conn` — one connection; `Conn{}` is a valid closed state.
  `dial(conn: ^Conn, url, allocator) -> Error`
  (30 s connect/read/write windows; `dial_with_timeout(conn, url,
  timeout, allocator)` for an explicit connect window;
  `dial_with_options(conn, url, Dial_Options, allocator)` for
  per-connection timeouts and trust roots — `Dial_Options` zero fields
  use the defaults, and `tls_root_store` (borrowed for the dial only)
  replaces the OS roots for this connection; nil uses the process
  default; `proxy` tunnels through HTTP CONNECT or SOCKS5 and
  `cancel` (a `dial.Cancel_Token`) aborts the connect phase),
  `set_timeouts(conn, read, write) -> Error`,
  `set_read_timeout(conn, timeout) -> Error`,
  `send(conn, req) -> Error`, `read_head(conn, allocator) -> (Response, Error)`,
  `read_body(conn, buf) -> (n: int, done: bool, err: Error)`,
  `close(conn)`, `reusable(conn) -> bool`.
- `parse_url(url) -> (Parsed_Url, Error)` — allocation-free split (strings
  slice into the input). `Parsed_Url` exposes `userinfo`, `username`,
  `password` and `has_password` so the caller can build an `Authorization`
  header; the package never sends userinfo.
- `fetch_with_redirects(req, Redirect_Options, allocator) -> (Response, []u8, Error)` —
  one-shot request that follows 301/302/303/307/308 redirects and
  returns the final head plus the whole body (bounded, see below).
  `Redirect_Options{max_redirects, allow_downgrade, max_body_bytes,
  connect_timeout, read_timeout, write_timeout, tls_root_store,
  decode_content_encoding, max_decoded_bytes, proxy, cancel}`: `max_redirects` 0 means
  10 (`DEFAULT_MAX_REDIRECTS`), negative follows none;
  `max_body_bytes` 0 means 16 MiB (`DEFAULT_MAX_REDIRECT_BODY_BYTES`).
- `Pool` — bounded thread-safe idle-connection pool keyed by
  (scheme, host, port, proxy identity, TLS root store identity).
  `init_pool(&pool, Pool_Options{max_idle_total, max_idle_per_origin,
  idle_timeout}, allocator)` (zero `Pool{}` also works; defaults
  32 total / 4 per origin / 90 s idle);
  `pool_checkout(&pool, url, Dial_Options, allocator) -> (^Conn, Error)`
  returns a health-probed idle conn or a fresh dial (caller owns it);
  `pool_checkin(&pool, conn)` stores it when reusable and under the
  caps, else closes it (checkin always consumes the pointer);
  `pool_idle_count(&pool)`, `pool_close(&pool)`. The pool owns a
  `tls12.Session_Cache` (destroyed by `pool_close`) that fresh dials
  use for TLS 1.2 resumption unless `Dial_Options.tls12_session_cache`
  names a caller-owned cache for the dial.
- `pool_request(&pool, req, Pool_Request_Options{dial, cookies,
  now_unix, max_body_bytes, basic_auth}, allocator) -> (Response, []u8, Error)` —
  checkout + send + bounded whole-body read + checkin, storing
  response cookies and attaching Cookie/Authorization headers.
- `Cookie_Jar` — RFC 6265 jar. `init_cookie_jar(&jar, Cookie_Jar_Options{max_cookies,
  max_per_domain}, allocator)` (defaults 1024 total / 50 per domain);
  `cookie_jar_store(&jar, set_cookie, url, now_unix) -> (bool, Error)`,
  `cookie_jar_store_response(&jar, headers, url, now_unix)`,
  `cookie_jar_cookie_header(&jar, url, now_unix, allocator) -> (string, Error)`,
  `cookie_jar_count(&jar, now_unix)`,
  `cookie_jar_serialize(&jar, now_unix, allocator) -> (string, Error)` /
  `cookie_jar_deserialize(&jar, data, allocator) -> Error` (text
  format; the caller does crash-safe file writes),
  `parse_set_cookie(value, host, path, now_unix, allocator) -> (Cookie, bool, Error)`,
  `free_cookie_jar(&jar)`. All times are caller-supplied Unix seconds.
- `Basic_Credentials{username, password, set}`,
  `basic_credentials_from_url(url, allocator) -> (Basic_Credentials, Error)`
  (percent-decoded userinfo; `free_basic_credentials`),
  `basic_auth_header_value(creds, allocator) -> (string, Error)`.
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
  host:port for the process; certificate failures never retry). TLS 1.2
  fallback handshakes resume sessions through the dial's session
  cache when one is set (pool-owned for pooled dials).
  Default ports 80/443,
  IPv6 literal hosts supported.
- Proxies (opt-in): `Dial_Options.proxy` tunnels every origin,
  plain or TLS, through HTTP CONNECT (optional Basic auth) or
  SOCKS5 (no-auth or username/password, remote DNS with a domain
  ATYP for hostnames, ATYP 1/4 for IP literals). The request stays
  origin-form over the tunnel and TLS handshakes over it; the TLS
  1.2 fallback reopens the tunnel. A 407 or SOCKS5 auth refusal is
  `Proxy_Auth_Failed`; malformed, oversized (16 KiB CONNECT head)
  or truncated proxy replies are `Proxy_Protocol`. Credentials go
  only to the proxy socket and never appear in errors. Direct
  dials (and dials to the proxy host) race addresses Happy-Eyeballs
  style via `onaz:net/dial`, bounded by the connect window as the
  overall and per-attempt deadline; `Dial_Options.cancel` aborts
  that phase promptly (`Http_Error.Cancelled`).
- Bodies: `Content-Length`, chunked (extensions and trailers handled,
  sizes may split across packets) and read-until-close. `HEAD` and
  204/304 responses have no body. 1xx interims (except 101) are skipped.
- Content-Encoding (opt-in): with `decode_content_encoding`, `send`
  advertises `Accept-Encoding: gzip, deflate` (unless the caller
  supplied one) and `read_body` streams decoded bytes through a
  `core:compress/deflate` reader — bounded working memory, no
  whole-body buffering. `deflate` accepts both zlib-wrapped and raw
  DEFLATE (sniffed from the first two bytes). Decoded output is capped
  by `max_decoded_bytes` (0 = `DEFAULT_MAX_DECODED_BYTES`, 64 MiB;
  over the cap is `Decoded_Body_Too_Large`); corrupt streams are
  `Bad_Content_Encoding` and unknown/stacked encodings are
  `Unsupported_Content_Encoding`. With decoding off (the default)
  bytes pass through untouched.
- Redirects (`fetch_with_redirects` only): 301/302/303 rewrite to a
  bodyless GET (HEAD stays HEAD), 307/308 keep method and body;
  relative `Location` values resolve via `resolve_location`;
  https-to-http downgrades are refused (`Redirect_Downgrade`) unless
  `allow_downgrade`, targets with userinfo are refused, and exceeding
  the hop limit is `Too_Many_Redirects`. `Authorization` is stripped
  on cross-origin hops and entity headers when the body is dropped.
  A drained same-origin response reuses its connection; otherwise
  each hop dials fresh. A redirect without `Location` is returned
  as the final response.
- Keep-alive: HTTP/1.1 unless the response says `Connection: close`;
  HTTP/1.0 only with `Connection: keep-alive`. Until-close bodies and
  unfinished bodies are never reusable.
- Pool: checkout prunes idle-expired entries, health-probes the
  chosen conn with a 5 ms socket window (peer close surfaces as
  EOF/error; any stray byte counts as desync and discards), and
  dials outside the mutex. Checkin stores only `reusable` conns
  (body fully read, keep-alive allowed) under the total/per-origin
  idle caps. `fetch_with_redirects` uses the pool when
  `Redirect_Options.pool` is set (per-hop checkout/checkin).
- Cookies (opt-in): Set-Cookie parsing covers Domain, Path,
  Expires (all three RFC 6265 date shapes), Max-Age (wins over
  Expires), Secure, HttpOnly, SameSite. Domain must domain-match
  the request host; a bare-TLD Domain is rejected and an IP host
  only matches an identical Domain. No Domain means host-only.
  Sending requires domain-match + path-match, Secure only over
  https, unexpired at the caller clock; order is longest path
  first, then earliest creation. Expired-on-store deletes.
- Basic auth (opt-in): explicit `Basic_Credentials` or URL
  userinfo (percent-decoded) become one `Authorization: Basic ...`
  header unless the caller supplied one. In redirects the header
  is baked into the base headers, so the existing cross-origin
  stripping removes it on origin change and it is never
  regenerated for a new origin. Digest/NTLM are out of scope.
- Response heads are read with buffered `recv` into the connection buffer
  and parsed by `onaz:net/http/parse` (strict RFC 9112 tokens/CTLs,
  obsolete line folding rejected, CRLF or bare LF accepted, OWS trimmed,
  `last_len` incomplete-tail quick check). Untrusted input is bounded:
  response head capped at 256 KiB and 128 headers, chunk-size lines at 8
  KiB, and `Content-Length` / `Content-Range` / chunk sizes parsed with
  checked arithmetic. Malformed bytes produce an `Error`, never a panic.
  After any error the connection is unusable; close it.

## Tests

Loopback tests (a thread serving canned responses) cover keep-alive reuse,
chunked bodies split across writes, until-close, HEAD/204, ranges,
oversized heads and malformed input, gzip/deflate (zlib and raw) decoding
with encoding off by default, cap and corruption errors, every redirect
status rule plus hop limit, downgrade refusal, cross-origin Authorization
stripping and body caps, per-connection TLS roots, proxy tunnels (CONNECT and SOCKS5 with
auth, domain/IPv4 ATYPs, 407 and malformed/oversized reply
rejection) and dial cancellation, the TLS 1.2 host
cache under concurrency, and timeouts on TLS-typed connections. They
need no internet. A live HTTPS
test exists only behind `-define:HTTP_LIVE_TESTS=true`; run it with
`odin test` on this package plus that define.
