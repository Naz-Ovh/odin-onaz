# onaz:net/http/server

An HTTP/1.1 server built on `onaz:net/loop` and the zero-copy head parser
`onaz:net/http/parse`. One `Server` owns one loop and runs on the thread
that initialized it. Requests are parsed in place in the loop's shared
receive buffer; only a split head is copied into a bounded per-connection
buffer. Keep-alive, pipelining, Content-Length and chunked request bodies,
Expect: 100-continue, chunked responses, async handlers, backpressure,
keep-alive/header/body timeouts, a small router, an Upgrade handoff and
`SO_REUSEPORT` multi-core serving are included. Transport is plain HTTP;
the TLS insertion points are marked in `server_listen` (egress) and
`conn_data` (ingress), alongside the loop's receive/write hooks. Persistent
per-connection state is small; request and response scratch lives in a server
pool and is returned when a connection becomes idle, so idle keep-alive
connections retain no request-sized state.

## Two API tiers

- **High-level:** `serve(endpoint, options)` initializes, listens, runs and
  destroys a server in one call. `Router` registers method + exact path and
  trailing `/prefix/*` wildcard routes, with built-in 404 and 405 (plus
  `Allow`) responses. Handlers answer with `response_send` or
  `response_end_with_body`; `Host`-independent status/body handling includes
  automatic `Date` and `Content-Length`, and HEAD suppresses the body.
- **Low-level building blocks:** `server_init`, `server_listen`,
  `server_local_port`, `server_run`, `server_drain`, `server_stop`,
  `server_loop`, `server_connection_count`, `server_destroy`. A `Handler` has
  `on_request`, `on_body(data, last)`, `on_writable` and `on_aborted`;
  `response_status`, `response_header`, `response_write` (chunked when no
  length is known), `response_end`, `response_end_with_body` give direct
  control of the corked writer and backpressure. `route_match` exposes the
  router lookup. `Upgrade_Hooks` takes over the loop socket and parsed
  request when an `Upgrade:` request arrives.

### Types and builders

- `Server_Options` — `capacity`, `max_backpressure`, `max_head_bytes`,
  `max_body_bytes`, `max_carry_bytes`, `max_pending_bytes`,
  `idle_timeout_seconds`, `header_timeout_seconds`, `body_timeout_seconds`,
  `reuse_port`, `handler`, `router`, `upgrade`. Zero values use the `DEFAULT_*`
  constants; a negative timeout disables that timer. Timeouts use the
  loop's 4-second sweep ticks (seconds round up).
- `body_timeout_seconds` (default 60) is the longest gap between two reads of a
  request body, like nginx `client_body_timeout`. A slow upload that keeps
  moving is never cut. It adds one tick, so it fires between the value and about
  8 seconds later. An unanswered request gets 408; a half-sent or finished answer
  is only cut off. The connection is then closed.
- `Handler{user_data, on_request, on_body, on_writable, on_aborted}`.
  `on_aborted` fires once for a request whose `on_request` ran and which the
  engine ends before the handler finished it: a rejected body (400 or 413), a
  stalled body (408), a client that left, or a closed connection. No callback of that request
  follows, and the handler must not answer. It can run inside a callback of
  the same request, such as when a send fails. It never fires after the
  handler ended the response, and `server_destroy` does not call it.
- `Request{server, sock, method, target, path, query, minor_version,
  headers, content_length, chunked, keep_alive, expect_continue, upgrade,
  is_head, user_data, resp}`. The string/header views are zero-copy and
  valid only until the callback that received them returns; `headers` is
  cleared after `on_request`. Scalars and `resp` stay valid while the
  request is active.
- `Response_Handle` — writer token valid on the loop thread until
  `response_end` or the abort/close callback. For async replies copy the
  handle and schedule work on the loop with `loop_defer(server_loop(srv), ...)`.
