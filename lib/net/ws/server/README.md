# onaz:net/ws/server

Async WebSocket server and client on `onaz:net/loop`, built on the
pure `onaz:net/ws/codec` (RFC 6455 + RFC 7692 permessage-deflate).
Both roles share one connection core: in-place unmasking of the
loop's receive buffer, zero-copy whole-frame `on_message`, auto
pong, close handshake with timeout, idle timeout with optional
ping, backpressure with drop-or-close, deflate (shared or dedicated
compressor), and — server side — flat pub/sub batched through the
loop post hook. The client in this package is the async `connect`;
the blocking client remains `onaz:net/ws`.

Design follows uWebSockets (see Credits): frames parsed in place in
the shared receive buffer, whole frames delivered zero-copy,
fragment spill copied into bounded per-connection buffers, sends
dropped above `maxBackpressure` (or closing when configured), a
flat topic map whose deliveries commit at loop-iteration
boundaries, and shared-vs-dedicated permessage-deflate compressors
(uWebSockets items 22–25 of the S1 netref report).

## API in two tiers

High level (one call does the common job):

- `listen(loop, endpoint, opts, allocator) -> (^Server, Error)` —
  start a WebSocket server on a resolved endpoint (port 0 =
  ephemeral; read it with `server_local_port`).
- `connect(loop, endpoint, host, path, opts, allocator) -> (^Conn, Error)`
  — start an async `ws://` client connection to a caller-resolved
  `net.Endpoint`. The endpoint is resolved by the caller (for
  example with `onaz:net/dns`'s `resolve` off the loop thread; its
  `Query` state machine can also drive resolution without blocking
  I/O, but feeding it needs a UDP transport, so this package takes
  the resolved endpoint and documents that choice).
- `connect_url(loop, url, endpoint, opts, allocator)` — parse a
  `ws://` URL for Host/path and connect to the resolved endpoint.
  `wss://` is `Error.Unsupported`.
- `send_text(c, s)`, `send_binary(c, b)` — `(Send_Result, Error)`;
  `Send_Result.Dropped` reports a backpressure drop.
