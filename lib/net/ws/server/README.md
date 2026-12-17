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
  the two halves of `listen`. One Server per Loop: the first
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

Writes produced while one received chunk is processed (echo replies,
pongs, close replies) are accumulated in a per-connection send batch
and handed to the loop once at the chunk boundary (or at a 16 KiB
threshold), with large payloads scattered from the receive buffer
without copying the payload. A server connection's larger optional
state (codec, handshake/client buffers, send buffers, subscriptions)
lives in `Conn_Ext` and is released after the handshake when nothing
in it is live, so idle plain server connections keep only the small
`Conn` core and allocate the extension and codec lazily on the next
data or send.

## Files

- `types.odin` — options, handlers, Conn/Server/Topic types, error mapping.
- `conn.odin` — shared loop hooks, feed processing, timers, cleanup.
- `send.odin` — encoding, overflow buffering, send/end API.
- `server.odin` — listener, upgrade handshake, upgrade_socket.
- `pubsub.odin` — flat topics, shared-frame publish queueing, post-hook drain.
- `client.odin` — async connect/connect_url, client handshake.
- `hub.odin` — per-loop post-hook hub and connection reaping.
- `server_test.odin`, `blocking_test.odin` — loopback tests incl.
  the blocking `onaz:net/ws` client against this server.
- `example/main.odin` — loopback echo plus an in-memory codec round trip.
- `tools/bench_ws_server/main.odin` (repo root) — echo/pub-sub/RSS bench.

## Tests

```sh
odin test net/ws/server -collection:onaz=. -vet -vet-style -vet-semicolon \
  -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run net/ws/server/example -collection:onaz=.
odin run tools/bench_ws_server -collection:onaz=. -o:speed
```

Covered over real loopback TCP: server↔async-client echo text and
binary with and without permessage-deflate (shared compressor),
fragmented messages both ways (including a code point split across
fragments), ping/pong both ways, the close handshake initiated by
either side, oversized → 1009, invalid UTF-8 → 1007, backpressure
drop and close (1013), pub/sub fan-out to 1,000 subscribers, idle
timeout, `upgrade_socket` over a socket pair, and the blocking
client (with deflate) against this server. 0 leaks.

## Credits

- RFC 6455 / RFC 7692 (IETF) — protocol rules and close codes.
- uWebSockets (Apache-2.0) — in-place parse/unmask, drop-on-
  backpressure, flat topic store with iteration-boundary drain,
  shared/dedicated deflate design (items 22–25 of the S1 netref
  report, read as untrusted reference only).
- `onaz:net/ws/codec` (this repo) — frame/deflate/handshake codec;
  `onaz:net/loop` — epoll/IOCP readiness loop; `onaz:net/http/parse`
  — zero-copy head parser.