# onaz:net/loop

A single-owner TCP readiness loop. The caller supplies the thread. Each thread
can own one initialized Loop at a time. Linux uses epoll, eventfd and timerfd.
Windows uses AFD_POLL over an IOCP port (see the Windows backend section).
Darwin uses kqueue with EVFILT_USER and EVFILT_TIMER (see the macOS backend
section).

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

Run `odin run lib/net/loop/example -collection:onaz=lib` for a self-contained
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
- Set `Loop.on_sweep` and `sweep_data` to run cold work, such as returning unused
  memory, at the end of each 4-second timeout sweep. It adds no wakeup.
- Set `Loop.pre`, `post` and `user_data` for iteration hooks. `loop_run` blocks
  until no sockets, deferred callbacks, posts or running timers remain, or
  `loop_stop` ends the batch.
  A subsequent run can resume. `loop_run_once` takes milliseconds, with -1
  meaning indefinite. It also works without live sockets. Runs cannot nest.
- Only `loop_wakeup`, `loop_defer` and `loop_post` may cross threads. Wakeups
  coalesce. Deferred jobs run in FIFO order on the owner. The bounded queue
  holds 256 jobs and returns `.Capacity` when full. The producer owns its data
  through execution. Defer a callback that calls `loop_stop` to stop from
  another thread. For an answer that must never be refused, use `loop_post`
  (see "Timers and posts").
- Keep each `Context` immutable and alive through post. Use `listen` with
  optional reuse_port, `local_port` to read an ephemeral port, and `connect`
  with a resolved IPv4 or IPv6 `net.Endpoint`. Setup errors return directly.
  Completion checks SO_ERROR before `on_open` or `on_connect_error`.
  Accepted connections inherit TCP_NODELAY from the listener.
  `listen_unix` and `connect_unix` take a filesystem `AF_UNIX` `SOCK_STREAM`
  path. Empty paths, embedded NUL bytes and paths that do not fit in
  `sockaddr_un.sun_path` with a NUL terminator return `.Invalid`. Callers
  unlink a stale socket file before listening and after closing, as with
  POSIX Unix sockets. Unix sockets skip TCP options and use the local write
  path; on Windows and unsupported platforms these calls return
  `.Unsupported`.
- A listener never ends the loop because the loop is busy. When every slot is
  in use, or the system has no file handles or kernel memory left (`EMFILE`,
  `ENFILE`, `ENOBUFS`, `ENOMEM`), the listener pauses: it is not watched, and
  waiting clients stay in the kernel queue. None is accepted and then dropped.
  It resumes when a slot is freed, or at the next 4-second sweep. A paused
  loop costs no CPU beyond that sweep. An error that belongs to one incoming
  connection (aborted, protocol or network errors) skips that connection. An
  error of the listener itself still ends the loop. Cost: one `u32` per loop.
- `unix_open(path, mode)` returns a `Unix_Listener`: a listening socket that
  no loop owns, plus the identity of its file. `listen_shared(loop, ctx, &u)`
  accepts from it, `unix_unlink` removes the file, and `unix_close` removes the
  file and closes the socket. See "Shared Unix listeners".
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
- `rebind(l, s, ctx)` gives an open socket to another context (from `rebind.odin`):
  events go to `ctx`, the extension is cleared to `ctx.ext_size` bytes, deadlines are
  off, queued output stays. The old owner must not touch the extension afterwards.
  A socket paused by `pause_read` is refused (`.Invalid`): call `resume_read` first.
  `can_rebind` checks without changing anything and `context_of` returns the
  context of a live socket. The HTTP server uses it to hand a connection to the
  WebSocket server (`response_take_over`).
- `pause_read(l, s)` stops reading from an open socket and `resume_read(l, s)` reads
  again (from `read_pause.odin`). Writes, deadlines and close keep working. The bytes
  stay in the kernel, so a slow receiver slows the sender. The `on_data` call that is
  running is not cut short. A peer that closes during the pause loses nothing: after the
  resume the waiting bytes arrive, then `on_end`. It sets `ended`, so the backends need no
  extra check. On Linux a paused socket with nothing to write leaves epoll (epoll reports a
  hang-up even with no interest), so the loop sleeps; a write that must wait puts it back.
  On Windows a reset on a paused socket closes it, as the reset has dropped the bytes.
  `ext_capacity(l)` returns the extension bytes of each socket.
