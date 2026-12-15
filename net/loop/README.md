# onaz:net/loop

A single-owner TCP readiness loop. The caller supplies the thread. Each thread
can own one initialized Loop at a time. Linux uses epoll, eventfd and timerfd.
Windows and Darwin return `.Unsupported` from initialization.

## High-level echo

`echo_server` listens on a resolved endpoint and reflects the byte stream.
`echo_client` connects, sends a nonempty message, verifies the complete reply
across TCP fragments, closes, and invokes `Echo_Done`. Keep the message alive
and unchanged through completion. The client uses a 32-second sweep timeout.
Its inline state fits the default extension size. A synchronous setup error
returns immediately without scheduling completion.

```odin
import "core:net"
import io "onaz:net/loop"

@(require_results)
serve :: proc() -> (err: io.Error) {
	l: io.Loop
	if e := io.loop_init(&l); e != .None {
		return e
	}
	defer io.loop_destroy(&l)
	ep := net.Endpoint{address = net.IP4_Loopback, port = 8080}
	_ = io.echo_server(&l, ep) or_return
	return io.loop_run(&l)
}
```

Run `odin run net/loop/example -collection:onaz=.` for a self-contained
loopback exchange using each tier. It binds port zero and needs no external
server, DNS, files or caller-created thread. If the OS denies TCP socket
creation, the example announces the change and uses `echo_pair` and
`socket_pair` for a local exchange.

## Low-level API

- `loop_init(&l, capacity, max_ext_size, allocator)` reserves a flat table.
  Defaults are 4096 slots and 64 extension bytes. Listeners use slots too.
  Keep the loop at a stable address and do not copy it. Call `loop_destroy`
  outside callbacks after all producers finish. Destruction drops remaining
  work and releases resources without invoking application callbacks.
- Set `Loop.pre`, `post` and `user_data` for iteration hooks. `loop_run` blocks
  until no sockets or deferred callbacks remain, or `loop_stop` ends the batch.
  A subsequent run can resume. `loop_run_once` takes milliseconds, with -1
  meaning indefinite. It also works without live sockets. Runs cannot nest.
- Only `loop_wakeup` and `loop_defer` may cross threads. Wakeups coalesce.
  Deferred jobs run in FIFO order on the owner. The bounded queue holds 256
  jobs and returns `.Capacity` when full. The producer owns its data through
  execution. Defer a callback that calls `loop_stop` to stop from another thread.
- Keep each `Context` immutable and alive through post. Use `listen` with
  optional reuse_port, `local_port` to read an ephemeral port, and `connect`
  with a resolved IPv4 or IPv6 `net.Endpoint`. Setup errors return directly.
  Completion checks SO_ERROR before `on_open` or `on_connect_error`.
  Accepted connections inherit TCP_NODELAY from the listener.
- `socket_pair` creates two connected AF_UNIX stream sockets on the same
  loop. Both get asynchronous `on_open` callbacks and use the same epoll
  dispatch, receive buffer, bounded queue, deadlines and close handling.
  Local output uses writev. TCP options and MSG_MORE apply only to TCP.
  `echo_pair` sends and verifies one message over a pair, with the same
  borrowing and completion rules as `echo_client`.
- `Socket` is a loop-local generation and index. `socket_ext` borrows zeroed
  inline storage, aligned to 16 bytes, or nil for zero ext_size or a stale
  handle. `close` invalidates the handle before `on_close`. Extension data
  survives that callback and the remainder of dispatch. Closed records return
  to the free list after post. Outside dispatch reclamation follows on_close.
- `on_data` receives a mutable borrow of the loop's 512 KiB buffer with
  32 bytes of padding on both sides. Copy anything needed beyond the callback.
  `on_end` means peer FIN. The application may still send a response. With
  no handler the loop requests `shutdown` automatically. Local shutdown sends
  FIN after all accepted output drains. Both halves ending closes the socket.
- `write` returns bytes accepted by the kernel, queue or cork. On
  `.Backpressure` retry only the suffix starting at the returned count after
  `on_writable`. A zero max_backpressure selects direct writes and no queue.
  Nonzero queues are reserved at connection setup, never grown on writes.
  A single 16 KiB cork batches small writes during on_data or between `cork`
  and `uncork`. Only batch what the queue could retain on EAGAIN. Larger
  writes bypass the cork. A nonfinal flush uses MSG_MORE. A large body can
  go through writev with a corked prefix. Explicit close discards unsent data.