- `Response_Error :: enum {None, Invalid, Closed, Backpressure, Out_Of_Memory}`.
- `response_write` returns the bytes accepted. On `.Backpressure`, wait
  for `on_writable` and retry `data[written:]`; large streamed responses
  are bounded by `max_pending_bytes` plus the loop's backpressure queue.
- `response_send_file(resp, path, req_headers, opts)` streams a regular file
  with kernel zero-copy `sendfile` and `TCP_CORK`/`TCP_NOPUSH` (constant
  memory per download, automatic resume on `on_writable`, clean keep-alive
  and file close on abort). `Send_File_Options` controls `content_type`,
  `max_chunk_bytes` (default 1 MiB), `enable_range`, `enable_etag`,
  `cache_control` and `content_disposition`. It handles `ETag` +
  `If-None-Match` (`304`), single byte ranges (`206`/`416`) with `If-Range`,
  HEAD, and auto-detects `Content-Type`. `mime_type_for_path(path)` returns
  the extension mapping; `resolve_safe_path(root_dir, url_path, allocator)`
  percent-decodes and rejects traversal, NUL bytes and backslashes, returning
  an allocator-owned path.
- `Router` / `Route` / `Route_Result`, `router_init`, `router_destroy`,
  `router_add(r, method, pattern, handler)`, `route_match`. Exact path
  matches win over `/prefix/*` wildcards; a HEAD request falls back to a
  GET route; wrong method returns 405 with `Allow`.
- `Upgrade_Hooks{user_data, on_upgrade, on_data, on_writable, on_end,
  on_close}`. If `on_upgrade` returns true, the HTTP parser stops and later
  socket events go to the hooks.
- `response_take_over(h, ctx) -> (sock, rest, ok)`: hands the connection of a
  request to other code (see "Taking over a connection").
- Limits: a head over `max_head_bytes` returns 431 and closes; invalid or
  too many headers return 400; a Content-Length or chunked body over
  `max_body_bytes` returns 413. A body is delivered in pieces through
  `on_body(data, last)`; an empty framed body produces one `(empty, true)`.
  `Expect: 100-continue` is answered after `on_request` unless the handler
  already started a response.

## Graceful stop

`server_drain(&s)` is safe from any thread. On the loop thread it takes the
clients that already wait in the listener's kernel queue, then closes the
listener. A connection with no request in progress is closed at once. A
connection with a request in progress finishes it: an answer whose head is not
sent yet says `Connection: close`, and the connection ends after the answer.
Pipelined requests behind it are not started. `server_run` returns `.None` when
the last connection is gone, or the first error of the accept.

- A client that connected but has sent nothing yet is closed at the next timer
  tick (up to 4 s), because its first request may still be on its way.
- The connection ends with a FIN, as after any `Connection: close`. The loop
  closes the socket when the client closes too.
- Upgraded connections are left alone; `server_stop` ends them.
- A connection that was taken over (see below) is not an HTTP connection any
  more. The drain does not close it and does not wait for it. See "Who waits
  for whom".
- `server_stop` is still the hard stop. After a drain it closes what is left,
  and `on_aborted` fires once for each unfinished request.
- The cost on the request path is one test of `Conn_State.draining` where
  `fill_request` sets `close_after`. The flag shares a cache line with `seq`,
  which that function already loads.

## Taking over a connection

`response_take_over(h, ctx)` gives the socket of a request to other code, for
example a WebSocket server on the same loop (`adopt` in `onaz:net/ws/server`).
The decision is made after the handler ran, so it can look at the route, the
headers and its own state first. A request that is not taken is answered as
usual.

    sock, rest, ok := server.response_take_over(req.resp, ws.upgrade_context(hub))

- The HTTP server forgets the connection: it leaves `server_connection_count`,
  its state and its timers are gone, and the socket stays open. Later events go
  to `ctx`. `ctx` is a `loop.Context` that must stay alive until the socket
  closes. Its extension is cleared for the new owner (`loop.rebind`).
