# onaz:net/http

A reusable HTTP/1.1 client over `core:net`, with TLS 1.3 from
`core:crypto/tls` and a TLS 1.2 fallback (`onaz:crypto/tls12`) when the
server refuses 1.3. `core:crypto/tls` offers X25519MLKEM768 by default and
uses it when the server supports it. It has two tiers: a small Go-like high-level API
(`get`, `post`, `put`, `patch`, `delete`, `query`, `post_form`, `head`,
`request` and their `_json` variants) for one-call HTTP work, and the
low-level `Conn`/`dial*`/`send`/`read_head`/`read_body` building blocks
it is made from for streaming, ranged downloads and custom connection
handling. An opt-in connection pool, RFC 6265 cookie jar and HTTP Basic
auth helpers sit on top of the low-level connection; proxies are opt-in
per dial. Calls block within socket timeouts: the high-level default is
30 s for connect, read and write; the low-level `dial` applies
`CONNECT_TIMEOUT` / `READ_TIMEOUT` / `WRITE_TIMEOUT` (30 s) and can be
retuned with `set_timeouts` / `set_read_timeout`. An expired window
surfaces as `Http_Error.Timed_Out` on plain and TLS connections alike.

Import it as `import "onaz:net/http"` with `-collection:onaz=<repo>/packages`.

## Quick start

The fast path: `get` returns the body for a 2xx response, otherwise
`Http_Error.Bad_Status`. The body is owned with the allocator you passed.

```odin
import "onaz:net/http"

body, err := http.get("https://example.com/")
if err != nil {
	return err
}
defer delete(body, context.allocator)
// use body
```

`post_json` sends a JSON string as `application/json` and returns the
response body; `post` takes a caller-chosen `Content-Type`.

```odin
reply, err := http.post_json("https://example.com/api", "{\"hello\":\"world\"}")
if err != nil {
	return err
}
defer delete(reply, context.allocator)
```

`request` returns the full `Result` for any status (no `Bad_Status`
error) as soon as the response headers are in: status, headers, an unread
streaming `Body`, and final URL after redirects. The body owns its
connection until it reaches EOF or `result_destroy` runs; `result_destroy`
closes an unfinished body, draining a small leftover of at most
`BODY_DRAIN_MAX` (64 KiB) so a pooled connection can be reused, otherwise
closing the connection. Stream it or consume it all:

```odin
res, err := http.request(.GET, "https://example.com/big")
if err != nil {
	return err
}
defer http.result_destroy(&res)

// Borrowed chunks, valid until the next call:
for chunk in http.body_next(&res) {
	use(chunk)
}
if res.body.err != nil {
	return res.body.err // nil at clean EOF
}
```

Other body readers: `body_read(&res, buf)` reads into caller memory and
returns `Http_Error.Eof` at clean EOF (documented on the proc);
`body_copy(&res, writer)` copies to an `io.Writer` directly from the
connection/body buffer without `io.copy`'s 4 KiB bounce (a failing writer
returns `Http_Error.Write_Failed`); `body_read_all(&res)` returns one owned
slice under `max_body_bytes` (one allocation when `Content-Length` is
known); `body_reader(&res)` returns an `io.Reader` whose EOF is
`io.Error.EOF`. `body_next`/`body_copy` lazily allocate one
`BODY_BUFFER_SIZE` (64 KiB) body read buffer, freed on EOF/error/destroy;
`body_read` and `body_read_all` never allocate it. Streams decode
gzip/deflate incrementally. Only `body_read_all` and the one-call helpers
enforce `max_body_bytes`; streaming is unbounded.

Options tune redirects, decoding, body caps, ranges, proxy, pooling, trust
roots, cancellation, cookies and Basic auth. Pass only the fields you need; every
zero field falls back to its default (see `Options` below):

```odin
pool: http.Pool
http.init_pool(&pool, {}, context.allocator)
defer http.pool_close(&pool)

opts: http.Options
opts.pool = &pool
opts.user_agent = "my-app/1.0"
opts.max_redirects = 3
opts.max_body_bytes = 4 * 1024 * 1024
opts.headers = []http.Header{{name = "Accept", value = "text/plain"}}
body, err := http.get("https://example.com/", opts)

// or inline, one field:
body2, err2 := http.get("https://example.com/", {timeout = 5 * time.Second})
```