- `on_data` receives a mutable borrow of the loop's 512 KiB receive buffer with
  32 bytes of padding on both sides. The buffer is allocated with the loop
  allocator on the first receive, independently of the cork buffer. If that
  allocation fails, `loop_run_once` returns `.Allocation` before recv, leaving
  the socket live and readable. Copy anything needed beyond the callback.
  `on_end` means peer FIN. The application may still send a response. With
  no handler the loop requests `shutdown` automatically. Local shutdown sends
  FIN after all accepted output drains. Both halves ending closes the socket.
- `write` returns bytes accepted by the kernel, queue or cork. On
  `.Backpressure` retry only the suffix starting at the returned count after
  `on_writable`. `queued_bytes(loop, s)` returns the exact bytes held
  in s's bounded queue plus any corked bytes for s (0 for unknown sockets). A zero max_backpressure selects direct writes and no queue.
  Nonzero queues are lazy: connecting and writing without a partial send
  allocates nothing, the first partial write allocates with the loop
  allocator (1024 bytes, then doubling) up to max_backpressure, and that cap
  is still enforced exactly. A drained queue is kept for reuse until the
  next timeout sweep (the 4-second tick), which frees any queue still empty,
  so idle sockets hold no queue memory and a fill-drain-fill burst does not
  churn allocations. An allocation failure on a partial write returns
  .Allocation and closes the socket, since the bytes cannot be retained.
  During on_data every write batches in a 16 KiB cork flushed when the
  callback returns. The cork buffer is allocated on the first small corked
  write and freed at destroy; if allocation fails, write returns
  `.Allocation` without accepting bytes. Between `cork` and `uncork` all small
  writes batch. Only batch what the queue could retain on EAGAIN. Larger
  writes bypass the cork. A nonfinal flush uses MSG_MORE. A large body can go
  through a single gather call with a corked prefix (sendmsg on Linux, writev
  on Darwin, WSASend on Windows). Explicit close discards unsent data.
- `sendfile(loop, socket, file, offset, count)` transfers regular file bytes
  to a socket with kernel zero-copy on Linux (`sendfile`) and macOS
  (`sendfile` with `TCP_NOPUSH`), and a constant 64 KiB stack-buffered path
  on Windows. It flushes queued/corked output first, advances `offset`, and
  returns `.Backpressure` after arming writable interest. `set_tcp_cork`
  toggles Linux `TCP_CORK` / macOS `TCP_NOPUSH` and is a no-op on Unix
  sockets, Windows and unsupported backends.
- `timeout` accepts 0–1020 seconds and rounds up to four-second ticks.
  `long_timeout` accepts 0–255 minutes. Both use one-byte countdowns.
  Zero cancels. These are sweep-relative one-shots, so the first tick may
  be partial. Rearm in `on_timeout` or `on_long_timeout` as needed.
- `storage_bytes` reports the native record, aligned stride, and total loop
  storage including slots, live queue allocations (none for idle sockets),
  and allocated receive and cork buffers (none until first receive or corked
  write). The stride is
  the aligned header plus the aligned extension reservation. Include spare
  slots when budgeting. Allocator bookkeeping and kernel buffers are separate.

## Timers and posts

### Timers

`Timer` is a struct the caller owns and keeps at a fixed address while it runs.
The zero value is not running. Set `run` (and `data`), then call
`timer_start(&l, &t, after_ms)`. Call it again to move a running timer.
`timer_stop` cancels it and does nothing for a timer that is not running.
`timer_active` tells whether it runs. These calls are for the owner thread only;
from another thread `timer_start` returns `.Invalid`.

- A timer never fires early and fires at most a few milliseconds late on an idle
  loop (measured: about 1 ms). The time is rounded up to a whole millisecond.
- The loop sleeps exactly until the next timer. It does not poll and has no
  regular wakeup for timers. A timer far away costs a few wakeups on the way
  (one for each level of the wheel it has to move down), not one per second.