- `rest` holds the bytes that came after the request head. They are mutable,
  so a codec may unmask them in place. A request that follows an upgrade
  request is not an HTTP request any more: it is part of `rest`.
- In `on_request` the call works for a request with an `Upgrade` header
  (`req.upgrade`). `rest` is the tail of the receive buffer, and `req.headers`
  stay valid until `on_request` returns, so the new owner can read them.
- Later, while the answer is still due (for example after `loop_defer`), the
  call works for any request. `rest` is what the server kept for the
  connection. The headers are gone by then: copy what you need before.
- `rest` is valid until the next take-over of this server. When the head came
  in several packets, the headers live in the head buffer, which the server keeps
  for the same time.
- `ok` is `false`, and nothing changes, when the answer has started (status
  line or any body byte sent), the body is not read to its end, the client
  half-closed, or the connection is shutting down. In `on_request`, `ok` is also
  `false` when the request has no `Upgrade` header, or when it is a pipelined
  request that waited behind a slower one and new bytes arrived in the same
  read. Answer such a request as HTTP.
- Do not call `response_*` for the request after a successful take-over.

Cost: the receive path passes one slice more to the head handler and stores it
only for requests with an `Upgrade` header. The callbacks find their `Server`
from the `Loop` by address (`lp` is the first field of `Server`) instead of
reading `Loop.user_data`. So `Loop.user_data` is free for the application or a
second server, such as the WebSocket server hub.

### Who waits for whom

- `server_drain` ends the HTTP connections. A taken connection is not one of
  them: it is neither closed nor waited for.
- `server_run` returns when the loop has no live socket. So after a drain it
  still runs while a taken connection is open. The new owner ends its
  connections. For WebSockets call `close_all(ws, 1001, "going away")` at the
  same time as `server_drain`. Clients that do not answer the close frame are
  closed after `close_timeout_secs`.
- `server_stop` is the hard stop of the loop. Destroy the WebSocket server
  (`server_destroy(ws)`) before `server_destroy` of this server.

## Unix sockets

Open the socket file with `loop.unix_open(path, mode)`, call
`server_listen_unix(&s, &listener)` instead of `server_listen`, and call
`loop.unix_close(&listener)` after `server_destroy`. On Linux several servers,
one per thread, may listen on one listener. `server_local_port` returns
`.Invalid` for such a server. See "Shared Unix listeners" in the
`onaz:net/loop` README.

## Example

`example/main.odin` starts four loop threads on the same endpoint with
`SO_REUSEPORT`, serves one route through `response_send` and the same body
through the low-level writer, and fetches both with `onaz:net/http`. It
needs no external network or files:

    odin run lib/net/http/server/example -collection:onaz=lib

```odin
import "core:net"
import server "onaz:net/http/server"

hello :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = server.response_send(req.resp, 200, transmute([]u8)string("hello"))
}

main :: proc() {
	router: server.Router
	defer server.router_destroy(&router)
	_ = server.router_add(&router, "GET", "/hello", server.Handler{on_request = hello})
	ep := server.Endpoint{address = net.IP4_Loopback, port = 8080}
	_ = server.serve(ep, server.Server_Options{router = &router, reuse_port = true})
}
```

## Files