### Low-level tier

When you already own buffers, need ranges/streaming or want to drive
keep-alive yourself, use the same connection primitives the high-level
layer is built from:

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
buf: [32768]byte
for {
	n, done, berr := http.read_body(&conn, buf[:])
	copy_to_destination(buf[:n])
	if berr != nil || done {
		return berr
	}
}
```

After `dial`, a `Conn` must never be copied (it owns a `tls.Socket`).
`http.reusable(&conn)` tells whether it can carry the next request to the
same origin.

## Example

The runnable example in `lib/net/http/example/main.odin` uses a local loopback
server on 127.0.0.1 and needs no external network. It shows `get`,
`post_json`, `request`, and then the same request through the low-level
`Conn` tier:

    odin run lib/net/http/example -collection:onaz=lib

## API

### High-level tier

| Helper | Method | Body / Content-Type |
| --- | --- | --- |
| `get(url, options, allocator)` | GET | none |
| `post(url, content_type, body, options, allocator)` | POST | `body`; `content_type` unless `options.headers` has Content-Type |
| `post_json(url, json = "", options, allocator)` | POST | `json` as `application/json` |
| `put(url, content_type, body, options, allocator)` | PUT | `body`; `content_type` unless `options.headers` has Content-Type |
| `put_json(url, json = "", options, allocator)` | PUT | `json` as `application/json` |
| `patch(url, content_type, body, options, allocator)` | PATCH | `body`; `content_type` unless `options.headers` has Content-Type |
| `patch_json(url, json = "", options, allocator)` | PATCH | `json` as `application/json` |
| `delete(url, options, allocator)` | DELETE | none |
| `delete_json(url, json = "", options, allocator)` | DELETE | `json` as `application/json` |
| `query(url, content_type, body, options, allocator)` | QUERY | `body`; `content_type` unless `options.headers` has Content-Type |
| `query_json(url, json = "", options, allocator)` | QUERY | `json` as `application/json` |
| `post_form(url, fields, options, allocator)` | POST | `[]Form_Field{name, value}` as `application/x-www-form-urlencoded` |
| `head(url, options, allocator) -> (Result, Error)` | HEAD | none; returns any status in `Result` with no body; caller `result_destroy`s |

All one-call helpers return the response body for a 2xx status, otherwise
`nil` and `Http_Error.Bad_Status`, with the body owned by `allocator`;
204/empty returns an empty body with no error. `Form_Field{name, value}`
is one `application/x-www-form-urlencoded` field. A Content-Type already in
`options.headers` wins over the helper's content type. Every `*_json`
helper accepts an optional `json: string = ""`: an empty json sends no body
and no Content-Type (Content-Length: 0 for body-carrying methods), a
non-empty one sends `application/json`.

- `request(method, url, body := nil, options: Options = {}, allocator := context.allocator) -> (Result, Error)` —
  performs one request following redirects per `options` and returns any
  response status in `Result` once the headers are in; the unread body
  streams and is owned by `Result` with `allocator`.
- `Result{status: u16, headers: []Header, body: Body, final_url: string, reason: string, content_length: Maybe(u64), content_encoding: Content_Encoding}` —
  `headers`, `reason` and `content_encoding` borrow one owned storage
  block; `body` owns the `Conn` and `final_url` is separately owned.
  `Result{}` is valid.
- `Body{err: Error}` — streaming response body; `err` is set when
  `body_next` stops on an error and stays `nil` at clean EOF.
- `body_next(r: ^Result) -> (chunk: []u8, ok: bool)` — Odin iterator
  yielding chunks borrowed from the connection receive buffer or the lazy
  `BODY_BUFFER_SIZE` body buffer (valid until the next call) with no
  per-chunk allocation.
- `body_read(r: ^Result, buf: []u8) -> (n: int, err: Error)` — io-style
  read into caller memory without allocating the body buffer. Clean end of
  body returns `Http_Error.Eof` and leaves `r.body.err == nil`; other
  errors are returned and recorded in `r.body.err`. Final bytes may arrive
  with `err == nil` and the next call then reports `Http_Error.Eof`.
- `body_copy(r: ^Result, w: io.Writer) -> (written: i64, err: Error)` —
  copies the remaining body through `io.Writer` fast path (no 4 KiB
  bounce buffer); clean EOF returns `nil`, and a failing writer returns
  `Http_Error.Write_Failed` after the bytes copied so far.
- `body_read_all(r: ^Result, allocator := runtime.Allocator{}) -> ([]u8, Error)` —
  reads the whole remaining body under the request's `max_body_bytes`
  without allocating the streaming body buffer, owned by `allocator`
  (default: the Result's allocator). A plain body with known
  `Content-Length` is allocated once at exact size; chunked,
  unknown-length and decoded bodies grow and shrink. Over the cap fails
  with `Body_Too_Large` (or `Decoded_Body_Too_Large` while decoding).
- `body_reader(r: ^Result) -> io.Reader` — `io.Stream` adapter for
  `core:io` consumers; clean body EOF maps to `io.Error.EOF`.
- `BODY_BUFFER_SIZE` (64 KiB) — lazy streaming body read/decode buffer
  allocated on the first `body_next`/`body_copy` call and freed when the
  body is released.
- `BODY_DRAIN_MAX` (64 KiB) — maximum unread body leftover
  `result_destroy` will drain so a pooled keep-alive connection can be
  reused; larger leftovers close the connection.
- `result_destroy(r: ^Result)` — closes the body (returning a finished or
  small-leftover pooled connection to its pool, otherwise closing it),
  frees the headers block and `final_url`, and resets `r` to zero. Safe on
  `nil` and on an already destroyed result.
- `Options{headers, user_agent, timeout, max_redirects, max_body_bytes, no_decode, range, proxy, pool, cancel, tls_root_store, allow_downgrade, cookies, now_unix, basic_auth}`:
  zero-value rules:
  - `headers` are extra request headers sent in order after `Host`; a
    `User-Agent` header there wins over `user_agent`.
  - `user_agent` empty uses `DEFAULT_USER_AGENT` (`"onaz-http/1"`).
  - `timeout` zero uses 30 s (`DEFAULT_TIMEOUT`) for connect, read and
    write windows; a negative value disables those socket windows.
  - `max_redirects` zero uses 10 (`DEFAULT_MAX_REDIRECTS`); `-1` (or any
    negative value) does not follow redirects.
  - `max_body_bytes` zero (or negative) uses 64 MiB
    (`DEFAULT_MAX_BODY_BYTES`); `body_read_all` and the one-call helpers
    fail with `Body_Too_Large` (or `Decoded_Body_Too_Large` while
    decoding unless `no_decode` is set) when the body exceeds it.
    Streaming `request` bodies are unbounded.
  - `no_decode` false (the zero value) decodes gzip/deflate; set it true
    to get the raw encoded body.
  - `range` (a `Byte_Range`) sends `Range: bytes=start-end` (or
    `bytes=start-` when `end` is nil) and disables decoding so the
    returned bytes are exact; a `206` is a success for `get`.
  - `proxy`, `pool`, `cancel`, `tls_root_store` and `allow_downgrade`
    work as in `Dial_Options` and the redirect rules below. `pool = nil`
    means one connection per call; set it to reuse keep-alive connections.
  - `cookies`, `now_unix` and `basic_auth` expose the opt-in cookie jar
    and Basic auth helpers across redirect hops.
- `DEFAULT_USER_AGENT`, `DEFAULT_TIMEOUT`, `DEFAULT_MAX_BODY_BYTES`,
  `DEFAULT_MAX_REDIRECTS` — the default constants.

### Low-level tier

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
- `Method` — enum: GET, HEAD, POST, PUT, PATCH, DELETE, QUERY, OPTIONS,
  TRACE, CONNECT. `method_string(method) -> string`. QUERY is safe and
  idempotent with a body, so the pool retries it once like GET/HEAD/OPTIONS/
  PUT/DELETE, and 301/302/307/308 redirects keep its method and body (only
  303 rewrites it to GET). `Content-Length: 0` is sent for empty bodies on
  body-carrying methods (POST/PUT/PATCH/DELETE/QUERY).
- `Header{name, value: string}`.
- `Byte_Range{start: u64, end: Maybe(u64)}` — inclusive end, as in
  `Range: bytes=start-end` (`end == nil` asks for `bytes=start-`).
- `Request{method, url: string, headers: []Header, range: Maybe(Byte_Range), body: []u8, decode_content_encoding: bool, max_decoded_bytes: u64}` —
  headers are written in the given order after `Host`; `Range`,
  `Connection: Keep-Alive`, `Content-Length` (when `body != nil`, or 0 for
  body-carrying methods) and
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
- `Pool` — bounded thread-safe idle-connection pool keyed by
  (scheme, host, port, proxy identity, TLS root store identity).
  `init_pool(&pool, Pool_Options{max_idle_total, max_idle_per_origin,
  idle_timeout}, allocator)` (zero `Pool{}` also works; defaults
  32 total / 4 per origin / 90 s idle);
  `pool_checkout(&pool, url, Dial_Options, allocator) -> (^Conn, Error)`
  returns a health-probed idle conn or a fresh dial (caller owns it);
  `pool_checkin(&pool, conn)` stores it when reusable and under the
  caps, else closes it (checkin always consumes the pointer);
  `pool_idle_count(&pool)`, `pool_close_idle(&pool) -> int` (closes and
  returns every idle connection; the pool stays usable, checked-out
  connections are untouched), `pool_close(&pool)` (terminal: closes
  idle connections and marks the pool closed). The pool owns a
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
  runtime.Allocator_Error}`. `Http_Error` includes `Bad_Status` for the
  one-liner helpers' non-2xx result and `Eof` as the last member, the
  `body_read` clean-EOF signal.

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
- Content-Encoding: the high-level `request`/`get`/`post`/`post_json`
  decode gzip/deflate by default (turn off with `Options.no_decode`) and advertise `Accept-Encoding: gzip, deflate`
  unless the caller supplied one. At the low level decoding is opt-in via
  `Request.decode_content_encoding`. `read_body` streams decoded bytes
  through a `core:compress/deflate` reader — bounded working memory, no
  whole-body buffering. `deflate` accepts both zlib-wrapped and raw
  DEFLATE (sniffed from the first two bytes). Decoded output is capped
  by `max_decoded_bytes` (0 = `DEFAULT_MAX_DECODED_BYTES`, 64 MiB; over
  the cap is `Decoded_Body_Too_Large`); the high-level streaming body is
  unbounded and `body_read_all` caps decoded bytes with `max_body_bytes`.
  Corrupt streams are `Bad_Content_Encoding` and unknown/stacked
  encodings are `Unsupported_Content_Encoding`. With decoding off bytes
  pass through untouched.
