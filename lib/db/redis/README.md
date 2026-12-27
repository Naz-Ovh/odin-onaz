# onaz:db/redis — sans-I/O Redis/Valkey client

Pure-Odin Redis / Valkey client with one sans-I/O RESP2/RESP3 protocol
core serving a blocking `core:net` driver and an async `onaz:net/loop`
driver. The core files import no `core:net`, `core:os` or OS API.

## Architecture

```
driver_blocking.odin  (core:net + optional onaz:crypto/tls)
driver_loop.odin      (onaz:net/loop)
        │
        ▼
resp.odin (SIMD parsing into flat Node tape)   encode.odin (multibulk encoder)
types.odin (Error, Value_Kind, Node, Reply, Owned_Reply, helpers)
pool.odin (lock-free fixed-slot LIFO connection pool policy)
```

- `types.odin`: error enum, RESP2/RESP3 value kinds, borrowed `Node` tape
  and `Reply`, parser `Limits`, `Owned_Reply` plus `reply_clone` /
  `reply_destroy` / `replies_destroy`, and typed root accessors.
- `resp.odin`: portable `core:simd` `\r` line scanner with scalar fallback,
  inline decimal integer parsing, full RESP2 (`+ - : $ *`) and RESP3
  (`_ # , ( ! = % ~ | >`) support. `Node.str_val` borrows the input buffer
  zero-copy; aggregate children are contiguous tape ranges and nested
  frames parse incrementally with `.Need_More` on partial TCP input.
- `encode.odin`: allocation-free RESP multibulk command encoder with a
  2-digit table, appending into the caller's reusable buffer. Exposes
  `encode_cmd` and `encode_cmd_bytes`; existing buffer contents are kept so
  commands can be pipelined before one write.
- `pool.odin`: lock-free per-loop pool policy with fixed arrays, LIFO idle
  stack, FIFO waiters, generational handles, lifetime jitter, idle/lifetime
  sweep and reserve slots. All time is passed as `now_ms: i64`; checkout and
  return allocate nothing.
- `socket_blocking.odin`: the blocking driver's socket reads and writes,
  `timeout_ms` and dead connections.
- `driver_blocking.odin`: thin blocking `Conn` over 16 KiB read and 4 KiB
  write buffers (grow and shrink back) with TLS 1.3 support through
  `onaz:crypto/tls`. Startup authenticates, sends `HELLO 3` when requested
  and selects the database. Provides `do_cmd`, `pipeline_begin` /
  `pipeline_cmd` / `pipeline_exec` / `pipeline`, and typed helpers for
  strings, keys, lists, hashes, sets, sorted sets, pub/sub, streams and
  transactions.
- `driver_loop.odin`: async `Async_Conn` over `onaz:net/loop` using the same
  parser and encoder. `async_connect` resolves the endpoint and runs the
  same startup sequence; `async_send_cmd` queues commands and owned replies
  arrive on `Async_Callbacks.on_reply` (caller calls `reply_destroy`).
  `async_close` closes the socket once; `async_destroy` frees buffers.

## Usage sketch

```odin
import r "onaz:db/redis"

c: r.Conn
if err := r.connect(&c, r.Connect_Options{host = "127.0.0.1", port = 6379}); err != .None {
	return
}
defer r.close(&c)

if err := r.set(&c, "key", "value"); err == .None {
	reply, get_err := r.get(&c, "key")
	if get_err == .None {
		s, _ := r.reply_string(reply.reply)
		_ = s
		r.reply_destroy(&reply)
	}
}
```

## Limits and notes

- `Limits{}` fields select the defaults in `DEFAULT_LIMITS` (depth 128,
  1,000,000 nodes, 512 MiB bulk, 1,000,000 aggregate children).
- All reply strings in `Owned_Reply` own copies of the frame bytes; the
  parser tape itself borrows the input slice until the next parse call.
- Blocking TLS 1.3 supports `Connect_Options.quantum_safe` for
  X25519MLKEM768, with per-handshake state allocation and cleanup.
- `Connect_Options.timeout_ms` is the longest wait for one socket read or
  write of the blocking driver, from the open TCP connection on (TLS and login
  included, dialing excluded). `0`, the default, waits forever; a negative value
  is `.Invalid_Argument`. The async loop driver does not use it.
- After `.Timeout` the socket is closed, so a late reply is never read. Later
  calls return `.Closed`; call `close` as usual. The pool does no I/O: when
  `c.socket_open` is false, `pool_discard` the handle instead of releasing it.
