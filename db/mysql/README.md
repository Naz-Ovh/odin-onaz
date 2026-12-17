# db/mysql

Pure-Odin, OS-agnostic MySQL and MariaDB wire-protocol client. The protocol
core is sans-I/O; the only OS code is the thin blocking driver over
`core:net` in `driver_blocking.odin`.

## Layout

| File | Responsibility |
| --- | --- |
| `packet.odin` | Error enum, 4-byte classic packet header, 0xFFFFFF split-packet reassembly, length-encoded integers/strings, NUL strings, 7-byte zlib compressed framing. |
| `auth.odin` | `mysql_native_password`, `caching_sha2_password` fast/full auth (cleartext over TLS or RSA-OAEP), MariaDB `client_ed25519` signing, RSA public-key PEM/SPKI parsing. |
| `codec.odin` | Column definitions, text rows, binary rows with the 2-bit-offset NULL bitmap, temporal types, binary parameter encoding, `Value`/`Param` types. |
| `proto.odin` | `Client_Config`, `Event`, `Core` state machine, `core_init`/`core_reset`/`core_destroy`, `core_feed` event pump, TLS handshake integration, inline 32-column metadata before spill. |
| `proto_auth.odin` | Greeting v10 parsing, capability negotiation, handshake response/SSLRequest builders, auth-switch and caching_sha2 auth exchange. |
| `proto_result.odin` | Text/binary result-set state machine, prepared-statement metadata, multi-result sets, `LOAD DATA LOCAL` handling. |
| `proto_command.odin` | Output framing through optional TLS and compression, command writers (`COM_QUERY`, `COM_STMT_*`, `COM_RESET_CONNECTION`, `COM_PING`, `COM_QUIT`) and local-infile writers. |
| `pool.odin` | Fixed-array, lock-free per-loop pool with LIFO idle stack, FIFO waiters, generational `Pool_Handle`, PgBouncer defaults and 25% lifetime jitter. |
| `driver_blocking.odin` | Low-tier `conn_*` API and high-tier `connect`/`close`/`exec`/`query_all` over `Core` + `core:net`. |
| `driver_loop.odin` | Async `Async_Conn` over `onaz:net/loop` for TCP and Unix sockets, plus optional TLS through `Client_Config`. |
| `driver_loop_io.odin` | Async transport buffers (8 KiB read, 2 KiB write, grow and shrink), pending writes and loop error mapping. |
| `driver_loop_pool.odin` | Per-loop `Async_Pool` binding `Pool` policy to `Async_Conn` slots with `COM_RESET_CONNECTION` on release. |

## API tiers

- **Low tier:** caller owns `Core` and its receive/send buffers. `core_feed`
  consumes at most one logical server packet per call and returns one `Event`;
  `Value.bytes`, `Event.row`, and `Column_Def` strings borrow the receive or
  internal pending buffer and stay valid only until the next `core_feed`.
  Command writers write directly into the caller's `send_buf` and return
  `Output_Too_Small` without changing state when it is too small.
- **High tier:** `connect`, `close`, `exec`, and `query_all` allocate a
  `Conn`/`Query_Result` with the caller's allocator. `query_result_destroy`
  frees a result.
- **Async tier:** `Async_Conn` runs on a caller-owned `onaz:net/loop`
  with zero locks and no internal threads. `async_conn_init` takes a
  `Client_Config` (so TLS is enabled by `use_tls`/`tls_config`) and
  `Async_Conn_Callbacks`; `async_conn_connect_tcp` and
  `async_conn_connect_unix` start a nonblocking connection. Commands
  `async_conn_query`, `async_conn_ping`, `async_conn_reset_connection`,
  `async_conn_stmt_prepare`, `async_conn_stmt_execute` and
  `async_conn_send_raw` send without blocking; results arrive through
  `on_event` and slices borrow driver buffers until the next feed.
  Each connection reuses an 8 KiB receive buffer and a 2 KiB send buffer
  that grow for large packets and shrink back after use. `async_conn_close`
  sends `COM_QUIT` best effort; `async_conn_destroy` releases all memory.

## Protocol notes

- Handshake v10, capability negotiation, connection attributes and optional
  `CLIENT_CONNECT_WITH_DB`. The client does not request
  `CLIENT_DEPRECATE_EOF`, so metadata and row terminators are parsed as EOF
  packets while OK terminators are also accepted.
- `Client_Config.allow_load_data_local` defaults to `false`. A server
  `0xFB` local-infile request returns `Local_Infile_Disabled` and fails the
  connection state without emitting file bytes. When explicitly enabled, the
  request filename is exposed on `Event.local_infile` and the low tier can
  stream data with `write_local_infile_data`/`write_local_infile_end`.