- Redirects (high-level `request` and all one-call helpers):
  301/302/303 rewrite to a bodyless GET (HEAD stays HEAD), 307/308 keep
  method and body; QUERY also keeps method and body on 301/302 (only 303
  rewrites it to GET); relative `Location` values resolve via
  `resolve_location`; https-to-http downgrades are refused
  (`Redirect_Downgrade`) unless `allow_downgrade`, targets with userinfo
  are refused, and exceeding the hop limit is `Too_Many_Redirects`.
  `Authorization` is stripped on cross-origin hops and entity headers
  when the body is dropped. A drained same-origin response reuses its
  connection; otherwise each hop dials fresh. A redirect without
  `Location` is returned as the final response. `Options.user_agent` /
  the default `User-Agent: onaz-http/1` is sent on the first request and
  carried across redirect hops when not already in `headers`.
- Keep-alive: HTTP/1.1 unless the response says `Connection: close`;
  HTTP/1.0 only with `Connection: keep-alive`. Until-close bodies and
  unfinished bodies are never reusable.
- Pool: checkout prunes idle-expired entries, health-probes the
  chosen conn with a non-blocking raw-socket peek (no waiting; peer
  close surfaces as 0/error; any stray byte, including a pending TLS
  close_notify, counts as desync and discards), and dials outside the
  mutex. Checkin stores only `reusable` conns (body fully read,
  keep-alive allowed) under the total/per-origin idle caps. If a
  reused pooled connection fails before any response byte arrives on
  an idempotent request (GET/HEAD/OPTIONS/PUT/DELETE/QUERY), the request
  is retried once on a fresh connection. The high-level helpers use the
  pool when `Options.pool` is set (per-hop checkout/checkin); with
  `nil` each call dials fresh.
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