| File | Purpose |
| --- | --- |
| types.odin | Public options, handler/request/upgrade types, defaults and the Server struct |
| server.odin | Server lifecycle, listen/run/stop, multi-core serve wrapper |
| connection.odin | Small persistent Conn_State, pooled Conn_Extra, loop callbacks, connection list, timers, close/abort |
| drain.odin | `server_drain`: graceful stop, and the close of what is left on a hard stop |
| take_over.odin | `response_take_over`: gives a connection to other code, keeps the head buffer until the hand-over ends |
| input.odin | In-place request head/body state machine, pipelining, chunked decoding, 100-continue, routing dispatch |
| response.odin | Corked response writer, Content-Length/chunked framing, pending buffer and backpressure |
| response_head.odin | Response header storage and single-write head/head+body assembly |
| response_direct.odin | Fixed-size stores for the direct answer: ready status lines, digits and chunk copies without libc calls |
| send_file.odin | Zero-copy `response_send_file` streaming, File_Stream state, cork and resume |
| send_file_path.odin | MIME detection, safe path resolution, ETag/range parsing and formatting |
| clock_linux.odin, clock_other.odin | Wall-clock seconds for the cached Date header (vDSO via libc on Linux) |
| date.odin | Cached IMF-fixdate formatting, refreshed once per receive batch |
| router.odin | Exact and wildcard route table, HEAD fallback, 404/405 Allow |
| http_util.odin | Date/status formatting, header token helpers, bounded dynamic appends, overlap move |
| example/main.odin | Multi-thread SO_REUSEPORT example using high- and low-level response APIs |
| server_test.odin, features_test.odin, timeout_test.odin, body_timeout_test.odin, test_support.odin | Loopback TCP tests and raw test client |
| drain_test.odin | Graceful stop: idle, slow upload, pipelined, large answer, queued clients, hard stop after a drain |
| take_over_test.odin | Take-over: rest bytes, head cut at every byte, refusals, later take-over, no timer left, drain |
| send_file_test.odin | sendfile streaming, ranges, ETag/If-Range, path safety and abort fd tests |
| ../../tools/bench_http_server/main.odin | Keep-alive throughput and idle RSS benchmark |

## Tests

Linux loopback tests (real TCP) cover:

- GET, HEAD and POST with Content-Length and chunked bodies, chunked response;
- pipelined requests in one read, including a request after a chunked body;
- keep-alive reuse and Connection: close;
- a request head split byte by byte;
- oversized head (431), oversized Content-Length and chunked body (413);
- slowloris header timeout (408) and idle keep-alive timeout;
- stalled request bodies (408 or close), slow uploads and late answers;
- Expect: 100-continue;
- delayed async response through `loop_defer`;
- client disconnect mid-response and mid-body, and rejected bodies
  (`on_aborted`);
- router exact/wildcard, 404/405 Allow, HEAD fallback;
- large fixed-length and chunked streamed responses with `on_writable` resume;
- `response_send_file`: multi-megabyte 200 streaming with SHA-256 and byte
  match, keep-alive reuse, HEAD, 304 ETag, 206 byte ranges, If-Range, 416,
  traversal-safe path resolution, early-abort fd cleanup and zero leaks;
- Upgrade hook handoff and subsequent data forwarding;
- `response_take_over`: bytes behind the head, the head cut at every byte, a
  late take-over, refusal after the answer started, no timer on the taken
  socket, and a drain that does not wait for it;
- 1,000 concurrent connections;
- custom allocator tracking with zero leaks.

    odin test lib/net/http/server -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

## Benchmark

    odin run tools/bench_http_server -collection:onaz=lib -o:speed

It runs a "hello" GET with keep-alive at 1, 100 and 1,000 connections, with
pipeline depth 1 and 16, using client sockets on `onaz:net/loop`. It also
reports RSS per idle keep-alive connection; both server and client endpoints
live in the benchmark process. The loop eagerly reserves `max_backpressure`
queue bytes per accepted connection, so `max_backpressure` directly affects
idle memory (a lazy per-connection queue in `net/loop` would lower it further
without changing this package).

## References

Design ideas follow uWebSockets (`HttpContext`, `HttpResponse`,
`HttpParser`) and uSockets, both Apache-2.0: parsing in the shared receive
buffer, a small bounded fallback buffer for split heads, a per-loop cork
buffer, bounded backpressure, async response handles, 4-second timeout
granularity and `SO_REUSEPORT`. This is an independent Odin implementation
on `onaz:net/loop` and `onaz:net/http/parse`.
