# Port plan: new protocol, database, compression and terminal packages

Status: plan, not started. Written 2026-12-16.

This page tells an agent (or a person) how to add nine new packages
to Onaz. For each one it gives the expected result, its scope, the
existing implementation to learn from, and when the package counts
as done.

Read all of "Rules for every package" before you start any package.
Then read the section for your package.

Progress, decisions and open questions are tracked in
[.agents/handover.md](../.agents/handover.md). Read it first, and
update it at the end of every session.

## Why these packages exist

Onaz is an Odin collection that exists to end dependency hell. An
application should get what it needs from Odin's `core:`, stable
`vendor:` packages and Onaz, and nowhere else.

These packages are **general purpose**. They are not built for one
application. Never name, assume or shape an API around a specific
consumer. If an idea only makes sense for one app, it belongs in that
app, not in Onaz.

The packages, in build order:

| # | Package | What it is | How it is made |
| --- | --- | --- | --- |
| 1 | `db/sqlite` | SQLite | C binding |
| 2 | `compress/zstd` | Zstandard decoder and encoder | Pure Odin port |
| 3 | `net/ssh` | SSH client and server, agent, forwarding, key files | Pure Odin port |
| 4 | `net/sftp` | SFTP v3 client and server | Pure Odin port |
| 5 | `term` (+ `term/widget`) | Terminal UI: I/O, input, rendering, layout, widgets, prompts | Pure Odin port |
| 6 | `db/postgres` | PostgreSQL client | Pure Odin port |
| 7 | `db/mysql` | MySQL and MariaDB client | Pure Odin port |
| 8 | `db/turso` | Turso database, fully featured | Pure Odin port |
| 9 | `db` | Thin shared SQL layer over 1, 6, 7, 8 (at most 1% overhead) | Pure Odin |

Build in this order unless the owner says otherwise. Later packages
reuse earlier ones (for example `db/mysql` can use `compress/zstd`
for protocol compression).

## Rules for every package

### Port style: a design reference, not a line-by-line copy

Each package names a **reference implementation**. Learn its protocol
logic, state handling, buffer and window sizes, and edge cases. Then
write idiomatic Odin that follows Onaz rules.

- Do **not** copy the reference's file split, names or C idioms.
- Where the reference is slow or wasteful, do better. Each section
  lists known improvements.
- When the reference and the spec (RFC or protocol document) disagree,
  follow the spec. Note the difference in the package README.

### Ranking rule: speed and low resource use first

The references were chosen for **runtime performance with low CPU and
low RAM use**, not for popularity or stability. Keep that priority:

1. Correctness and security.
2. Low CPU and low RAM.
3. Simple, readable code.
4. Features beyond the stated scope.

**The bar is extreme speed.** Every package must be at least as fast
as its reference, and use no more CPU and RAM. "Fast enough" is not
the goal. Where the reference wastes work (copies, allocations per
packet, locks, extra syscalls), do better, and show it in the
benchmarks.

### Two API tiers in every package

Every package exposes both tiers. The high tier is built **only** on
the public low tier, never on private shortcuts.

- **Low level (performance).**
  - Caller-owned buffers. No hidden allocation.
  - Results are borrowed and stay valid only until the next call on
    the same object. Document this on each procedure.
  - Every protocol step is visible and controllable (for example:
    start key exchange, send one request, read one reply).
- **High level (convenience).**
  - Short one-call helpers, such as `ssh.run(host, cmd)` or
    `db.query_all(...)`.
  - They take an allocator and may allocate with it.
  - They hide the protocol steps and pick sensible defaults.

### Onaz conventions

These come from the Onaz root README and apply here too:

- Each package has one responsibility.
- A package may import Odin built-ins, stable `vendor:` packages and
  its Onaz siblings through `onaz:`. No other dependency.
- Callers control memory and handle errors. Return errors; never
  panic on bad input from the network or from files.
- Application code belongs in the consuming project, not in Onaz.
- `just check`, `just test` and `just check-cross` must pass.

### Platforms: Linux first, then Windows, then macOS

1. **Linux.** Required for "done". Test on glibc. Musl must at least
   build.
2. **Windows.** Next.
3. **macOS.** Last.

Follow the "Core / Backend Isolation" rule in `AGENTS.md`: protocol
cores are OS-agnostic, with no `foreign` imports and no `*_linux.odin`
or `*_windows.odin` files. OS-specific code lives only in the drivers
and backends, selected at compile time. This way later platforms need
new drivers, not a rewrite. Only Linux has to be tested now. `just check-cross` is
not a requirement for done, but run it and record the result.

