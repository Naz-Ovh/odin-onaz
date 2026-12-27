# Learn

Concepts the owner wants to learn. Each entry says what it is, where it
lives in Onaz, and what to read or run. Tick an entry when it is
understood.

## Networking

- [ ] **epoll** (Linux). Three kernel calls that let one thread
  watch thousands of sockets: `epoll_create` makes a watch list,
  `epoll_ctl` adds or removes sockets, `epoll_wait` sleeps until some
  are ready.
  - Windows uses IOCP, macOS uses kqueue.
  - In Onaz: `net/loop/backend_linux.odin`.
  - Read: `man 7 epoll`.
  - Run: `odin run net/loop/example -collection:onaz=.`
- [ ] **Event loop.** One thread runs `epoll_wait` → handles the
  ready sockets → waits again. One loop holds many connections, and
  its thread must never block.
  - In Onaz: `net/loop` (`loop_run`, `Context.on_data`, `write`).
- [ ] **Kernel versus app in HTTP.** The kernel does TCP and delivers
  bytes. The app parses HTTP text and writes the response.
  - In Onaz: `net/http/parse`, `net/http/server`.
- [ ] **Sans-I/O.** The protocol core never touches a socket, thread
  or clock: bytes and calls go in, bytes and events come out. Drivers
  do the I/O.
  - In Onaz: `net/http/parse`, `net/ws/codec`.
  - Rules: [protocol-packages.md](code/protocol-packages.md).
- [ ] **Multi-core with `SO_REUSEPORT`.** One loop per CPU thread,
  all listening on the same port. The kernel spreads new connections
  across them, and the loops share nothing.
  - In Onaz: `server_listen(..., reuse_port = true)` and `serve` in
    `net/http/server/server.odin`.
- [ ] **Multi-threading at the kernel level.** How the kernel shares
  one server port among many threads.
  - **Kernel thread.** Every loop thread is a normal OS thread. The
    kernel scheduler decides which core runs it. Pinning a thread to
    a core (`sched_setaffinity`) keeps its cache warm.
  - **Three ways to share one port:**

    ```
    A. Shared listen socket       B. SO_REUSEPORT (Linux 3.9+)   C. One acceptor
       ┌──────────┐                  ┌───┐┌───┐┌───┐┌───┐            ┌──────────┐
       │ socket   │                  │ s ││ s ││ s ││ s │            │ acceptor │
       └─┬──┬──┬──┘                  └─┬─┘└─┬─┘└─┬─┘└─┬─┘            └─┬──┬──┬──┘
         T0 T1 T2                      T0   T1   T2   T3               T0 T1 T2
    all threads wait on one       one socket per thread;          one thread accepts,
    socket; one connection        the kernel hashes each new      then hands each
    wakes all of them             connection (IPs + ports) to     connection to a
    ("thundering herd").          one socket.                     worker: an extra hop.
    EPOLLEXCLUSIVE (Linux
    4.5+) wakes only one.
    ```

  - **Onaz uses B.** It is the fastest and needs no locks.
  - **Limit of B:** the hash spreads connections evenly by count, not
    by load. A few busy connections can make one thread busier than
    the others.
  - **Below the threads.** The network card also spreads packets
    across cores. RSS uses hardware queues and RPS does it in
    software, each queue with its own interrupt.
    `SO_INCOMING_CPU` can match a socket to the core that receives
    its packets.
  - Read: `man 7 socket` (`SO_REUSEPORT`, `SO_INCOMING_CPU`),
    `man 7 epoll` (`EPOLLEXCLUSIVE`), `man 2 sched_setaffinity`, and
    the Linux kernel doc `networking/scaling.rst` (RSS, RPS, RFS).
- [ ] **Worker pool next to a loop.** Slow or blocking work leaves
  the loop thread and comes back through `loop_defer`.
  - In Onaz: `task`, `net/loop` `loop_defer`.
- [ ] **Goroutines versus an event loop.** Go gives each connection a
  goroutine with its own stack and a scheduler, on top of epoll. Onaz
  gives each connection a small slot on a loop, with no scheduler.
- [ ] **TLS client versus TLS server.** A client checks the server's
  certificate. A server presents a certificate and signs with its
  private key. Onaz has only the client side, which is enough behind
  nginx.
  - In Onaz: `crypto/tls12`, `core:crypto/tls`.