- Authentication:
  - `mysql_native_password`: `SHA1(password) XOR SHA1(scramble || SHA1(SHA1(password)))`.
  - `caching_sha2_password`: `SHA256(password) XOR SHA256(SHA256(SHA256(password)) || scramble)`
    (two nested hashes before the scramble, matching the MySQL fast-auth
    formula). Fast-auth `0x03` waits for OK; full-auth `0x04` sends cleartext
    over TLS or with `allow_cleartext_auth`, otherwise requests the server key
    (`0x02`) and sends RSA-OAEP (SHA-1) encrypted password XOR scramble.
  - MariaDB `client_ed25519`/`ed25519`: `SHA512(password)`, clamp the first
    32 bytes as the Ed25519 scalar, second 32 bytes as the prefix, and produce
    the standard 64-byte Ed25519 signature over the 32-byte server nonce.
- TLS uses `onaz:crypto/tls` (TLS 1.3 client). The greeting emits SSLRequest
  and starts the TLS handshake; the encrypted handshake response is sent after
  the TLS handshake completes. `Client_Config.tls_config` configures SNI and
  certificate verification; the blocking driver fills the SNI server name from
  the connect host when it is empty.
- Compression: Phase 1 supports zlib framing through `Compression_Mode { None, Zlib }`
  using `core:compress/deflate`; `Compression_Mode` is structured so a later
  `.Zstd` value can be added. Compressed frames are 7-byte headers
  (3-byte compressed length, 1-byte sequence, 3-byte uncompressed length), and
  uncompressible payloads fall back to an uncompressed body with uncompressed
  length 0.

## Pool

`Pool` is a fixed array of 128 slots for one loop/thread; checkout and return
perform no allocation. Defaults follow PgBouncer: max size 20, check delay
30 s, lifetime 3600 s, idle timeout 600 s, min size 0, reserve 0,
reserve timeout 5 s, query wait timeout 120 s, connect timeout 15 s. Per-slot
lifetime has deterministic-seedable random jitter up to 25%. Returned slots
require `COM_RESET_CONNECTION` before reuse (the caller sees `Pool_Action.Reset`,
drives the command, then calls `pool_reset_done`). Idle reaping records closed
connection ids through `pool_take_closed`; stale generational handles return
`Pool_Invalid_Handle`.

`Async_Pool` wraps one `Pool`, one `nloop.Loop` and a fixed slot array of
`Async_Conn` for that loop's thread, with no locks. `async_pool_acquire`
hands out idle slots LIFO, starts a connect for a new slot, or queues a
FIFO waiter; `async_pool_release` sends `COM_RESET_CONNECTION` before
returning the slot and waking the oldest waiter; `async_pool_sweep` reaps
expired idle slots and times out waiters; `async_pool_destroy` closes
every slot and frees pool memory.

## Benchmarks

Measured 2026-12-17 on Linux x86-64 with `odin build -o:speed` over
1,000,000 iterations per core case and 1,000,000 pooled operations
(20 slots, LIFO checkout + reset mark + return):

| Case | ns/op |
| --- | --- |
| `decode_text_row` (5 columns, 4 strings + integer) | 34.4 |
| `decode_binary_row` (8 columns, NULL bitmap, fixed + string) | 58.4 |
| `core_feed` complete text-row packet (header + decode) | 43.4 |
| `Pool` checkout or return (65.9 ns per checkout+return pair) | 67.6 |

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | 19 tests: handshake/attrs, native/caching_sha2/ed25519, text/binary rows, prepared statements, multi-results, LOAD DATA LOCAL, zlib, pool, corrupt fuzz, blocking-driver loopback, async loop TCP/Unix/prepared, Async_Pool LIFO/waiter/reset/timeout/sweep |
| `odin check` (Linux) | pass 2026-12-17 | n/a | n/a | `-no-entry-point` with full vet flags |
| Cross-check | n/a | pass 2026-12-17 | pass 2026-12-17 | `odin check -target:windows_amd64` and `-target:darwin_arm64` |
| Interop: MySQL/MariaDB | not run | not run | not run | No live server tests in Phase 1 |
| Benchmark vs trilogy/mariadb-connector-c | not run | not run | not run | Phase 1 not benchmarked yet |
| Fuzz: packet/row/compressed parser | pass 2026-12-17 | n/a | n/a | In-test deterministic corrupt-packet loop (600 iterations); no panics |