## Files

- `client.odin` — high-level `Options`/`Result`,
  one-call helpers (`get`, `post`, `put`, `patch`, `delete`, `query`,
  `post_form`, `head` and `_json` variants), `request`, `result_destroy`.
- `body.odin` — streaming `Body` reader API (`body_next`, `body_read`,
  `body_copy`, `body_read_all`, `body_reader`), connection lifetime and
  bounded destroy drain.
- `redirect.odin` — redirect hop planning, header filtering, body draining
  and bounded whole-body reads used by `pool_request`.
- `conn.odin` — `Conn`, `dial*`, `send`, `read_head`, `read_body`, `close`,
  `reusable`, timeouts.
- `request.odin`, `head.odin`, `url.odin`, `types.odin` — request writing,
  head parsing, URL splitting, shared types and errors.
- `decode.odin` — streaming gzip/deflate decoding over `core:compress`.
- `pool.odin` — `Pool`, checkout/checkin, `pool_request`.
- `cookie.odin`, `cookie_date.odin`, `cookie_jar.odin` — RFC 6265 cookies.
- `auth.odin`, `proxy.odin`, `tls_fallback.odin` — Basic auth, proxies,
  TLS 1.2 fallback.
- `parse/` — pure zero-copy HTTP/1.x parser package.
- `server/` — HTTP/1.1 server on `onaz:net/loop`.
- `upstream/` — HTTP/1.1 client on `onaz:net/loop` with kept connections and streamed answers, the base for proxies.
- `example/main.odin` — loopback example for the high-level and low-level
  tiers.