- The store is a timing wheel with 1 ms ticks: four levels of 64 slots and one
  overflow list for timers more than about 4.6 hours away. Start and stop link
  or unlink one record and set or clear one bit, no matter how many timers run.
  Measured with 10,000 running timers: stop 4 ns, start 32 ns, and 20 to 25 ns
  of the start is the clock.
- `run` may start or stop any timer, also its own, and may close sockets.
  The timer is no longer running when `run` starts, so `run` can start it again.
  Timers with the same due millisecond run in no fixed order.
- **A running timer keeps `loop_run` alive.** `loop_run` ends when no sockets,
  queued jobs, waiting posts and running timers are left. A timer is work that
  is still to do, like a queued job. Stop the timers that are no longer needed
  when their socket closes, or the loop waits for them.
- `after_ms` is 0 to `MAX_TIMER_MS` (2^40, about 35 years). Other values return
  `.Invalid`. A time of 0 runs at the next loop turn.
- `loop_stop` leaves the timers running; `loop_run` can resume. `loop_destroy`
  forgets every running timer without calling it, so afterwards `timer_active`
  is false for all of them and `timer_stop` is safe.
- A loop without timers pays one compare for each turn of the loop.

### Posts

`Post` is a struct the caller owns and keeps alive until its `run` has been
called. `loop_post(&l, &p)` may be called from any thread, also from a thread
that belongs to another loop, and queues `p` to run on the loop's thread.
It is a list link: it never allocates and is never refused for lack of room.
That is the difference from `loop_defer`, whose queue holds 256 jobs.

- Posts of one thread run in the order that thread posted them.
- Only the post that finds the list empty wakes the loop. A burst of 1,000
  posts costs one wake (tested). Measured: 22 ns for a post from another thread.
- The loop runs the posts that wait when it starts a batch. A post that runs
  and posts again is run in the next turn, after the sockets and timers had
  their turn, so a chain of posts cannot starve them.
- Waiting posts keep `loop_run` alive, like queued jobs.
- Memory order: a poster links its post with a compare-and-swap with Release
  order, and the loop takes the whole list with one Acquire exchange. So the
  loop sees every field of a post that it takes. The wake needs no order of its
  own: the list is read after the wake is read.
- If the wake fails, `loop_post` returns `.System` but the post stays queued.
  It runs at the latest at the next 4-second sweep.
- After `loop_destroy`, and before `loop_init`, `loop_post` returns `.Closed`
  and queues nothing. A post that is queued when `loop_destroy` runs is dropped
  without running. `loop_destroy` also waits for a poster that is just waking
  the loop, so no descriptor is closed under it. Even so, join posting threads
  first, or count what is still out, if you must free the posts.
- `loop_stop` does not close the list. Posts wait and run when the loop runs
  again.

## Shared Unix listeners

`unix_open` prepares the path in this order, while holding a `flock` on the
socket's directory:

1. A path that is not a socket (also a symlink) is kept, and the result is
   `.Invalid`.
2. A socket that accepts a connection, or whose backlog is full, is kept, and
   the result is `.System`.
3. A socket that refuses connections is a leftover, and is removed.
4. The new socket is bound, gets `mode` with `chmod`, and only then listens. No
   client can connect before the rights are right.

`unix_unlink` and `unix_close` remove the file only if its device and inode are
still the ones `unix_open` made.

The lock stops two starts, or a start and a stop, from interleaving. It is
waited for at most about one second, then the call returns `.System`. A
directory that cannot be opened is used without a lock. On macOS a live
listener with a full backlog also refuses connections, so it is taken for a
leftover.

The path is kept as given. After the process changes its working directory, a
relative path no longer finds the file, and the file stays.

`listen_shared` gives the loop its own descriptor of the same socket. On Linux
(`UNIX_SHARED`) it registers with `EPOLLEXCLUSIVE`, so one connection wakes one
loop. The kernel chooses that loop, and the spread is uneven: a loop busy in a
callback is passed over, but among idle loops some are picked far more often.
On macOS, share one listener with one loop only. Windows returns
`.Unsupported` from `unix_open`.

Close a shared listener early with `close_shared`, not `close`. `loop_destroy`
needs no special call.

## Closing a listener without resetting clients

