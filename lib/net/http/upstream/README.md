# onaz:net/http/upstream

An HTTP/1.1 client that lives on one `onaz:net/loop` event loop. It keeps
connections and reuses them, and it hands the answer on in pieces, so a
proxy can pass a body on without holding it in memory. It is the base for
a later ono proxy.

Import it as `import "onaz:net/http/upstream"` with `-collection:onaz=lib`.

## Quick use

```odin
c: upstream.Client // Keep it at one address. Destroy it before the loop.
err := upstream.client_init(&c, &l, {"http://127.0.0.1:3000"}, {})
defer upstream.client_destroy(&c)

x := upstream.Exchange {
	method = "GET", path = "/items?id=7",
	on_head = got_head, on_body = got_body, on_end = got_end,
}
err = upstream.start(&c, &x) // Then run the loop. on_end tells the result.
```

## API

- `client_init(c, l, targets, options, allocator) -> Error`, `client_destroy(c)`, `client_close_idle(c)`, `client_stats(c)`, `validate_targets(targets, allocator) -> Error`.
- `start(c, x, target := -1) -> Error`. `-1` lets the client choose the target.
- `send_body(x, data, last) -> (sent_all, err)`, `pause(x)`, `resume(x)`, `abort(x)`.
- Targets: `http://127.0.0.1:3000`, `http://[::1]:80`, `unix:/path`, or `http://name:port`
  (the name is resolved once, at init). `https` returns `.Unsupported_Scheme`.
- `Exchange` fields you set: `method`, `path`, `headers`, `has_body`, `body_bytes`
  (`nil` with a body means chunked), `on_head`, `on_head_done`, `on_body`, `on_end`,
  `on_writable`, `data`. Keep the exchange at one address from `start` until `on_end` has run.

## Rules of use

- Every callback runs on the loop thread. Each may call `abort`, `start` or `client_destroy`.
- Errors that `start` can see at once are returned (`.Invalid`, `.Bad_Target`, ...).
  Every error after `start` accepted the exchange comes through `on_end(x, err)`, on the next
  turn of the loop, never inside a call of this API.
- `on_end` is called exactly once. After `abort` no callback runs.
- Head strings from `on_head` stay valid until `on_head_done` runs (when the answer is not
  finished in the read that brought the head) or until `on_end` runs when it is finished in
  that read. Copy or send them by then; after that read they may point at reused memory.
- `send_body` takes all of `data`. If `sent_all` is `false`, send no more until
  `on_writable`, which is called once for each such return. A piece is at most `MAX_PIECE`
  (1 MiB); a bigger one gets `.Too_Large` and the exchange stays alive.
- `.Aborted` from `send_body` means the target answered first: stop sending and read the answer.
- `pause` stops reading the answer (the socket is paused in the loop, so the kernel
  slows the target). `resume` goes on. A paused exchange has no answer timer.
- `Closed` means the target closed too early, or the client was destroyed.
- The loop must give each socket at least `CONN_EXT_BYTES` of extension
  (`loop_init(&l, n, max_ext_size)` with `max_ext_size >= 32`, the default 64 is fine).
  `client_init` returns `.Invalid` otherwise.

## Options

Zero takes the default. A negative number turns a limit off.

| Field | Default | Meaning |
| --- | --- | --- |
| `connect_timeout_ms` | 5000 | From `start` until the request is on a connection (waiting counts). |
| `answer_timeout_ms` | 30000 | Longest silence while the target owes bytes. |
| `idle_seconds` | 30 | A kept connection closes after this time, up to 4 s later (loop tick). |
| `max_idle` | 16 | Kept connections for each target. |
| `max_connections` | 256 | Open connections for each target. More exchanges wait in order. |
| `max_head_bytes` | 65536 | Longest answer head. |
| `max_waiting` | 1024 | Exchanges that may wait at the limit; more get `.Too_Many_Connections`. |

Several targets take turns by fewest open exchanges. A target that fails to
connect is left out for `DOWN_MS` (5 s), unless all of them fail.