## Tests

Loopback tests (a thread serving canned responses) cover keep-alive reuse,
chunked bodies split across writes, until-close, HEAD/204, ranges,
oversized heads and malformed input, gzip/deflate (zlib and raw) decoding
with encoding off by default at the low level, cap and corruption errors,
every redirect status rule plus hop limit, downgrade refusal, cross-origin
Authorization stripping and body caps, per-connection TLS roots, proxy
tunnels (CONNECT and SOCKS5 with auth, domain/IPv4 ATYPs, 407 and
malformed/oversized reply rejection) and dial cancellation, the TLS 1.2
host cache under concurrency, and timeouts on TLS-typed connections. The
high-level tests cover `get` 200 and 404 (`Bad_Status`), `post_json`
echoing the body and `Content-Type`, every verb helper (method,
Content-Type, echoed body, status handling and empty-json defaults),
QUERY 307/303 redirects, `head` headers with no body, `request` returning
any status with headers and body, the default `User-Agent`, redirect following and
`max_redirects = -1`, `max_body_bytes` enforcement, pool reuse across
calls, and `result_destroy` releasing everything with no leaks. Streaming
body tests cover a 64 MiB `body_next` transfer with one lazy body-buffer
allocation, Content-Length/chunked (mixed chunk sizes around 64 KiB)/
until-close bodies, `body_copy`/`body_reader`/`body_read`/`body_read_all`,
`body_read` and `body_read_all` skipping the streaming buffer, truncated
Content-Length and chunked errors, streamed gzip decoding, and pool reuse
or close on fully read, small-leftover and large-leftover destroys. They need
no internet. A live HTTPS test exists only behind
`-define:HTTP_LIVE_TESTS=true`; run it with `odin test` on this package plus
that define.