Closing a listener resets every client that waits in its kernel queue.
`drain_listener(l, s)` takes them first: it accepts until the queue is empty
(each client gets `on_open` as usual), then closes the listener the way
`close_shared` does, so it works for TCP and shared Unix listeners. A client the
loop has no room for is still reset, and a paused listener is only closed. The
first accept error is returned after the close.

## Backend and TLS boundary

The compile-time backend owns descriptor types, setup, batched readiness,
interest changes, wakeup, timer delivery and socket syscalls. The core owns
generation checks, callbacks, writes, deadlines and reclamation. The Windows
AFD_POLL backend translates completion batches to the same `dispatch`,
`run_jobs` and `sweep` calls, but passes a stable per-index poll request
(never a Slot address) as the completion context. Pass a handle with every
event. Never retain a record address in a kernel event.

The two TLS insertion points are marked in `receive` and `write`. A future
per-socket transform can decrypt before on_data and encrypt before corking
and sending, keeping handshake and retry state in the socket extension.
The current transport is plaintext.

## Windows backend

`backend_windows.odin` owns a private IOCP port per Loop. Each AFD helper
handle is opened with `NtCreateFile` on `\Device\Afd\Onaz` (`SYNCHRONIZE`,
read/write sharing) and associated with that port with
`FILE_SKIP_SET_EVENT_ON_HANDLE` only: completions are never skipped, so a
poll that finishes synchronously still arrives as a packet. `ffi_windows.odin`
holds the one binding `core:sys/windows` lacks (`NtCancelIoFileEx` from
ntdll), the `Afd_Info` layout (one `AFD_POLL_HANDLE_INFO`, asserted at compile
time) and the Winsock boundary helpers; everything else uses
`core:sys/windows`.

Poll requests live in stable per-slot-index records, grouped 32 to one AFD
handle to bound cancellation scans, as in wepoll. The record address is the
`NtDeviceIoControlFile` completion context, never a Slot pointer, so slot
reuse cannot alias driver-owned memory: the record tracks the live and the
issued `Socket` generation separately. Each submission registers the base
socket from `SIO_BASE_HANDLE` with interest bits `AFD_RECEIVE`,
`AFD_DISCONNECT` and `AFD_ACCEPT` for reads, `AFD_SEND` when writable or
connecting, and `AFD_LOCAL_CLOSE | AFD_ABORT | AFD_CONNECT_FAIL` always;
timeout is `INT64_MAX` (indefinite) in the poll itself. After every
completion the interest is recomputed and rearmed, giving epoll-like level
semantics against the shared receive buffer, cork and queues. If interests
grow (or the generation changed) while a poll is issued, the poll is cancelled
with `NtCancelIoFileEx(afd, iosb)` and rearmed when the cancelled packet
arrives; interest changes made during dispatch of that same poll are deferred
to that rearm. A completed-but-undequeued request is not cancelled.

Waits use `GetQueuedCompletionStatusEx` with a timeout of the minimum of the
caller timeout and the time to the next 4 s sweep boundary, so the sweep
fires from the wait itself with no timer object; whole periods elapsed during
long callbacks are caught up, preserving the remainder. Cross-thread wakeups
post a nil-overlapped packet with `PostQueuedCompletionStatus`, coalesced
under a mutex. Destruction closes every socket, then drains the port until
no poll request is in flight before freeing the groups, AFD handles, port and
the `WSAStartup` reference. Windows has no Unix socket backend here:
`listen_unix`, `connect_unix` and `unix_open` return `.Unsupported`.

IPv6 listeners clear `IPV6_V6ONLY` on every backend, so `::` also accepts IPv4
clients.

Sockets are `WSASocketW` with `WSA_FLAG_OVERLAPPED`, set nonblocking with
`ioctlsocket` `FIONBIO` and `TCP_NODELAY`. Listeners always take
`SO_EXCLUSIVEADDRUSE`: there is no `SO_REUSEPORT` on Windows, a
`reuse_port` request is accepted for portability and has no effect, and
`SO_REUSEADDR` is not used because it would let another process hijack the
bind. Accept readiness runs the plain `accept` loop until
`WSAEWOULDBLOCK` (no `AcceptEx`); `connect` treats `WSAEWOULDBLOCK`,
`WSAEINPROGRESS` and `WSAEALREADY` as pending completion, and the core checks
`SO_ERROR` before `on_open`. `recv` maps `WSAEWOULDBLOCK` to "would block"
and `WSASend` gathers cork prefix plus body in one call.

