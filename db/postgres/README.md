# onaz:db/postgres — sans-I/O PostgreSQL 18+ client (Phase 1)

Pure-Odin PostgreSQL frontend/backend protocol client. The protocol core is
OS-agnostic and sans-I/O; a thin blocking driver adds sockets and TLS.

## Architecture

```
application / blocking driver (driver_blocking.odin)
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

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check db/postgres` (vet flags) | pass 2026-12-17 | pass (cross-check) 2026-12-17 | pass (cross-check) 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
| Unit tests (`odin test`, bad-memory define) | pass 2026-12-17 | not run | not run | 13 tests: 3.2/3.0 startup, PG 17 reject, RFC 7677 SCRAM and PLUS vector, 100-query pipeline, codecs, COPY/NOTIFY/error, pool policies, corrupt fuzz |
| Corrupt backend fuzz | 500 mutations in unit test, 0 panics | n/a | n/a | long-running fuzz not run |
| Live interop: PostgreSQL 18+ / pgbouncer | not run | not run | not run | no server in this environment |
| Benchmark vs libpq/pg.zig | not run | not run | not run | Phase 1 |