### When a package is done

A package is done when all four of these hold on Linux:

1. **Interop tests** pass against real peers. Each section names
   them, such as OpenSSH, PostgreSQL, MySQL, MariaDB, sqld and the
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

### What already exists: reuse it, do not rewrite it

These were checked in Odin `dev-2026-12-nightly` and in Onaz. Use
them instead of new code:

| Need | Use |
| --- | --- |
| Hashes | `core:crypto/sha2`, `sha3`, `blake2b`, `core:crypto/legacy/sha1`, `core:crypto/legacy/md5`, `core:crypto/hmac`, `core:crypto/hkdf`, `core:crypto/pbkdf2` |
| Key exchange | `core:crypto/x25519`, `core:crypto/x448`, `core:crypto/ecdh` (secp256r1, secp384r1), `core:crypto/mlkem` (ML-KEM-512/768/1024) |
| Signatures | `core:crypto/ed25519`, `core:crypto/ecdsa` (secp256r1, secp384r1), `core:crypto/rsa` (PKCS#1 v1.5 `sign_pkcs1`/`verify_pkcs1`, PSS, OAEP, keygen) |
| Ciphers | `core:crypto/aes` (incl. CTR, GCM), `core:crypto/chacha20`, `core:crypto/poly1305`, `core:crypto/chacha20poly1305` |
| TLS | `core:crypto/tls` (TLS 1.3 client), `onaz:crypto/tls12` (TLS 1.2 client fallback, same socket shape) |
| Key formats | `core:encoding/pem`, `core:encoding/asn1`, `core:encoding/base64` |
| Data formats | `core:encoding/json`, `onaz:encoding/protobuf` |
| Checksums | `core:hash/xxhash` (zstd uses XXH64), `core:hash` CRC32 |
| Deflate | `core:compress/zlib`, `core:compress/deflate` (SSH `zlib@openssh.com`) |
| Networking | `core:net`, `onaz:net/loop`, `onaz:net/dial`, `onaz:net/dns`, `onaz:net/http`, `onaz:net/ws` |
| Terminal | `core:sys/posix` (termios), `core:terminal`, `core:terminal/ansi`, `core:unicode/utf8` (graphemes) |

**Missing from core.** Each gap is owned by the package that needs it:

- **bcrypt_pbkdf and Blowfish.** OpenSSH uses these to encrypt private
  keys. Add them as `onaz:crypto/blowfish` and
  `onaz:crypto/bcrypt_pbkdf`, built for `net/ssh`.
- **P-521.** Not in `core:crypto/ecdsa` or `ecdh`. Leave out
  `ecdsa-sha2-nistp521` and `ecdh-sha2-nistp521` until core has the
  curve. Note the gap in the README.
- **sntrup761.** Not in core. Leave out
  `sntrup761x25519-sha512@openssh.com`. Use
  `mlkem768x25519-sha256` as the post-quantum key exchange instead.

If you find another gap, put the fix in the right shared package. Do
not hide private copies inside one package.

### I/O model: sans-I/O core plus thin drivers (decided)

Every protocol package (`net/ssh`, `net/sftp`, `db/postgres`,
`db/mysql`, and the TLS core below) is split in two.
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

### Speed rules for the core/driver boundary

The split itself costs almost nothing, if the boundary is crossed
with big pieces of work. This matches the "Zero-Cost Platform
Boundary" rule in `AGENTS.md`.

[benchmarks.md](benchmarks.md) measured it (2026-12-16). Parsing a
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

### Multi-core: one loop per thread, nothing shared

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

**Gap to fix in `net/loop`:** `listen` takes only a TCP
`net.Endpoint` (checked). Add Unix socket listening, so a server
behind nginx on the same machine can skip the TCP stack.

### TLS needs a sans-I/O core first

Neither existing TLS package fits an async driver (checked):

- `core:crypto/tls` (TLS 1.3 client) owns the `net.TCP_Socket`, calls
  `net.recv_tcp` and `net.send_tcp` itself, and runs two worker
  threads with channels (`tls_worker.odin`).
- `onaz:crypto/tls12` (TLS 1.2 client) takes the socket in
  `client_handshake` and writes with `net.send_tcp`.

Both work with the blocking driver today. For the `net/loop` driver,
Onaz needs a TLS core that turns encrypted bytes into plain bytes and
back, with no socket and no threads. Write it as `onaz:crypto/tls`,
TLS 1.3 first. Build it before `db/postgres`, the first package that
needs it. Reshaping the existing `crypto/tls12` to fit is a separate
change; ask the owner first.

Until this core exists, `db/postgres` and `db/mysql` cannot use TLS on
async connections. Only the client side is needed: the owner's servers
sit behind a load balancer and nginx, which handle TLS for incoming
connections.

### Licenses of the references

Onaz is zlib-licensed. The owner allows reading any reference
regardless of its license (including LGPL and GPL), as a design
reference to port from, never copying code.

One caution: in the legal sense, a "clean room" means the person
writing the new code never saw the original. Reading copyleft code
and then porting from it is not a clean room in that sense. Where a
permissive reference is just as good, prefer it. Every reference
named as **primary** in this plan is permissive.

## 1. `db/sqlite`: pure Odin port of SQLite

**Goal.** A full port of SQLite to pure Odin, with no C. It must read
and write files that the official SQLite reads and writes, run the
same SQL, and give the same results.

**References:**

- **Primary:** the SQLite C source (<https://sqlite.org/src>, public
  domain). Port its design, not its file layout.
- **Specs:**
  - File format: <https://www.sqlite.org/fileformat2.html>
  - Bytecode engine (VDBE) opcodes: <https://www.sqlite.org/opcode.html>
  - SQL language: <https://www.sqlite.org/lang.html>
- **Rewrite reference:** Turso (<https://github.com/tursodatabase/turso>,
  MIT, written in Rust). It is a full SQLite-compatible rewrite, so it
  shows how to split SQLite's parts in a modern language.

**Layers** (the same as SQLite's own split):

```
 SQL text ─▶ tokenizer ─▶ parser ─▶ code generator ─▶ bytecode (VDBE)
                                                          │
                                        virtual machine ◀─┘
                                                │
                                             B-tree
                                                │
                                      pager (cache, journal, WAL)
                                                │
                                      VFS  ◀── the only layer that
                                                touches files and locks
```

- **Sans-I/O:** the VFS is the I/O boundary. Everything above it
  never touches a file, lock or clock. Provide a Linux VFS driver
  first, then Windows, then macOS, plus an in-memory VFS for tests.

**Scope:** all of SQLite. That includes SQL, transactions, rollback
journal and WAL, the file format, indexes, triggers, views, CTEs,
window functions, JSON functions, FTS5, R-Tree, the query planner and
`ANALYZE`. Record any part that is left out, with a reason, in the
package README.

**Low tier.** Prepared statements, `bind_*`, `step`, `column_*`
returning borrowed slices (valid until the next `step` or `reset`),
explicit `reset` and statement reuse.

**High tier.** `exec`, `query_all` into caller-allocated rows,
`with_transaction`.

**Done:**

- **Tests.** Pass sqllogictest (<https://www.sqlite.org/sqllogictest>).
  Port SQLite's own TCL tests where practical.
- **File interop.** Files written by Odin open in the official
  `sqlite3`, and the reverse, both with and without WAL.
- **Benchmarks.** Compare against the official C SQLite with its
  `speedtest1` workload: CPU time, peak RAM and file size.
- **Fuzzing.** Fuzz the SQL parser and the file reader, including
  corrupt database files.

## 2. `compress/zstd`: pure Odin port

**Goal.** A full Zstandard (RFC 8878) decoder and encoder in pure
Odin, decoder first.

**References:**

- **Decoder, primary:** `doc/educational_decoder/zstd_decompress.c`
  in <https://github.com/facebook/zstd> (BSD or GPLv2 dual). It is
  2,338 lines (counted), written for clarity and follows the spec. It
  has no streaming API and no checksum check. You add both.
- **Decoder, speed:** `lib/decompress/` in the same repo (about 7.3k
  lines). Take its table layouts and its Huffman and FSE fast paths
  once the clear version passes its tests.
- **Encoder:** `lib/compress/` (about 24.4k lines). Port the `fast`
  and `dfast` strategies first (levels 1 to 4). Higher strategies
  come later and only if needed.

**Memory facts** (measured with libzstd's own estimate functions):

| Level | Compression context | Compression stream |
| --- | --- | --- |
| 1 | 569 KB | 1.3 MB |
| 3 | 1.3 MB | 3.6 MB |
| 9 | 12.8 MB | 17 MB |
| 12 | 50 MB | 54 MB |
| 15 to 19 | 66 MB | 70 MB |

- A decompression context is about 33 KB. A streaming decoder is
  about 545 KB with a 128 KB window and about 1.4 MB with a 1 MB
  window.
- libzstd allows windows up to 2^27 bytes (128 MB) by default.
  **Make the maximum window a caller setting**, with a low default,
  so a hostile frame cannot force a large allocation.

**Scope:**

- Frames, skippable frames, content checksum (XXH64 via
  `core:hash/xxhash`), streaming decode and encode, one-shot helpers.
- Dictionaries: decode support is in scope. Dictionary training is
  out of scope for now.
- Multithreaded compression is out of scope for now. libzstd says
  more workers cost more memory.

**Done.** Round trips both ways with the `zstd` command-line tool
(Odin compresses and `zstd -d` decompresses, and the reverse) on a
varied corpus. Benchmarks against libzstd at levels 1, 3 and 4 for
speed, ratio and peak RAM. Fuzz the decoder on frame input.

## 3. `net/ssh`: full SSH, client and server

**Goal.** Everything the SSH protocol needs, for both client and
server, in pure Odin.

**Scope:**

- **Transport.** Version exchange, binary packets, key exchange and
  re-keying, **strict key exchange** (the Terrapin fix,
  CVE-2023-48795; see OpenSSH `PROTOCOL` section 1.9), `ext-info`
  (RFC 8308).
- **Authentication.** Public key, password, keyboard-interactive
  (RFC 4256), host-based (optional), OpenSSH certificates
  (`PROTOCOL.certkeys`).
- **Connection.** Channels with flow control, `exec`, `shell`, PTY
  requests, environment, signals, exit status, subsystems (used by
  `net/sftp`), `eow@openssh.com`.
- **Forwarding.** Local and remote TCP forwarding, Unix socket
  forwarding, X11 forwarding (optional), `tun@openssh.com`
  (optional).
- **Agent.** An ssh-agent client and agent forwarding
  (`PROTOCOL.agent` and the IETF ssh-agent draft).
- **Keys.** Read and write OpenSSH private keys (`PROTOCOL.key`),
  including encrypted ones (bcrypt_pbkdf plus AES), PEM and PKCS#8
  keys, public keys, `authorized_keys`, `known_hosts` (including
  hashed entries), fingerprints (SHA-256 and MD5).
- **Server side.** Accept connections, authenticate users through
  caller-supplied callbacks, and serve channels. The package does not
  spawn shells itself; the caller decides what a channel runs.

**Algorithms.** Implement these, modern first:

| Kind | Algorithms |
| --- | --- |
| Key exchange | `mlkem768x25519-sha256`, `curve25519-sha256`, `ecdh-sha2-nistp256`, `ecdh-sha2-nistp384`, `diffie-hellman-group16-sha512`, `diffie-hellman-group14-sha256`, `diffie-hellman-group-exchange-sha256` |
| Host and user keys | `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `rsa-sha2-512`, `rsa-sha2-256`, plus their certificate forms |
| Ciphers | `chacha20-poly1305@openssh.com`, `aes256-gcm@openssh.com`, `aes128-gcm@openssh.com`, `aes256-ctr`, `aes192-ctr`, `aes128-ctr` |
| MACs | `hmac-sha2-512-etm@openssh.com`, `hmac-sha2-256-etm@openssh.com`, `hmac-sha2-512`, `hmac-sha2-256` |
| Compression | `none`, `zlib@openssh.com` |

- **Legacy, off by default:** `ssh-rsa` (SHA-1 signatures),
  `aes*-cbc`, `hmac-sha1`, `diffie-hellman-group14-sha1`. The caller
  must opt in explicitly.
- **Left out until core has the primitive:** P-521 algorithms and
  `sntrup761x25519-sha512@openssh.com` (see "Missing from core").
- `chacha20-poly1305@openssh.com` is **not** the standard AEAD. It
  uses two ChaCha20 keys (one for the length, one for the payload)
  and Poly1305 directly. Read `PROTOCOL.chacha20poly1305` and build
  it from `core:crypto/chacha20` and `core:crypto/poly1305`.

**References:**

- **Primary, client and server:** Dropbear
  (<https://github.com/mkj/dropbear>, MIT). It is the smallest clear
  SSH implementation in C: one thread, one event loop, small buffers.
  Read `cli-*.c` for the client, `svr-*.c` for the server, and the
  shared `packet.c`, `common-kex.c`, `common-session.c` and
  `common-channel.c`. Its defaults (in `src/default_options.h`,
  checked): receive window 24,576 bytes, maximum received payload
  32,768 bytes, maximum sent payload 16,384 bytes.
- **Spec check and features Dropbear lacks:** OpenSSH
  (<https://github.com/openssh/openssh-portable>, BSD/ISC). Use it for
  the agent protocol, certificates, `known_hosts` hashing, key-file
  formats (`sshkey.c`, `PROTOCOL.key`) and every `PROTOCOL*` file. It
  is too large and tangled to port as a whole.
- **Second opinion:** libssh2 (<https://github.com/libssh2/libssh2>,
  BSD-3). Its non-blocking style (return "again" and resume) is a
  useful contrast, but it adds complexity. Do not copy that style.
- **Specs:** RFC 4250 to 4254 (architecture, auth, transport,
  connection), 4256, 4344 (CTR), 4419 (DH group exchange), 5647
  (GCM), 5656 (ECC), 8268 (more DH groups), 8308, 8332 (RSA SHA-2),
  8709 (Ed25519), 8731 (Curve25519), 9142 (key-exchange update), and
  the OpenSSH `PROTOCOL*` files.

**Window sizes.** Dropbear's small window saves RAM but limits
throughput on slow, distant links. OpenSSH uses 32 KiB packets and a
64-packet (2 MiB) window per session channel (`channels.h`, checked).
Make the window and maximum packet size caller settings per channel.
Default to Dropbear-like small values in the low tier, and document
the throughput trade-off.

**Improvements over the references:**

- No allocation per packet. Use one receive buffer and one send buffer
  per connection, sized from the negotiated maximums.
- Decrypt and verify in place.

**Done.** Interop tests against OpenSSH `sshd` (as client) and OpenSSH
`ssh` (as server), and against Dropbear, covering every algorithm in
the table, agent forwarding, port forwarding, re-keying and encrypted
key files. Benchmarks against OpenSSH and Dropbear: bulk transfer
throughput, CPU per GB, handshake time and peak RAM per connection.
Fuzz the packet parser, key-exchange messages, key-file parsers,
`known_hosts` and `authorized_keys`.

## 4. `net/sftp`: SFTP v3 client and server

**Goal.** An SFTP version 3 client and server on top of `net/ssh`'s
subsystem channel, built for throughput.

**References:**

- **Client, primary:** OpenSSH `sftp-client.c` (ISC, 3,114 lines,
  counted). It pipelines requests: up to 64 requests of 32 KiB each
  in flight, about 2 MiB (`DEFAULT_NUM_REQUESTS` and
  `DEFAULT_COPY_BUFLEN`, checked). Downloads start with 1 request in
  flight and grow by one per data reply.
- **Server, primary:** OpenSSH `sftp-server.c` (2,176 lines,
  counted).
- **Second opinion:** libssh2 `src/sftp.c`. It uses a byte budget for
  read-ahead and copies write chunks, so it allocates more per packet.
- **Spec:** draft-ietf-secsh-filexfer-02 (SFTP v3) and section 4 of
  OpenSSH's `PROTOCOL`. Support the common `@openssh.com` extensions:
  `posix-rename`, `statvfs`, `fstatvfs`, `hardlink`, `fsync`,
  `lsetstat`, `limits`, `expand-path`, `copy-data`, `home-directory`
  and `users-groups-by-id`.

**Improvements over OpenSSH:**

- Use a preallocated array of request slots, sized by the pipeline
  depth. OpenSSH allocates a new request and buffer for every
  request.
- Match replies to requests by slot index, not by a linear list scan.
- Write file blocks with positional writes (`pwrite`). OpenSSH calls
  `lseek` and then `write` for each block.
- Make the pipeline depth and block size caller settings. Use
  `limits@openssh.com` to learn the server's maximums.

**Scope.** All v3 requests (open, read, write, stat family, directory
listing, mkdir, rmdir, remove, rename, symlink, readlink, realpath)
plus the extensions above. The high tier adds recursive upload,
download and resume.

**Done.** Interop with OpenSSH `sftp-server` (as client) and the
OpenSSH `sftp` client (as server). Benchmarks against the OpenSSH
`sftp` client on the same link: throughput, CPU and peak RAM for one
large file and for many small files. Fuzz the reply and request
parsers.

## 5. `term` and `term/widget`: terminal UI

**Goal.** A terminal UI library in two layers:

- **`term`** handles raw mode, input events, the cell buffer and the
  diff renderer.
- **`term/widget`** handles layout, widgets and prompts.

It must cover what a ratatui + crossterm + inquire stack covers. It
is separate from `onaz:ui`, which paints pixels and does not render
into a terminal.

**References:**

- **`term`, primary:** libvaxis (<https://github.com/rockorager/libvaxis>,
  MIT, written in Zig). It is the only candidate with all of these:
  - A double-buffered cell diff (`Vaxis.zig`).
  - Synchronized output (mode 2026, `?2026h`/`?2026l` in
    `ctlseqs.zig`, checked).
  - The kitty keyboard protocol, bracketed paste and SGR mouse.
  - A Windows console backend (`WindowsTty` in `tty.zig`, checked).
  - No terminfo: it learns features by querying the terminal.

  Port `Parser.zig`, `tty.zig`, the screen code and the render part
  of `Vaxis.zig`. Skip the image (kitty graphics) code until later.
- **`term`, small C reference:** termbox2
  (<https://github.com/termbox/termbox2>, MIT, one 4,319-line
  header). Its cell diff and single buffered write are simple to read.
  It has no Windows support, no mode 2026, no bracketed paste and no
  kitty keyboard (checked).
- **`term/widget`, primary:** ratatui
  (<https://github.com/ratatui/ratatui>, MIT, written in Rust). Port
  its constraint layout:
  - Split an area into rows or columns with `Length`, `Min`, `Max`,
    `Percentage`, `Ratio` and `Fill` constraints.
  - Port its `Buffer` and widgets: block and borders, paragraph with
    wrapping, list, table, tabs, gauge, line gauge, sparkline, bar
    chart, scrollbar and clear.
- **Prompts:** follow the inquire crate's set: text, password,
  confirm, select, multi-select and editor launch.

**Rules:**

- Render one frame as one write, wrapped in mode 2026 when the
  terminal supports it.
- Redraw only changed cells. Reuse both cell buffers between frames
  and resize them only when the terminal size changes.
- Measure text width by grapheme cluster with `core:unicode/utf8`,
  not by byte or rune count.
- Startup queries must use a short timeout, so a terminal that never
  answers does not hang startup.
- Always restore the terminal (raw mode, alternate screen, cursor,
  mouse and keyboard modes) on normal exit, on error and on signals.

**Done.** Tests feed recorded input byte streams to the parser and
compare rendered buffers with expected output. Test by hand in at
least Ghostty or kitty, foot, xterm and the Linux console, and record
the results in the verification table. Benchmark full-screen redraws
and small updates against termbox2 and ratatui: bytes written per
frame, CPU per frame and peak RAM. Fuzz the input parser.

## 6. `db/postgres`: PostgreSQL client

**Goal.** A PostgreSQL client for frontend/backend protocol 3, with
pipelining and the binary format.

**Versions (owner decision):**

- **Server:** PostgreSQL 18 and newer. After login, read
  `server_version` and refuse an older server with a clear error.
- **Protocol:** request the newest version the client knows (3.2
  today). Accept a downgrade to 3.0 through `NegotiateProtocolVersion`,
  because poolers such as pgbouncer may speak only 3.0 in front of an
  18+ server. Never use 3.1: it is reserved and was never used.
- **Per connection:** store the negotiated protocol and the server
  version on the connection. Every behavior that differs checks the
  stored protocol. Today only the cancel key differs: 4 bytes in 3.0,
  variable length in 3.2 (`BackendKeyData`, `CancelRequest`).
- **Future versions:** support each new protocol minor version when
  PostgreSQL releases it. Keep version handling in one place, so adding
  a version is a small change.

**References:**

- **Protocol, primary:** libpq (part of PostgreSQL, PostgreSQL
  license, permissive). Port only the protocol 3 message layer, not
  its whole API. Pipeline mode arrived in PostgreSQL 14 and needs no
  server-side support. The docs give a worked example: 100 queries at
  300 ms round-trip time take about 30 s without pipelining and about
  0.3 s with it
  (<https://www.postgresql.org/docs/current/libpq-pipeline-mode.html>).
- **Memory design, primary:** pg.zig
  (<https://github.com/karlseguin/pg.zig>, MIT, written in Zig). Copy
  these ideas:
  - Per-connection buffers: an 8 KiB read buffer and a 2 KiB write
    buffer that grow only for large messages and shrink back.
  - Fixed space for 32 parameters or columns before allocating.
  - Rows are borrowed until the next `next()` call, with no copy.
  - Query-scoped allocators.
  - A per-connection prepared-statement cache.
- **Ideas only:** pgx (Go) and tokio-postgres (Rust), for pipelining
  and binary type decoding.

**Scope:**

- Startup, `SSLRequest` and TLS through `core:crypto/tls` with
  `onaz:crypto/tls12` as fallback. Also support direct TLS
  (available on every supported server).
- Authentication: SCRAM-SHA-256 (with SCRAM-SHA-256-PLUS channel
  binding), MD5 and cleartext.
- Simple and extended query, prepared statements, pipeline mode,
  binary and text formats for the common types.
- `COPY` in and out, `LISTEN` and `NOTIFY`, cancel requests, and
  notice handling.
- **Connection pool**, as described under "Connection pools" below.

**Done.** Interop tests against every PostgreSQL release from 18 on,
both directly and through pgbouncer (protocol 3.0). Benchmarks against libpq (with and without
pipelining) and pg.zig: queries per second, CPU per row decoded and
peak RAM. Fuzz the backend message parser.

### Connection pools (`db/postgres`, `db/mysql`)

A pool keeps opened connections and reuses them, because opening one
(TCP, TLS, login) costs milliseconds while a query costs
microseconds. Each driver has its own pool, one per loop, used only
by that loop's thread, so it needs no locks.

**Reference: PgBouncer's pool ideas** (C, ISC,
<https://github.com/pgbouncer/pgbouncer>). PgBouncer is a separate
proxy server, not a client pool, but it is the most battle-tested
PostgreSQL pooler and runs as one thread on one event loop, like this
design. Take its **ideas only**. Do not port its code (manual C
memory) or its proxy parts (client-server linking, pooling modes,
auth passthrough).

**Structure (our own, memory safe):**

```
 loop T0: pool ─ [slot][slot][slot][slot]   fixed array, made at start
                  idle stack (LIFO) ─▶ newest idle conn on top
                  waiters (FIFO)    ─▶ callers waiting for a conn
```

- Slots live in a fixed array. A checkout or return allocates
  nothing.
- Handles are generational indexes (`AGENTS.md`), so a stale handle
  is caught instead of reusing a connection by mistake.
- All timers run on the loop's own timer. No extra thread.

**Policies, from PgBouncer's `doc/config.md` (checked):**

| Policy | Rule | PgBouncer setting and default |
| --- | --- | --- |
| Reuse order | LIFO: hand out the most recently returned connection, so few connections carry the load. | `server_round_robin` = 0 (LIFO) |
| Check on checkout | Skip the check if the connection was used recently; check it otherwise. | `server_check_delay` = 30 s |
| Maximum lifetime | Close a connection older than this when it is idle. | `server_lifetime` = 3600 s |
| Idle timeout | Close a connection idle longer than this, but keep the minimum size. | `server_idle_timeout` = 600 s, `min_pool_size` = 0 |
| Pool size | Maximum connections in the pool. | `default_pool_size` = 20 |
| Reserve | When a caller has waited too long, allow a few extra connections. | `reserve_pool_size` = 0 (off), `reserve_pool_timeout` = 5 s |
| Waiting | When all connections are busy, queue the caller (FIFO) with a timeout. | `query_wait_timeout` = 120 s |
| Connect timeout | Give up opening a connection after this. | `server_connect_timeout` = 15 s |
| Reset on release | Clear session state before reuse: `DISCARD ALL` (PostgreSQL), `COM_RESET_CONNECTION` (MySQL). | `server_reset_query` = `DISCARD ALL` |

Use these as defaults, and make each one a setting. Per-loop pools
are smaller than one PgBouncer pool, so document how the size
settings divide across loops.

**One addition beyond PgBouncer:** random jitter on the maximum
lifetime, so connections opened together do not all close at once.
HikariCP does this (up to 25%).

**Other rules:**

- Each connection keeps its own prepared-statement cache. Behind
  PgBouncer in transaction mode, named prepared statements need care;
  document how the driver handles them.

**Benchmarks:** checkout and return cost in nanoseconds, and query
throughput with and without the pool.

## 7. `db/mysql`: MySQL and MariaDB client

**Goal.** A client for the MySQL wire protocol that also works with
MariaDB.

**References:**

- **Primary:** trilogy (<https://github.com/github/trilogy>, MIT).
  GitHub runs it in production. It is built in three layers:
  - A protocol layer that does no I/O.
  - A non-blocking send and receive layer.
  - A blocking layer on top.

  It needs only POSIX, libc and OpenSSL, and claims minimal dynamic
  allocation.
- **Secondary, for features trilogy lacks:** mariadb-connector-c
  (<https://github.com/mariadb-corporation/mariadb-connector-c>,
  LGPL-2.1). Read it only where trilogy has no answer. Check whether
  trilogy supports the binary protocol for server-side prepared
  statements. If it does not, this is where to look.

**Scope:**

- Handshake, TLS, and authentication with `caching_sha2_password`,
  `mysql_native_password` and MariaDB's `client_ed25519`.
- Text and binary protocols, prepared statements, multiple result
  sets.
- Protocol compression with zlib, and with zstd through
  `onaz:compress/zstd`.
- **Connection pool**, as described under "Connection pools".
- Connection attributes, `COM_RESET_CONNECTION`, `LOAD DATA LOCAL`
  (off by default, because it lets the server read client files).

**Done.** Interop tests against the MySQL LTS and current releases
and the MariaDB LTS release. Benchmarks against trilogy and
mariadb-connector-c: queries per second, CPU per row decoded and peak
RAM. Fuzz the packet parser.

## 8. `db/turso`: pure Odin port of the Turso database

**Goal.** A full port of the Turso database to pure Odin, with no
binding and no Rust. Turso is the Turso team's new SQLite-compatible
database (<https://github.com/tursodatabase/turso>, MIT, written in
Rust). It is separate from `db/sqlite`: neither package uses the
other.

**Reference:** the Turso source itself. Port its design, not its
Rust structure. Its engine lives in `core/`, and its own feature and
compatibility notes are in `README.md` and `COMPAT.md` (checked that
these exist).

**Scope: every Turso feature.** Before writing code:

1. List Turso's features from its `README.md` and `COMPAT.md`.
2. Map each feature to the part of `core/` (and other crates) that
   implements it.
3. Record the list and the map in the package README, with a status
   per feature.
4. Ask the owner before leaving any feature out.

**Sans-I/O:** the storage and network layers are the I/O boundary.
The engine above them never touches a file, socket or clock.

**Low tier.** Prepared statements, `bind_*`, `step`, `column_*`
returning borrowed slices, explicit `reset`. **High tier.** `exec`,
`query_all`, `with_transaction`.

**Done:**

- **Tests.** Port Turso's own test suites, and pass sqllogictest.
- **File interop.** Files written by the Odin port open in the
  official Turso build, and the reverse.
- **Benchmarks.** Compare against the official Turso build on the same
  workloads: CPU time, peak RAM and throughput. The speed bar applies.
- **Fuzzing.** Fuzz the SQL parser and the file reader, including
  corrupt database files.

## 9. `db`: thin shared SQL layer

**Goal.** One API over `db/postgres`, `db/mysql`, `db/sqlite` and
`db/turso`, for code that must run on any of them (migration tools,
admin tools, apps that let users pick a database). Apps that use one
database call its driver directly.

**Speed budget (owner decision): at most 1% slower than calling the
driver directly**, measured on the same workload.

**Design: a switch, nothing more.**

```odin
Conn :: union { ^postgres.Conn, ^mysql.Conn, ^sqlite.Conn, ^turso.Conn }

exec :: proc(c: Conn, sql: string) -> Error {
	switch x in c {
	case ^postgres.Conn: return postgres.exec(x, sql)
	case ^mysql.Conn:    return mysql.exec(x, sql)
	case ^sqlite.Conn:   return sqlite.exec(x, sql)
	case ^turso.Conn:    return turso.exec(x, sql)
	}
	return nil
}
```

**Rules:**

- The drivers never import `db` and never change their API to fit
  it. `db` imports the drivers, never the reverse.
- One `switch` per call that does real work (prepare, execute, next
  row). Never once per column value.
- Rows are borrowed views over the driver's own buffers. Never convert
  values into a generic boxed type, and never copy them.
- Never rewrite SQL on each call. If placeholder translation (`?` to
  `$1`) is offered, do it once at prepare time and keep the result.
- No procedure-pointer tables. Use the tagged union, as `AGENTS.md`
  requires.
- Driver-specific features (Postgres `COPY`, pipelining) stay in the
  drivers. `db` does not hide or imitate them.

**Done.** Benchmarks run the same workload through `db` and through
each native driver, and show the 1% budget is met. Tests run the same
`db` code against all four drivers.

## Open questions for the owner

None right now.

## Sources

- SQLite compile options: <https://www.sqlite.org/compile.html>
- Zstandard: <https://github.com/facebook/zstd>, RFC 8878
- Dropbear: <https://github.com/mkj/dropbear>
- OpenSSH: <https://github.com/openssh/openssh-portable> (`PROTOCOL*`,
  `sftp-client.c`, `sftp-server.c`, `channels.h`)
- libssh2: <https://github.com/libssh2/libssh2>
- libvaxis: <https://github.com/rockorager/libvaxis>
- termbox2: <https://github.com/termbox/termbox2>
- ratatui: <https://github.com/ratatui/ratatui>
- libpq pipeline mode:
  <https://www.postgresql.org/docs/current/libpq-pipeline-mode.html>
- pg.zig: <https://github.com/karlseguin/pg.zig>
- trilogy: <https://github.com/github/trilogy>
- mariadb-connector-c:
  <https://github.com/mariadb-corporation/mariadb-connector-c>
- Turso: <https://github.com/tursodatabase/turso>