Windows has no `MSG_MORE`: a nonfinal cork flush is that one send, with no
more-data hint to the stack, so small flushed batches may go out as their own
segment immediately. Corking still batches writes in the loop; it just cannot
ask TCP to hold a segment open. `socket_pair` on Windows is a private TCP
loopback pair on an ephemeral port (a bounded `WSAPoll` during setup only,
peer identity verified with `getsockname`/`getpeername`), so pair shutdown
works normally. `AFD_POLL`, `NtCancelIoFileEx` and `\Device\Afd` are
undocumented; third-party Winsock layers that break `SIO_BASE_HANDLE` (some
LSPs, and Wine) can prevent this backend from initialising, in which case
`loop_init` returns `.System`.

## macOS backend

`backend_darwin.odin` owns one `kqueue()` per Loop and waits on batches of
1024 `kevent` results. Each socket registers `EVFILT_READ` and
`EVFILT_WRITE` by descriptor; the per-socket `FD` record carries the current
read/write interest so a change sends only `EV_ADD` or `EV_DELETE` for the
filter that changed. Read interest covers listeners and open sockets that
still want input. Write interest is added while a socket is connecting, is a
fresh pair endpoint, or is waiting on queued output, and removed once
`drain` empties the queue or `on_open` transitions the socket. Every event
carries the `Socket` generation handle in `udata`, never a slot address, so
newer generations ignore stale events.

Wakeups use a persistent `EVFILT_USER` with `EV_CLEAR`; `loop_wakeup`
submits `NOTE_TRIGGER` and coalesces concurrent wakeups in the kernel. The
4 s sweep is a periodic `EVFILT_TIMER` whose returned expiration count is
passed to `sweep` as ticks, matching the timerfd count on Linux. An
`EVFILT_READ` event sets readable; `EV_EOF` on read is the peer FIN and
drives `receive` to zero and `on_end` (like `EPOLLRDHUP`). `EV_EOF` on
write marks a fault, so queued output drains or closes (like `EPOLLHUP`).
Connection completion is a write event; the core then checks `SO_ERROR`
before `on_open` or `on_connect_error`.

Sockets are nonblocking via `fcntl` `F_SETFL` `O_NONBLOCK` with
`FD_CLOEXEC`, and set `SO_NOSIGPIPE` because Darwin has no
`MSG_NOSIGNAL`. TCP sockets also set `TCP_NODELAY`; listeners set
`SO_REUSEADDR` and, when requested, `SO_REUSEPORT`. `accept` runs until
`EAGAIN` (Darwin has no `accept4`), and every accepted descriptor gets the
same nonblocking, close-on-exec, `SO_NOSIGPIPE` and `TCP_NODELAY` options.
`connect` uses a nonblocking connect with `EINPROGRESS` treated as pending
completion, and `shutdown` sends `SHUT_WR`. `backend_unix` binds or connects
filesystem `AF_UNIX` stream paths; listeners marked Unix skip `TCP_NODELAY`
both on setup and on accepted descriptors. `socket_pair` uses
`socketpair(AF_UNIX, SOCK_STREAM)` on the loop.

Darwin has no `MSG_MORE`. A nonfinal cork flush sets `TCP_NOPUSH` on the
socket and leaves it set while the following body is appended; the final
send clears `TCP_NOPUSH` after the send so the kernel pushes the banked
cork and body together. `FD.nopush` tracks the option per socket, and
`shutdown` clears it defensively before sending FIN. Large bodies and local
pair output use `writev` with a corked prefix just like Linux. This backend
is Darwin-only: `_darwin.odin` files are pinned by Odin's filename
convention, so a FreeBSD build would need renamed backend files and the
FreeBSD `SO_NOSIGPIPE` value.