## Safety against request smuggling

- The head is written new from the given parts. The client writes exactly one of
  `Content-Length` or `Transfer-Encoding: chunked` itself.
- `Connection`, `Keep-Alive`, `Proxy-Connection`, `TE`, `Trailer`, `Transfer-Encoding`,
  `Upgrade` and `Content-Length` are not copied, nor any header that `Connection` names.
- CR, LF, NUL, or a space where it does not belong, in the method, path or a header,
  is refused with `.Invalid` before anything is sent.
- `Host` is never dropped, not even when `Connection` names it.
- Length plus chunks, two different lengths, a broken chunk or a bad head ends the
  exchange with `.Bad_Answer` and the connection is closed. So does any
  `Transfer-Encoding` that is not exactly one `chunked` (over all its lines), because the
  client never sends `TE`.

## Answers and reuse

- 1xx answers before the real one are skipped. 204, 304 and HEAD answers have no body.
- An answer without a length ends with the connection. HTTP/1.0, `Connection: close`
  and any case of header names work.
- Bytes after a complete answer, or an answer before the request body is complete, mean
  the connection is not reused. (An early answer is still passed on and sending stops.)
- A kept connection that turns out stale is replaced once, invisibly, only if no answer
  byte arrived and either nothing was sent, or the method is GET, HEAD, OPTIONS, PUT or
  DELETE and the body was not started.

## Memory

Measured with `bench/` (`mem`), 2000 quiet kept connections to one target, Linux:

| Part | Per connection |
| --- | --- |
| Loop slot with a 32-byte `Conn` extension | 96 bytes |
| Client heap (one 8-byte entry in the idle list) | 8.3 bytes |
| Heap per exchange on a kept connection | 0 (tested with a tracking allocator) |

Heap is used only for a fragmented answer head, for body pieces taken before a connection
is ready, and for the lists of the client. The kernel buffers of the socket come on top.
Test: a 100 MB answer to a slow receiver peaks about 3.4 MiB above the base process size.

## Speed

`bench/main.odin` runs this client on one loop against the `net/http/server` engine on another
thread (a 21-byte answer, Linux, shared PC, so only a hint):

| Open exchanges | Exchanges/s | Client CPU/exchange | Engine CPU/exchange |
| --- | --- | --- | --- |
| 1 | 50,000 | 10.8 µs | 10.1 µs |
| 64 | 189,000 | 5.2 µs | 5.1 µs |

Run: `odin run lib/net/http/upstream/bench -collection:onaz=lib -o:speed` (add `-- mem` for memory).

## Files

| File | Content |
| --- | --- |
| types.odin | `Error`, `Options`, `Exchange`, internal records |
| client.odin | `client_init`, `client_destroy`, callbacks into the caller, deferred queue |
| exchange.odin | `start`, `abort`, `pause`, `resume`, timers, retry |
| pool.odin | Kept connections, waiting queue, target choice, connect |
| events.odin | Loop callbacks (`on_open`, `on_data`, `on_end`, ...) |
| send.odin | Request writing and `send_body` |
| response.odin | Answer head, framing and body steps |
| request.odin | Request checks and head writer |
| target.odin, validate.odin | Target parsing, name resolve, target choice; startup check of targets |
| *_test.odin | A scripted fake target on the same loop, and the tests below |
| bench/ | Speed and memory program |

## Tests

A fake target sends one byte at a time, closes at every position, sends too much, never
answers, answers early, drops kept connections and refuses connects. The tests cover: keep-alive
reuse, 24 answer shapes, chunked and length bodies with backpressure, stale-connection
retry rules, head building and refusals, waiting order and limits, idle close, two targets,
abort/start/destroy inside callbacks, a Unix socket target (Linux), 10,000 exchanges over
few connections with exact bodies, and a 100 MB answer to a slow receiver.

Run the tests with the repository's flags (`odin test lib/net/http/upstream ...`), and
`-sanitize:address` once more. The package also compiles for `windows_amd64` and `darwin_arm64`.
