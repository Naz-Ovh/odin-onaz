# Rules for protocol packages

How a package that speaks a protocol (HTTP, WebSocket, SSH, a database) is built in Onaz, and when it is done. Decided by the owner on 2026-12-16.

## I/O model: sans-I/O core plus thin drivers

Every protocol package (`net/ssh`, `net/sftp`, `db/postgres`,
`db/mysql`, `crypto/tls`) is split in two.
"Sans-I/O" means "without I/O".

```
                    application
                         │
          ┌──────────────┴──────────────┐
          ▼                             ▼
   ┌──────────────┐              ┌──────────────┐
   │ high tier    │              │ low tier     │
   └──────┬───────┘              └──────┬───────┘
          └──────────────┬──────────────┘
                         ▼
 ┌───────────────────────────────────────────────┐
 │ PROTOCOL CORE (sans-I/O, OS-agnostic)         │
 │  bytes received ──▶ ┌───────┐ ──▶ events      │
 │  bytes to send  ◀── │ state │ ◀── calls       │
 │                     └───────┘                 │
 │  no socket, no thread, no clock, no OS code   │
 └───────────────────────┬───────────────────────┘
                         │ bytes only
           ┌─────────────┴─────────────┐
           ▼                           ▼
 ┌───────────────────┐       ┌───────────────────┐
 │ blocking driver   │       │ async driver      │
 │ core:net          │       │ onaz:net/loop     │
 └───────────────────┘       └───────────────────┘
```

**The core owns all protocol logic:**

- Parsing and validating incoming bytes.
- Building outgoing messages.
- State: handshake step, authentication, channels.
- Deciding what to send next.
- Encryption and decryption.
- Flow control.
- Reporting when a timeout is due ("at time T"), without waiting
  for it.

**The driver owns everything that waits on or touches the outside
world:** sockets, reads and writes, the event loop, threads, the
real clock and timers, and DNS.

Onaz already works this way in `net/http/parse` and `net/ws/codec`.
Neither imports any networking package, and both the blocking
clients and the `net/loop` servers reuse them.

**Drivers:**

- **Async driver:** `onaz:net/loop`, which `net/http/server` and
  `net/ws/server` already use. It uses epoll on Linux, IOCP
  (AFD_POLL) on Windows and kqueue on macOS.
- **Blocking driver:** `core:net`.
- **`core:nbio`:** stays unused.
- **Gaps:** if `net/loop` lacks something or is too slow, fix
  `net/loop`. Do not route around it.

## Speed rules for the core/driver boundary

The split itself costs almost nothing, if the boundary is crossed
with big pieces of work. This matches the "Zero-Cost Platform
Boundary" rule in `AGENTS.md`.

[benchmarks.md](../benchmarks.md) measured it (2026-12-16). Parsing a
367-byte HTTP response head alone takes 129.8 ns. Reading it through
a loopback socket takes 2,510.5 ns. So the protocol logic is 5.2% of
the cost, and one procedure call between driver and core (about a
nanosecond) is about 0.04%.

What *does* cost time, and is therefore forbidden in a core:

| Forbidden | Do this instead |
| --- | --- |
| Calling the core per byte or per value | Feed each whole read buffer in one call. Return one event per message. |
| Copying bytes from the driver's buffer into the core's buffer | The core parses a borrowed slice of the driver's receive buffer, and writes outgoing bytes straight into the driver's send buffer. |
| Allocating per event, row or packet | Events are small structs whose fields are slices into the receive buffer. They stay valid until the next feed. |
| Procedure-pointer tables to pick a driver | Each driver calls the core directly. Pick drivers at compile time. |
| Decrypting into a new buffer | Decrypt and verify in place. |

**Benchmark requirement.** Every protocol package benchmarks its core
alone (recorded bytes, no I/O) and through each driver, in the same
way as `tools/bench_http` does. Publish both numbers, so the cost of
each layer is visible.

## Multi-core: one loop per thread, nothing shared

Packages scale across cores with **one `net/loop` per thread, and each
loop owns its connections for life**. `net/http/server` already works
this way (`serve` in `server.odin`).