| File | Purpose |
| --- | --- |
| loop.odin | Ownership, hooks, deferred jobs and lifecycle |
| timer.odin | `Timer` and the timing wheel behind it |
| post.odin | `Post` and the lock-free list behind `loop_post` |
| socket.odin | Contexts, slot storage, handles, close and memory accounting |
| accept.odin | Accepting, pausing and resuming a listener, and `drain_listener` |
| shared.odin | Unix listeners that several loops can accept from |
| backend_linux_shared.odin, backend_darwin_shared.odin | Socket file rules, directory lock and listener sharing |
| events.odin | Listen, connect, callbacks and deadline sweep |
| write.odin | Bounded queue, cork, draining and shutdown |
| sendfile.odin | Zero-copy file-to-socket streaming and TCP cork API |
| backend_linux.odin | epoll, eventfd, timerfd, nonblocking TCP and AF_UNIX |
| backend_windows.odin | IOCP port, AFD_POLL groups, rearm/cancel, `GetQueuedCompletionStatusEx` wait and 4 s sweep |
| backend_windows_socket.odin | Winsock TCP sockets, accept/recv/send/shutdown and the TCP loopback pair |
| ffi_windows.odin | `NtCancelIoFileEx` binding, `Afd_Info` layout and boundary helpers |
| backend_darwin.odin | kqueue filters, per-socket interest changes, EVFILT_USER wakeup, EVFILT_TIMER sweep and batched wait |
| backend_darwin_socket.odin | Darwin TCP/AF_UNIX sockets, accept/recv/send/shutdown and TCP_NOPUSH corking |
| ffi_darwin.odin | Darwin socket option constants and integer setsockopt helper |
| unsupported.odin | Shared unsupported operations for platforms without a backend |
| echo.odin, example/main.odin | Echo helpers and a local example |
| rebind.odin | `rebind`, `can_rebind`, `context_of`: hand a socket to another context |
| read_pause.odin, read_pause_test.odin | `pause_read`, `resume_read`, `ext_capacity` and their tests |
| loop_test.odin, wakeup_linux_test.odin, integration_linux_test.odin, unix_linux_test.odin, integration_windows_test.odin, integration_darwin_test.odin, shared_linux_test.odin | Lifecycle, wakeup, Unix socket and TCP integration tests (Linux, Windows and macOS) |
| timer_test.odin, post_test.odin, post_linux_test.odin, stress_test.odin | Timers against a model, posts from many threads, and a stress test with four loops and a work pool |
| ../../tools/bench_loop/main.odin | Throughput and idle memory benchmark |

## Verification