- `end(c, code = 1000, reason = "")` — start the close handshake
  (the peer's reply or the close timeout ends it); `terminate(c)`
  closes the socket immediately.
- `subscribe(c, topic)` / `unsubscribe(c, topic)` and
  `publish(c, topic, msg)`, `publish_binary`, `server_publish`,
  `server_publish_binary` — flat pub/sub; deliveries are batched
  and sent from the loop post hook. Each publication encodes its frame
  once into a shared buffer and every subscriber queue holds a
  reference, so fan-out builds the frame once and writes it per
  subscriber as one corked batch per drain.
- `server_destroy(srv)` — close listener and connections, restore
  the loop post hook/user_data, free everything. Call before
  `loop_destroy`.

```odin
import "core:net"
import loop "onaz:net/loop"
import wsx "onaz:net/ws/server"

echo :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_, _ = wsx.send_text(c, transmute(string)data)
}

l: loop.Loop
loop.loop_init(&l, 4096, size_of(rawptr))
defer loop.loop_destroy(&l)
srv, _ := wsx.listen(&l, net.Endpoint{address = net.IP4_Loopback},
	wsx.Server_Options{handlers = wsx.Handlers{on_message = echo}})
defer wsx.server_destroy(srv)
port, _ := wsx.server_local_port(srv)
cli, _ := wsx.connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port},
	"127.0.0.1", "/echo", wsx.Client_Options{
		handlers = wsx.Handlers{on_open = send_hello, on_message = log_it},
	})
loop.loop_run(&l)
```

Low level (compose your own path):

- `server_init(loop, opts, allocator)` + `server_listen(srv, ep)` —
  the two halves of `listen` (a `Server` that is never given a listener
  serves `adopt` only). One Server per Loop: the first
  ws_server user on a loop installs a hub (loop post hook +
  `user_data`, previous values chained and restored on destroy)
  that drains publications and reaps closed connections.
  The loop must be initialised with `max_ext_size >= 8`.
- `upgrade_socket(loop, s, head_bytes)` — upgrade a socket adopted
  with `upgrade_context(srv)` from raw head bytes a hosting HTTP
  server already consumed (head plus any following frame bytes).
  Decoupled: no HTTP server types involved.
- `upgrade_socket_headers(loop, s, headers []http/parse.Header, leftover)`
  — the same from parsed headers; writes no HTTP error itself.
- `upgrade_context(srv) -> ^loop.Context` — context to adopt
  upgrade sockets with; such sockets also auto-upgrade when their
  buffered head completes.
- `request_check(headers, method, minor_version) -> Upgrade_Check`,
  `adopt(srv, sock, headers, rest, opts) -> (^Conn, Error)` and
  `close_all(srv, code, reason)` — WebSocket routes on the loop of an HTTP
  server (see "Sharing a loop with the HTTP server").
- `send_fragment(c, kind, data, fin)` — fragmented sends ( never
  compressed; text validated across fragments).
- `send_ping(c, payload)`, `buffered_amount(c)`, `conn_socket(c)`,
  `conn_is_open(c)`, `selected_subprotocol(c)`,
  `subscriber_count(srv, topic)`, `server_socket(srv)`.
- `conn_from_socket(loop, s)`, `loop_hub` internals in hub.odin.

## Options and semantics

`Server_Options` / `Client_Options` (zero values take defaults):

- `max_payload` — reassembled message cap (0 = 16 MiB). Over → 1009.
- `max_backpressure` — 0 = 64 KiB default, -1 = unlimited, >0 = cap.
  It sizes both the net/loop queue and the drop threshold:
  `buffered_amount` is exact — net/loop `queued_bytes` (queue plus
  cork) plus this package's overflow buffer. A send
  finding the amount already above the cap returns
  `Send_Result.Dropped`, or closes with 1013 when
  `close_on_backpressure_limit` is set. `Handlers.on_drain` fires
  when the overflow empties after a drain.
- `idle_timeout_secs` — re-armed on received data; on expiry the
  connection ends with 1001. With `ping_on_idle`, the first idle
  expiry sends a Ping and a second consecutive one closes.
  net/loop timers round up to the 4-second sweep tick.
- `close_timeout_secs` — bounds `end` (default 5, same tick note).
- `handshake_max_bytes` — bounded per-connection head buffer
  (default 16 KiB, max 256 KiB); a split head accumulates there.
- `permessage_deflate`, `deflate_caps`, `shared_compressor` —
  negotiate RFC 7692. `shared_compressor` forces
  `server_no_context_takeover` (the shared, reset-per-message
  compressor); otherwise takeover is negotiated per connection.
- `subprotocols` — server picks the first offered token it lists;
  client offer list (cloned at connect).
- `handlers` — `on_open`, `on_message`, `on_close` (exactly once:
  peer code, 1002/1007/1009/1013 on protocol failure, 1006 when
  the transport dies without a Close frame), `on_pong`, `on_drain`,
  plus `user_data`. Handler slices are valid only during the call.

Message data for whole unfragmented frames slices the loop receive
buffer (unmasked in place, zero-copy); fragmented/compressed
messages slice codec-owned assembly storage. Copy to retain.

Answers produced while one received chunk is processed (echo replies,
pongs, close replies) are gathered in one 32 KiB batch per loop and
written once when the chunk is done. A frame of 16 KiB or more is not
copied: its header goes into the loop's cork and the payload follows in
the same send.

## What a connection holds

A frame that arrived whole is unmasked, checked and delivered from the
loop's receive buffer. It needs no codec. A connection gets a codec only
for a frame that is split, fragmented or compressed, and gives it back
when the message is complete (the loop keeps one spare). `Conn_Ext`
exists only while something in it is in use, so a quiet connection is the
`Conn` alone, before and after traffic.

The batch, the encode scratch and the spare codec belong to the loop.

Heap bytes for one quiet connection, 10,000 open
(`tools/bench_ws_server`, `mem:` cases):

| Connection | Heap bytes |
| --- | --- |
| plain, new or after traffic | 117 |
| with one subscription | about 362 |
| permessage-deflate, new | about 309 |
| permessage-deflate, used, `shared_compressor` | about 1,508 |
| permessage-deflate, used, its own compressor | about 730,000 |

The last line is the price of context takeover: the compressor of
`core:compress/deflate` keeps that much for each connection. Use
`shared_compressor` when memory matters. It makes the loop compress
every message with one compressor, and the inflate buffers are shared by
all connections in both modes.

## Sharing a loop with the HTTP server

One loop can run an `onaz:net/http/server` and one WebSocket `Server` that has
no listener. The HTTP server accepts every connection. The application decides,
in `on_request`, which requests become WebSockets:

    hub, _ := ws.server_init(server.server_loop(&http), ws.Server_Options{})
    // in on_request:
    switch ws.request_check(req.headers, req.method, req.minor_version) {
    case .Ok:
        sock, rest, ok := server.response_take_over(req.resp, ws.upgrade_context(hub))
        if ok {
            conn, err := ws.adopt(hub, sock, req.headers, rest, ws.Adopt_Options{
                handlers = chat_handlers, user_data = room,
            })
        }
    case .Not_Upgrade:   // a normal request: answer it
    case .Wrong_Version: // answer 426 with `Sec-WebSocket-Version: 13`
    case .Bad:           // answer 400
    }

- `request_check` changes nothing and does not allocate. Call it before the
  take-over, so a refused request still gets a normal HTTP answer.
- `adopt` checks the headers again, sends the 101, calls `on_open` and feeds
  `rest` (the first frames, mutable) to the codec. `headers` and `rest` are
  read during the call only.
- `Adopt_Options` are per connection. A zero value means the server's setting:
  `handlers` (all zero), `max_payload`, `max_backpressure` (-1 = no limit),
  `idle_timeout_secs`. `protocol` is the only subprotocol of the route, and
  `extra_headers` go into the 101 (names `Upgrade`, `Connection` and
  `Sec-WebSocket-*` are refused). `user_data` is stored in `Conn.user_data`
  before `on_open`, so the handler can find the route's data.
- Different routes may use different `Adopt_Options` on one `Server`. Distinct
  handler tables are kept once per server, so a connection costs one pointer.
- Errors: `.Invalid` means nothing was done and the socket is untouched (bad
  options, wrong context, destroyed server). Any other error means the
  connection is closed. `.Closed` means `on_open` or the first frames closed
  it; `on_close` ran. For a failed handshake `on_close` runs with 1002.
- `Conn.user_data` is the application's pointer. The library never reads it.

Who waits for whom:

- `server_drain` of the HTTP server ends its own connections only. A taken
  connection is neither closed nor counted by it.
- The loop (`server_run`) returns when its last socket is gone, WebSockets
  included. So close them yourself: call `close_all(hub, 1001, "going away")` on
  the loop thread together with `server_drain`.
  `close_all` sends a Close frame to every connection and returns. A client that
  does not answer is closed after `close_timeout_secs` (rounded up to the
  4-second timer tick). Connections that did not finish a handshake are closed
  at once.
- `server_stop` is the hard stop. Call `server_destroy(hub)` before
  `server_destroy` of the HTTP server: it closes the connections and gives the
  loop back its `post` and `user_data`.

The hub of this package lives in `Loop.user_data` and uses `Loop.post`. The HTTP
server leaves both free, so the two do not collide.

Memory of a quiet adopted connection (10,000 measured): the `Conn` core of 104
bytes plus its (amortised) entry in the connection list, about 117 bytes of
heap, and the loop slot of 128 bytes (the same slot an HTTP connection has).
The HTTP state is gone and there is no `Conn_Ext`.

## Files

- `types.odin` — options, handlers, Conn/Server/Topic types, error mapping.
- `adopt.odin` — `request_check`, `adopt`, `close_all`: WebSocket routes on the loop of an HTTP server.
- `conn.odin` — shared loop hooks, feed processing, timers, cleanup.
- `send.odin` — encoding, overflow buffering, send/end API.
- `buffers.odin` — what the loop shares: the batch, the scratch, the spare codec,
  the compressor and the inflate buffers.
- `server.odin` — listener, upgrade handshake, upgrade_socket.
- `pubsub.odin` — flat topics, shared-frame publish queueing, post-hook drain.
- `lists.odin` — the indexed lists behind them: clients, the topic hash
  table, subscription records and geometric growth, all constant-time
  to join and leave.
- `client.odin` — async connect/connect_url, client handshake.
- `hub.odin` — per-loop post-hook hub and connection reaping.
- `buffers_test.odin` — frames cut at every byte, batch overflow and large frames,
  shared and dedicated compressor.
- `server_test.odin`, `blocking_test.odin` — loopback tests incl.
  the blocking `onaz:net/ws` client against this server.
- `adopt_test.odin`, `adopt_edge_test.odin`, `adopt_support_test.odin`,
  `adopt_memory_linux_test.odin` — HTTP and WebSocket on one loop and one port
  over real sockets (the HTTP server is a test-only import).
- `example/main.odin` — loopback echo plus an in-memory codec round trip.
- `tools/bench_ws_server` (repo root) — echo, compressed echo, publish and
  memory bench, one case for each line of output.

## Tests

```sh
odin test lib/net/ws/server -collection:onaz=lib -vet -vet-style -vet-semicolon \
  -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run lib/net/ws/server/example -collection:onaz=lib
odin run tools/bench_ws_server -collection:onaz=lib -o:speed -lto:thin -min-link-libs
```

Covered over real loopback TCP: server↔async-client echo text and
binary with and without permessage-deflate (shared compressor),
fragmented messages both ways (including a code point split across
fragments), ping/pong both ways, the close handshake initiated by
either side, oversized → 1009, invalid UTF-8 → 1007, backpressure
drop and close (1013), pub/sub fan-out to 1,000 subscribers, idle
timeout, `upgrade_socket` over a socket pair, and the blocking
client (with deflate) against this server. 0 leaks.

`adopt` is tested with an HTTP server on the same loop and port: an upgrade
after the handler decided, a refused upgrade answered as HTTP, first frames in
the head packet, head and frames cut at every byte, a pipelined request after
the head (it is frame data), HTTP and WebSocket traffic at the same time,
publish to adopted connections, close in both directions, a client that does
not answer the close, a client that vanishes, a close inside `on_open`, a drain
with an open WebSocket, route protocol, extra headers and payload limit, and the
memory of 10,000 quiet connections.

## Credits

- RFC 6455 / RFC 7692 (IETF) — protocol rules and close codes.
- uWebSockets (Apache-2.0) — in-place parse/unmask, drop-on-
  backpressure, flat topic store with iteration-boundary drain,
  shared/dedicated deflate design (items 22–25 of the S1 netref
  report, read as untrusted reference only).
- `onaz:net/ws/codec` (this repo) — frame/deflate/handshake codec;
  `onaz:net/loop` — epoll/IOCP readiness loop; `onaz:net/http/parse`
  — zero-copy head parser.