```
                 clients / nginx
                        │
          ┌─────────────┴─────────────┐
          │ kernel: SO_REUSEPORT      │  hashes each new connection
          │ one port, one listen      │  (IPs + ports) to one socket
          │ socket per thread         │
          └──┬──────┬──────┬───────┬──┘
             ▼      ▼      ▼       ▼
          ┌─────┐┌─────┐┌─────┐┌─────┐
 thread:  │ T0  ││ T1  ││ T2  ││ T3  │   each: own loop, own buffers,
          │loop ││loop ││loop ││loop │   own connections, own pools
          └──┬──┘└──┬──┘└──┬──┘└──┬──┘
             └──────┴──┬───┴──────┘
                       ▼  slow or blocking work only
               ┌───────────────┐
               │ onaz:task     │──▶ result back through loop_defer
               │ worker pool   │
               └───────────────┘
```

**Rules:**

- **No threads inside a package.** Protocol cores never create
  threads. Drivers run on a loop that the caller owns. The caller
  decides how many loops to run.
- **Loop count is a caller setting.** Suggest
  `os.get_processor_core_count()` as the default, and document that
  callers should use fewer loops when another heavy process (such as
  nginx) shares the machine.
- **Servers** (the `net/ssh` and `net/sftp` servers) accept a
  `reuse_port` option and run one listener per loop, as
  `net/http/server` does.
- **Clients** (`db/*` and the `net/ssh` client) keep connection pools
  **per loop**. Never use one global pool behind a lock.
- **No shared mutable state between loops.** If state must be shared,
  such as a prepared-statement cache or host keys, make it read-only
  after startup, or give each loop its own copy.
- **A loop thread never blocks.** Send these to a worker pool
  (`onaz:task`) and return the result through `loop_defer`, the only
  safe cross-thread entry into a loop:
  - Disk I/O: SFTP server reads and writes, key files.
  - Slow crypto: `bcrypt_pbkdf` key decryption, RSA key generation.
  - High zstd levels.
  - Anything else that takes more than about a millisecond.
- **Do not build:**
  - A shared listen socket, which wakes every thread for each
    connection.
  - An acceptor thread that hands out connections, which adds an
    extra hop per connection.
- **Known limit:** `SO_REUSEPORT` spreads connections evenly by
  count, not by load. Long-lived connections, such as nginx
  keep-alive or SSH sessions, can make one loop busier than the
  others. Document this limit; do not add a rebalancer unless the
  owner asks.
- **Benchmark with 1 loop and N loops** on the same machine, and
  publish both, so the scaling is visible.

## When a package is done

A package is done when all four of these hold on Linux:

1. **Interop tests** pass against real peers. For example
   OpenSSH, PostgreSQL, MySQL, MariaDB, sqld and the
   `zstd` command-line tool. Live tests need explicit opt-in, as the
   rest of Onaz does.
2. **Benchmarks** compare against the C reference. Measure CPU time,
   peak RAM (max RSS) and throughput on the same machine and input.
   Publish the numbers in the package README with date, machine and
   versions. **A package that is slower or uses more RAM than its
   reference is not done.** Record the gap and its cause, and keep the
   package `in progress` until it is closed or the owner accepts it.
3. **Fuzzing** covers every parser that reads network or file input.
   Fuzz until no crash or hang remains, and keep the corpus.
4. **A verification table** in the package README is up to date. It
   records what was tested, where and how:

```md
## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-20 | not run | not run | |
| Interop: OpenSSH 10.2 | pass 2026-12-20 | not run | not run | ed25519, ecdsa-p256, rsa-sha2-512 |
| Benchmark vs reference | done 2026-12-21 | not run | not run | see Benchmarks |
| Fuzz: packet parser | 8 h, 0 crashes | n/a | n/a | corpus in testdata/fuzz |
| check-cross | builds | builds | fails: missing ffi | |
```

Write "not run" for checks that were not run. Never claim a check
passed if it did not run.

## Licenses of the references

Onaz is zlib-licensed. The owner allows reading any reference
regardless of its license (including LGPL and GPL), as a design
reference to port from, never copying code.

One caution: in the legal sense, a "clean room" means the person
writing the new code never saw the original. Reading copyleft code
and then porting from it is not a clean room in that sense. Where a
permissive reference is just as good, prefer it.
