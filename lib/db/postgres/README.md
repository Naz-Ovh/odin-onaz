# onaz:db/postgres — sans-I/O PostgreSQL 18+ client (Phase 1)

Pure-Odin PostgreSQL frontend/backend protocol client. The protocol core is
OS-agnostic and sans-I/O; thin blocking (`core:net`) and async
(`onaz:net/loop`) drivers add sockets and TLS.

## Architecture

```
blocking driver (driver_blocking.odin) / async driver (driver_loop.odin)
        │  plaintext bytes
        ▼
Core (proto.odin, proto_parse.odin, messages.odin)
        │  events (borrowed slices) / send buffer
        ▼
Scram_Client (scram.odin)   Codec (codec.odin)   Pool (pool.odin)
```

- `proto.odin`: public types, `Error`, `Core`, startup/SSLRequest,
  `core_feed`, and the single-version negotiation gate.
- `proto_parse.odin`: checked backend message parsing, auth exchange,
  32-item inline column/field/parameter/format storage with allocator spills.
- `messages.odin`: frontend message builders writing straight into the
  caller's send buffer. (Split from `proto.odin` to keep files under the
  800-line cap.)
- `scram.odin`: SCRAM-SHA-256 and SCRAM-SHA-256-PLUS, MD5 and cleartext
  auth helpers.
- `codec.odin`: OIDs, binary and text decoders/encoders for bool, integers,
  floats, UUID, text, bytea and timestamps, plus the borrowed `Data_Row`
  field iterator.
- `pool.odin`: lock-free fixed-array per-loop pool policy: LIFO idle stack,
  FIFO waiter queue, generational handles, PgBouncer-style policies and
  lifetime jitter. All time is passed as `now_ms: i64`; there is no clock,
  OS call, lock or allocation on checkout/return.
- `driver_blocking.odin`: thin blocking `core:net` + `onaz:crypto/tls`
  driver with 8 KiB read / 2 KiB write buffers that grow for large messages
  and shrink back. The core files import no `core:net`, `core:os` or
  `foreign`.
- `socket_blocking.odin`: the blocking driver's socket reads and writes,
  `timeout_ms` and dead connections.
- `sanitize.odin`: zero-allocation `quote_ident_into` / `quote_literal_into`
  (standard `"` and `'` doubling, empty identifier and NUL-byte rejection),
  allocating `quote_ident` / `quote_literal` wrappers, and the `Param` union
  with direct binary extended-query Parse/Bind wire encoders.
- `tx.odin`: blocking `Tx` handles (`tx_begin`, `tx_commit`, `tx_rollback`),
  isolation/read-only/deferrable options, identifier-quoted savepoints
  (`tx_savepoint`, `tx_release`, `tx_rollback_to`) and `with_transaction`.
- `scan.odin`: `Struct_Plan($T)` pre-resolves struct fields, `` `db:"col"` ``
  tags, `db:"-"` skips, `Maybe(T)` tag offsets and field byte offsets once
  per result set. `scan_row_borrowed` is zero-allocation with borrowed
  strings/slices; `scan_row_owned` copies them with an explicit allocator.
  Strict validation covers NULL into non-`Maybe`, integer narrowing/sign
  overflow, type mismatch, UTF-8, unknown and missing columns.
- `query_params.odin`: blocking extended-query helpers `exec_params`,
  `query_all_struct` and `query_one_struct` using Parse/Bind/Describe/Execute/
  Sync so parameter values never enter SQL text. `Command_Result` carries the
  command tag (borrowed from the connection send buffer until the next call)
  and parsed affected-row count.
- `driver_loop.odin`, `driver_loop_io.odin`: async `Async_Conn` driver over
  `onaz:net/loop` + optional `onaz:crypto/tls` (TLS 1.3), with TCP and Unix
  socket connect, zero locks and zero threads inside the package. Reuses
  8 KiB read / 2 KiB write / 4 KiB TLS input buffers that grow for large
  messages and shrink back after oversized frames; queued writes use direct
  loop writes plus a lazily allocated pending buffer on backpressure.