- `timeout` accepts 0–1020 seconds and rounds up to four-second ticks.
  `long_timeout` accepts 0–255 minutes. Both use one-byte countdowns.
  Zero cancels. These are sweep-relative one-shots, so the first tick may
  be partial. Rearm in `on_timeout` or `on_long_timeout` as needed.
- `storage_bytes` reports the native record, aligned stride, and total loop
  storage including slots, queues, receive and cork buffers. The stride is
  the aligned header plus the aligned extension reservation. Include spare
  slots when budgeting. Allocator bookkeeping and kernel buffers are separate.

## Backend and TLS boundary

The compile-time backend owns descriptor types, setup, batched readiness,
interest changes, wakeup, timer delivery and socket syscalls. The core owns
generation checks, callbacks, writes, deadlines and reclamation. A future
Windows AFD_POLL backend can translate completion batches to the same
`dispatch`, `run_jobs` and `sweep` calls. Pass a handle with every event.
Never retain a record address in a kernel event.

The two TLS insertion points are marked in `receive` and `write`. A future
per-socket transform can decrypt before on_data and encrypt before corking
and sending, keeping handshake and retry state in the socket extension.
The current transport is plaintext.

| File | Purpose |
| --- | --- |
| loop.odin | Ownership, hooks, deferred jobs and lifecycle |
| socket.odin | Contexts, slot storage, handles, close and memory accounting |
| events.odin | Listen, connect, callbacks and deadline sweep |
| write.odin | Bounded queue, cork, draining and shutdown |
| backend_linux.odin | epoll, eventfd, timerfd and nonblocking TCP |
| backend_windows.odin, backend_darwin.odin, unsupported.odin | Platform types and shared unsupported operations |
| echo.odin, example/main.odin | Echo helpers and a local example |
| loop_test.odin, wakeup_linux_test.odin, integration_linux_test.odin | Lifecycle, wakeup and TCP integration tests |
| ../../tools/bench_loop/main.odin | Throughput and idle memory benchmark |

## Verification

Run `odin test net/loop -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
Linux tests exercise 1000 clients in a loop, bounded partial writes, FIN in
both directions, callback closure of self and peer, stale events, refusal,
capacity, a real timerfd tick, simulated coalesced minute ticks and cross-thread
defer and wakeup. The 1000-client test needs at least 2007 available descriptors.
There are also tests for broken-pipe signal handling and failed shutdown cleanup.

The tests, example and benchmark try TCP first. Only an EPERM or EACCES from
creating an Internet socket selects the labelled AF_UNIX path. The public
`listen` and `connect` APIs always return the error to the caller. In IPC mode
the tests check permission errors, stream integrity, EOF and slot reuse.
They cannot verify TCP accept, asynchronous refusal, TCP options or a successful
FIN exchange if shutdown is denied. Add `-define:LOOP_REQUIRE_TCP=true` to
the test, example and benchmark commands to require TCP and fail on denial.

Run `odin run tools/bench_loop -collection:onaz=. -o:speed` on Linux. The tool
raises the soft nofile limit when needed. For idle memory it measures the
difference between median-of-five smaps_rollup RSS readings before setup and
with 10,000 connections held in one process. Both ends are counted. The idle
contexts use zero extension and queue bytes. Linux amd64 layout is 64 bytes
per record and 548,240 fixed bytes. With 20,001 slots this is 1,828,304 bytes
or 91.42 bytes per connected endpoint including the loop and one reserved
listener slot. This is reserved storage. Untouched pages may not be resident.
Use the benchmark output for measured RSS and check its transport label.
Throughput counts verified round trips of 64 or 4096 bytes with one request
in flight per client at 1, 100 and 1000 connections. Each result is the median
of five 20,000-message runs excluding connection setup.

Design references are [uSockets](https://github.com/uNetworking/uSockets)
and [uWebSockets](https://github.com/uNetworking/uWebSockets), both Apache-2.0.
The loop, shared buffers, sweep and cork follow their design ideas. The Odin
implementation uses independent storage, generation validation and queue limits.