Run `odin test lib/net/loop -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
Linux tests exercise 1000 clients in a loop, bounded partial writes, FIN in
both directions, callback closure of self and peer, stale events, refusal,
capacity, a real timerfd tick, simulated coalesced minute ticks and cross-thread
defer and wakeup. Unix socket tests cover listen, accept, echo, multiple
clients, invalid and too-long paths, and close cleanup. The 1000-client test needs at least 2007 available descriptors.
There are also tests for broken-pipe signal handling and failed shutdown cleanup.
The lazy-queue test fills a queue to its cap, drains it byte-exactly, checks
that the next sweep frees the allocation, then fills and drains again.

The tests, example and benchmark try TCP first. Only an EPERM or EACCES from
creating an Internet socket selects the labelled AF_UNIX path. The public
`listen` and `connect` APIs always return the error to the caller. In IPC mode
the tests check permission errors, stream integrity, EOF and slot reuse.
They cannot verify TCP accept, asynchronous refusal, TCP options or a successful
FIN exchange if shutdown is denied. Add `-define:LOOP_REQUIRE_TCP=true` to
the test, example and benchmark commands to require TCP and fail on denial.

Run `odin run tools/bench_loop -collection:onaz=lib -o:speed` on Linux. The tool
raises the soft nofile limit when needed. For idle memory it measures the
difference between median-of-five smaps_rollup RSS readings before setup and
with 10,000 connections held in one process. Both ends are counted. The idle
contexts use zero extension and queue bytes. Linux amd64 layout is 64 bytes
per record and 18,904 fixed bytes before shared buffers (`size_of(Loop)`; the
timer wheel and post list added 2,120 of them). The receive and cork
buffers add 524,352 and 16,384 bytes only once allocated. With 20,001 slots
and idle connections this is 1,298,968 bytes or 64.95 bytes per connected
endpoint including the loop and one reserved listener slot; with both buffers
live it is 1,839,704 bytes. This is reserved storage. Untouched pages may not
be resident.
Use the benchmark output for measured RSS and check its transport label.
Throughput counts verified round trips of 64 or 4096 bytes at 1, 100 and 1000
connections with 1 and 16 requests in flight per client. Each result is the
median of five 20,000-message runs excluding connection setup. Payload
verification uses libc.memcmp to match the C reference. `bench_loop idle`
measures idle memory only, and `bench_loop single <size> <connections>
<inflight>` prints one timed sample for interleaved comparisons.

On Windows, run the same checks and then the test suite and example (the
bench tool is Linux-only and is not run there):

```
odin check lib/net/loop -collection:onaz=lib -no-entry-point -target:windows_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check lib/net/loop/example -collection:onaz=lib -target:windows_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check tools/bench_loop -collection:onaz=lib -no-entry-point -target:windows_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin test lib/net/loop -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run lib/net/loop/example -collection:onaz=lib
```

The Windows tests mirror the Linux integration tests over TCP: 1000-client
echo, slow reader with a capped `SO_SNDBUF` and half-close, close in callback
with slot reuse, a real 4 s sweep tick plus coalesced minute ticks, defer and
wakeup from another thread, connect refusal, capacity, pair shutdown and a
write to a closed peer. Two Windows adaptations: a refused loopback connect
may be reported synchronously as `.System` instead of through `SO_ERROR`,
and the first send to a just-closed TCP peer may be accepted locally before
the RST arrives, so that test retries until the write is refused or the poll
closes the socket. An IPv6 loopback echo test skips with a warning when the
host has no IPv6 loopback.

On macOS, raise the descriptor limit first because the 1000-client test
needs at least 2007 descriptors, then run the Darwin checks and tests:

```sh
ulimit -n 4096
odin check lib/net/loop -collection:onaz=lib -no-entry-point -target:darwin_arm64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check lib/net/loop -collection:onaz=lib -no-entry-point -target:darwin_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check lib/net/loop/example -collection:onaz=lib -target:darwin_arm64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check lib/net/loop/example -collection:onaz=lib -target:darwin_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check tools/bench_loop -collection:onaz=lib -no-entry-point -target:darwin_arm64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check tools/bench_loop -collection:onaz=lib -no-entry-point -target:darwin_amd64 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin test lib/net/loop -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:LOOP_REQUIRE_TCP=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run lib/net/loop/example -collection:onaz=lib
```

The macOS tests mirror the Linux integration suite over TCP and AF_UNIX
fallback: 1000-client echo, slow reader with a capped `SO_SNDBUF` and
half-close, close in callback with slot reuse, a real 4 s timer sweep plus
coalesced minute ticks, defer and wakeup from another thread, connect refusal,
capacity, pair shutdown, broken-pipe signal suppression, IPv6 loopback echo
and repeated init/destroy. A loopback refusal may be reported synchronously
as `.System` instead of through `SO_ERROR`. The shared `loop_test.odin`
still has its lifecycle tests in a `when ODIN_OS == .Linux || ODIN_OS == .Windows`
branch that expects `.Unsupported` elsewhere, so those two cases report
failures on macOS until that guard is extended to include `.Darwin`.

Design references are [uSockets](https://github.com/uNetworking/uSockets)
and [uWebSockets](https://github.com/uNetworking/uWebSockets), both Apache-2.0.
The loop, shared buffers, sweep and cork follow their design ideas. The
Windows backend follows the AFD_POLL technique of [mio](https://github.com/tokio-rs/mio)
(MIT) and [wepoll](https://github.com/piscisaureus/wepoll) (BSD 2-Clause):
`IOCTL_AFD_POLL` on a `\Device\Afd\Onaz` helper handle associated with an IOCP
port, one poll request per socket grouped 32 per AFD handle, re-arm after
every completion and `NtCancelIoFileEx` cancellation when interests grow. The
Odin implementation uses independent storage, generation validation and queue
limits.