- `driver_loop_pool.odin`: per-loop `Async_Pool`, a lock-free fixed-slot
  pool wrapping `Pool` policy state and an array of `Async_Conn` slots.
  Supports LIFO idle reuse, FIFO waiter wake-up, connect and wait-timeout
  error routing, caller- or loop-driven sweep, and asynchronous
  `DISCARD ALL` reset on release before a slot returns to the idle stack.
  All time is supplied by the caller as `now_ms: i64`.

## Protocol and server-version rules

- Client requests protocol **3.2** (`0x00030002`). It accepts a server
  downgrade to **3.0** through `NegotiateProtocolVersion`. Version 3.1 is
  reserved and is rejected with `.Unsupported_Protocol`.
- After login `ParameterStatus("server_version")` or
  `ParameterStatus("server_version_num")` is parsed and stored. Servers
  older than PostgreSQL 18 (`server_version_num < 180000`) are refused with
  `.Unsupported_Server_Version`.
- The negotiated version is stored per connection. `BackendKeyData` and
  `write_cancel_request` use a 4-byte key in protocol 3.0 and a variable
  length key (4–256 bytes from the server, up to 256 in requests) in 3.2.
- Auth: SCRAM-SHA-256 and SCRAM-SHA-256-PLUS, MD5 and cleartext.
  The core accepts caller-supplied channel binding type and bytes. The
  blocking driver derives RFC 9266 `tls-exporter` bytes with
  `tls.client_channel_binding_exporter`; PostgreSQL's server documentation
  specifies `tls-server-end-point`, so callers can supply that type/data
  directly to the core. SASLprep is not applied to passwords in Phase 1.
- Queries: simple, extended (Parse/Bind/Describe/Execute/Sync/Flush/Close),
  pipelining, COPY in/out, LISTEN/NOTIFY, notices, server errors and cancel
  requests.
- Borrowed slices in `Event` (column names, row fields, tags, copy data,
  error text) stay valid only until the next `core_feed` call.

## Pool defaults

```odin
POOL_MAX_SLOTS   :: 64
POOL_MAX_WAITERS :: 64
```

| Setting | Default | Policy |
| --- | --- | --- |
| `max_size` | 20 | Maximum ordinary connections per loop |
| `min_size` | 0 | Idle connections kept by idle eviction |
| `reserve_size` | 0 | Extra connections after `reserve_timeout_ms` |
| `reserve_timeout_ms` | 5000 | Wait before reserve connections open |
| `check_delay_ms` | 30000 | `need_check` on checkout if idle at least this long |
| `max_lifetime_ms` | 3600000 | Idle lifetime limit |
| `idle_timeout_ms` | 600000 | Idle eviction timeout |
| `wait_timeout_ms` | 120000 | FIFO waiter timeout |
| `connect_timeout_ms` | 15000 | Driver connect timeout setting |
| `lifetime_jitter_pct` | 25 | Up to +25% random max-lifetime jitter |

`pool_sweep` returns borrowed eviction records; the driver closes those
connections before the next sweep. `pool_release` returns an expired
connection directly when max lifetime is reached. Session reset
(`DISCARD ALL`) on release is a driver responsibility; the Phase 1 pool is
pure policy state. Per-loop pools divide `max_size` across loops, so a
4-loop process with `max_size = 20` has up to 80 connections total.

## Blocking driver

`connect(c, cfg, allocator)` supports `SSL_Mode.Disable`, `.Prefer`,
`.Require` and `.Direct` (ALPN `postgresql`). `exec` discards rows;
`query_all` copies rows and command tag into caller-provided allocator
memory, released with `result_destroy`. `close` sends Terminate, TLS
close_notify and frees buffers and Core spills.

`Conn_Config.timeout_ms` is the longest wait for one socket read or write,
from the open TCP connection on (TLS and login included, dialing excluded).
`0`, the default, waits forever; a negative value is `.Invalid_Argument`.
After `.Timeout` the socket is closed, so a late answer is never read. Later
calls return `.Invalid_State`, and `close` still frees everything. A commit
that timed out may or may not have been applied by the server. The pool does
no I/O: when `c.socket_open` is false, `pool_discard` the handle instead of
releasing it. The async driver does not use `timeout_ms`.

### Transactions, parameterized queries and sanitization

```odin
tx, err := tx_begin(&conn, Tx_Options{isolation = .Serializable, read_only = true})
// tx_savepoint / tx_release / tx_rollback_to validate names with quote_ident_into.
// with_transaction(conn, opts, user_data, fn) commits on .None and rolls back on error.

res, err := exec_params(&conn, "INSERT INTO t VALUES ($1, $2)", Param("a'"), Param(nil))
rows, err := query_all_struct(Row, &conn, "SELECT id, name FROM t WHERE id = $1",
    []Param{Param(i64(7))}, Scan_Options{strict_columns = true, validate_utf8 = true})
```

`Param` is `union { i16, i32, i64, f32, f64, bool, string, []u8 }`; its zero
value (`nil`) binds SQL NULL. Values are encoded as binary Bind parameters
with matching Parse OIDs (`i16` -> int2, `i32` -> int4, `i64` -> int8,
`f32` -> float4, `f64` -> float8, `bool` -> bool, `string` -> text,
`[]u8` -> bytea). SQL text is never built from values.

For dynamic DDL where parameters cannot apply, `quote_ident_into` and
`quote_literal_into` write directly into caller buffers, double embedded
quotes, reject empty identifiers with `.Invalid_Identifier` and reject
embedded `\x00` with `.Null_Byte_In_SQL`; `quote_ident` and `quote_literal`
return allocator-owned strings.

`struct_plan_build(T, cols, opts, allocator)` stores up to 32 pre-resolved
`Field_Binding` entries inline plus an optional spill slice; scan paths use
only flat field offsets and a kind tag, with no reflection or string lookup
per row. `Scan_Options.strict_columns` rejects unknown result columns
(`.Unknown_Column`) and missing required non-`Maybe` fields (`.Missing_Column`).
Scan errors include `.Null_Into_Non_Null`, `.Integer_Overflow`, `.Type_Mismatch`,
`.Invalid_UTF8`, `.No_Rows` and `.Too_Many_Rows`. `query_all_struct` returns a
slice whose `string`/`[]u8` fields are allocator-owned copies; free them with
the same allocator (`delete` on each non-empty field, then the slice).


## Async `net/loop` driver

Set `Conn_Config.quantum_safe`, `Async_Pool_Config.quantum_safe` (or the
`async_conn_init` optional `quantum_safe` argument) for X25519MLKEM768; the
state is allocated from the connection allocator only for the handshake.

`Async_Conn` owns a `Core` and an optional `tls.Client` and drives them
over one caller-owned `loop.Loop` socket. The caller keeps `Async_Conn` at
a stable address and initializes it with `async_conn_init(c, loop, cfg,
tls_cfg, callbacks, allocator)`. `tls_cfg` is `nil` for plain TCP/Unix or a
`Maybe(tls.Client_Config)`: when present the driver sends `SSLRequest`, waits
for `S`, runs the TLS 1.3 handshake, derives `tls-exporter` channel binding
when requested, and then runs startup auth (including SCRAM-SHA-256 and
SCRAM-SHA-256-PLUS).

`async_conn_connect_tcp(ep)` and `async_conn_connect_unix(path)` start a
nonblocking connection; completion, data and close arrive through
`Async_Conn_Callbacks`. `on_event` borrows an `Event` valid only for the
callback duration. `async_conn_query(sql)` sends one simple Query;
`async_conn_send_raw(wire_bytes)` sends arbitrary pipelined frontend
messages built with `write_parse`/`write_bind`/`write_execute`/`write_sync`.
`async_conn_close` sends Terminate and TLS `close_notify` best effort and
closes the socket; `async_conn_destroy` releases buffers, TLS keys and Core
spills. The package creates no threads and takes no locks in the async path.

`Async_Pool` binds `Pool` slots to `Async_Conn` instances for one loop:
`async_pool_init(p, loop, cfg, allocator)`, then `async_pool_acquire` with an
`Async_Pool_Callback` (or queues a FIFO waiter when full), and
`async_pool_release` to send `DISCARD ALL` and return the slot on `Ready`.
`async_pool_sweep(now_ms)` evicts expired idle connections and times out
waiters; callers can drive it from the loop timer or externally.

## Async driver tests

`driver_loop_test.odin` and `driver_loop_mock_test.odin` run an in-process
mock PostgreSQL 18+ protocol 3.2 server on the same `loop.Loop` (loopback
TCP and Unix sockets, with `defer`ed `/tmp` socket cleanup). They cover
startup negotiation, SCRAM-SHA-256 proof verification on the mock server,
simple queries, a 100-query pipelined batch through `async_conn_send_raw`,
and `Async_Pool` LIFO reuse, FIFO waiter wake-up after `DISCARD ALL`, and
clean teardown under a `mem.Tracking_Allocator`.

## Benchmarks

Repeatable tool: `odin run tools/bench_db_wire -collection:onaz=. -o:speed`
(process CPU time, ns/op, rows/s and peak VmHWM KiB). Measured 2026-12-17
on Linux x86_64 (`odin` dev-2026-12, `-o:speed`, single thread):

| Operation | CPU ms | ns/op | Rows/s | VmHWM KiB |
| --- | --- | --- | --- | --- |
| `core_feed` DataRow, 3 fields (binary int8 + text + bool) | 82.9 | 82.94 | 10,903,230 | 3,124 |
| `core_feed` 100-query pipeline (per query) | 121.6 | 121.65 | 8,111,530 queries/s | 3,128 |
| `Pool` checkout + return, LIFO idle, `max_size = 20` | 10.4 | 10.37 | 96,340,395 | 3,136 |
| `scan_row_borrowed` strict (5 cols, 256 B UTF-8, `validate_utf8`) | 186.9 | 186.95 | 5,127,096 | 3,136 |
| Manual strict decode of the same row | 155.6 | 155.60 | 5,716,736 | 3,136 |

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check db/postgres` (vet flags) | pass 2026-12-17 | pass (cross-check) 2026-12-17 | pass (cross-check) 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
| Unit tests (`odin test`, bad-memory define) | pass 2026-12-17 | not run | not run | 24 tests: 13 core/pool/blocking + 4 async `net/loop` + 5 T23 sanitization/scan/strict-validation/loopback mock tx-parameterized-query tests + 2 T33 fuzz corpus/100k campaign, zero leaks |
| Async `net/loop` driver | pass 2026-12-17 | cross-check builds | cross-check builds | loopback mock PG 18+ 3.2 server on same loop; TLS path uses `onaz:crypto/tls`, not exercised in this mock; no live PG in env |
| Fuzz: backend parser 100k campaign | pass 2026-12-17 | n/a | n/a | 100,000 deterministic mutated-corpus packets, 0 panics/hangs/leaks |
| Fuzz: persistent regression corpus | pass 2026-12-17 | n/a | n/a | 21 seeds, 2,024 bytes in `db/postgres/testdata/fuzz`, replayed in `fuzz_corpus_test.odin` |
| Live interop: PostgreSQL 18+ / pgbouncer | not run | not run | not run | no server in this environment |
| `tools/bench_db_wire` microbenchmarks | done 2026-12-17 | not run | not run | see Benchmarks; vs libpq/pg.zig not run |
