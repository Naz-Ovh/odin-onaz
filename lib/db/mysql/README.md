# db/mysql

Pure-Odin, OS-agnostic MySQL and MariaDB wire-protocol client. The protocol
core is sans-I/O; the only OS code is the thin blocking driver over
`core:net` in `driver_blocking.odin`.

## Layout

| File | Responsibility |
| --- | --- |
| `packet.odin` | Error enum, 4-byte classic packet header, 0xFFFFFF split-packet reassembly, length-encoded integers/strings, NUL strings, 7-byte zlib/zstd compressed framing. |
| `compress_zstd.odin` | Zstandard compressed framing dispatch, lazy bounded reusable `zstd.Encoder`/`zstd.Decoder` ownership and compression negotiation helpers. |
| `auth.odin` | `mysql_native_password`, `caching_sha2_password` fast/full auth (cleartext over TLS or RSA-OAEP), MariaDB `client_ed25519` signing, RSA public-key PEM/SPKI parsing. |
| `codec.odin` | Column definitions, text rows, binary rows with the 2-bit-offset NULL bitmap, temporal types, binary parameter encoding, `Value`/`Param` types. |
| `proto.odin` | `Client_Config`, `Event`, `Core` state machine, `core_init`/`core_reset`/`core_destroy`, `core_feed` event pump, TLS handshake integration, inline 32-column metadata before spill. |
| `proto_auth.odin` | Greeting v10 parsing, capability negotiation, handshake response/SSLRequest builders, auth-switch and caching_sha2 auth exchange. |
| `proto_result.odin` | Text/binary result-set state machine, prepared-statement metadata, multi-result sets, `LOAD DATA LOCAL` handling. |
| `proto_command.odin` | Output framing through optional TLS and compression, command writers (`COM_QUERY`, `COM_STMT_*`, `COM_RESET_CONNECTION`, `COM_PING`, `COM_QUIT`) and local-infile writers. |
| `pool.odin` | Fixed-array, lock-free per-loop pool with LIFO idle stack, FIFO waiters, generational `Pool_Handle`, PgBouncer defaults and 25% lifetime jitter. |
| `driver_blocking.odin` | Low-tier `conn_*` API and high-tier `connect`/`close`/`exec`/`query_all` over `Core` + `core:net`. |
| `socket_blocking.odin` | Blocking socket reads and writes, `timeout_ms` and dead connections. |
| `driver_loop.odin` | Async `Async_Conn` over `onaz:net/loop` for TCP and Unix sockets, plus optional TLS through `Client_Config`. |
| `driver_loop_io.odin` | Async transport buffers (8 KiB read, 2 KiB write, grow and shrink), pending writes and loop error mapping. |
| `driver_loop_pool.odin` | Per-loop `Async_Pool` binding `Pool` policy to `Async_Conn` slots with `COM_RESET_CONNECTION` on release. |
| `sanitize.odin` | Zero-allocation `quote_ident_into`/`quote_literal_into` plus allocating `quote_ident`/`quote_literal` safety helpers. |
| `tx.odin` | `Tx` transactions with isolation levels, read-only mode, savepoints and `with_transaction`. |
| `scan.odin` | Zero-overhead `Struct_Plan` field-offset/tag scanner (borrowed low tier, owned high tier, strict NULL/overflow/type/UTF-8/column validation). |
| `query_params.odin` | Binary `COM_STMT_PREPARE`/`EXECUTE`/`CLOSE` helpers: `exec_params`, `query_all_struct`, `query_one_struct`, `Query_Param`. |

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
  `Client_Config` (so TLS is enabled by `use_tls`/`tls_config`;
`quantum_safe` enables X25519MLKEM768 with handshake-scoped state) and
  `Async_Conn_Callbacks`; `async_conn_connect_tcp` and
  `async_conn_connect_unix` start a nonblocking connection. Commands
  `async_conn_query`, `async_conn_ping`, `async_conn_reset_connection`,
  `async_conn_stmt_prepare`, `async_conn_stmt_execute` and
  `async_conn_send_raw` send without blocking; results arrive through
  `on_event` and slices borrow driver buffers until the next feed.
  Each connection reuses an 8 KiB receive buffer and a 2 KiB send buffer
  that grow for large packets and shrink back after use. `async_conn_close`
  sends `COM_QUIT` best effort; `async_conn_destroy` releases all memory.

## Timeouts (blocking driver)

`Client_Config.timeout_ms` is the longest wait for one socket read or write,
from the open TCP connection on (TLS and login included, dialing excluded).
`0`, the default, waits forever; a negative value is `.Invalid_Argument`.
After `.Timeout` the socket is closed, so a late answer is never read. Later
calls return `.Invalid_State`, and `close` still frees everything. A commit
that timed out may or may not have been applied by the server. The pool does
no I/O: when `conn.has_sock` is false, `pool_discard` the handle instead of
returning it. The async driver does not use `timeout_ms`.

## Transactions, parameterized queries, sanitization and scanning

- **Transactions:** `tx_begin(&tx, conn, Tx_Options{isolation, read_only})`
  issues `SET TRANSACTION ISOLATION LEVEL ...` when requested and
  `START TRANSACTION [READ ONLY]`; `tx_commit`, `tx_rollback`,
  `tx_savepoint`, `tx_release` and `tx_rollback_to` manage the transaction
  (savepoint names are validated through `quote_ident_into`).
  `with_transaction(conn, user_data, fn, opts)` commits on success and
  rolls back on callback error.
- **Binary parameterized queries:** `exec_params(conn, sql, ..Query_Param)`
  and the struct scanners use `COM_STMT_PREPARE` -> `COM_STMT_EXECUTE` ->
  `COM_STMT_CLOSE`; `Query_Param` values are sent in MySQL's binary
  protocol and never interpolated into SQL text. `nil` encodes SQL `NULL`.
  `query_all_struct` and `query_one_struct` return owned structs
  (`No_Rows`/`Too_Many_Rows` for the single-row variant); free them with
  `struct_value_destroy`/`struct_values_destroy` or an arena.
- **Sanitization:** `quote_ident_into` wraps identifiers in backticks and
  doubles embedded backticks (rejects empty identifiers and NUL bytes).
  `quote_literal_into` wraps strings in single quotes, doubles `'` (safe
  in both default mode and `NO_BACKSLASH_ESCAPES`) and escapes
  backslash/CR/LF/Ctrl-Z with backslash sequences for default-mode exactness;
  under `NO_BACKSLASH_ESCAPES` those sequences stay injection-safe literal
  backslash+char, so use binary parameters for exact data in that mode.
  Both reject embedded NUL bytes. The allocating wrappers `quote_ident` and
  `quote_literal` take an allocator.
- **Zero-overhead struct scanning:** `struct_plan_build($T, cols, opts)`
  resolves `db:"name"` / `db:"-"` tags, field byte offsets and
  `Maybe(V)` payload/tag offsets once per result set via
  `type_info_of(T)`. Per row, `scan_binary_row_borrowed` and
  `scan_text_row_borrowed` do zero heap allocation and borrow
  strings/`[]u8` until the next row; `*_owned` copies them with the
  caller's allocator. Strict validation rejects NULL into non-`Maybe`
  (`Null_Into_Non_Null`), integer narrowing overflow
  (`Integer_Overflow`), incompatible types (`Type_Mismatch`), invalid
  UTF-8 when `Scan_Options.validate_utf8` is set (`Invalid_UTF8`), and
  unknown/missing columns when `Scan_Options.strict_columns` is set
  (`Unknown_Column`/`Missing_Column`).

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
- Compression: supports zlib through `core:compress/deflate` and Zstandard
  through `onaz:compress/zstd` via `Compression_Mode { None, Zlib, Zstd }`.
  Set `Client_Config.compress_zstd` (optional `zstd_compression_level`, default
  3, clamped to 1..4) to negotiate `CLIENT_ZSTD_COMPRESSION_ALGORITHM`;
  when both `compress_zstd` and `compress_zlib` are set, zstd is preferred if
  the server advertises it, otherwise the client falls back to zlib. The
  1-byte zstd level follows the connection attributes in
  `HandshakeResponse41`. Compressed frames use the same 7-byte header
  (3-byte compressed length, 1-byte sequence, 3-byte uncompressed length).
  Payloads under 50 bytes or compressed output that is not smaller are sent
  raw with uncompressed length 0. The zstd encoder/decoder are allocated
  lazily only when zstd is negotiated, reused across packets, destroyed in
  `core_destroy`/`core_reset` (zero idle cost when unused), and the decoder
  bounds the frame window with `max_window_size`.

## Compression

- Classic MySQL compressed framing wraps classic packets in 7-byte frames.
  The compressed sequence id is a single shared counter reset to 0 at the
  start of each command and incremented for every compressed frame in either
  direction.
- `.Zlib` uses the reusable `core:compress/deflate` deflater.
- `.Zstd` uses a reusable lazy `onaz:compress/zstd` encoder/decoder with an
  8 MiB decompression window bound.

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

Repeatable tool: `odin run tools/bench_db_wire -collection:onaz=. -o:speed`
(process CPU time, ns/op, rows/s and peak VmHWM KiB). Measured 2026-12-17
on Linux x86_64 (`odin` dev-2026-12, `-o:speed`, single thread):

| Operation | CPU ms | ns/op | Rows/s | VmHWM KiB |
| --- | --- | --- | --- | --- |
| `core_feed` text row (5 cols) | 84.2 | 84.17 | 11,798,804 | 3,152 |
| `core_feed` binary row (5 cols) | 143.8 | 143.83 | 6,687,986 | 3,152 |
| zstd frame round-trip (1 KiB payload, level 3) | 2,471.5 | 49,430.60 | 20,156 frames/s | 4,008 |
| `Pool` checkout + return, LIFO idle, `max_size = 20` | 128.5 | 128.46 | 7,784,459 | 3,220 |
| `scan_binary_row_borrowed` strict (5 cols, `validate_utf8`) | 32.0 | 31.99 | 31,257,851 | 3,220 |
| Manual strict decode of the same 5 `Value` fields | 15.5 | 15.53 | 64,385,265 | 3,220 |

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | 31 tests: handshake/attrs, native/caching_sha2/ed25519, text/binary rows, prepared statements, multi-results, LOAD DATA LOCAL, zlib, zstd negotiation/level/fallback/frames/corrupt/mock-server query, pool, blocking-driver loopback, async loop TCP/Unix/prepared, Async_Pool LIFO/waiter/reset/timeout/sweep, sanitizer, `Struct_Plan` scanner/validation/owned scans, transactions/savepoints/`with_transaction`, binary `exec_params`/`query_*_struct`, T33 persistent fuzz corpus/100k campaign; zero leaks |
| `odin check` (Linux) | pass 2026-12-17 | n/a | n/a | `-no-entry-point` with full vet flags |
| Cross-check | n/a | pass 2026-12-17 | pass 2026-12-17 | `odin check -target:windows_amd64` and `-target:darwin_arm64` |
| Interop: MySQL/MariaDB | not run | not run | not run | No live server tests in Phase 1 |
| Benchmark vs trilogy/mariadb-connector-c | not run | not run | not run | Repeatable microbenchmarks are in Benchmarks via `tools/bench_db_wire`; C reference not run |
| Fuzz: packet/compressed/row 100k campaign | pass 2026-12-17 | n/a | n/a | 100,000 deterministic mutated-corpus packets across `core_feed`, row and compressed parsers; 0 panics/hangs/leaks |
| Fuzz: persistent regression corpus | pass 2026-12-17 | n/a | n/a | 24 seeds, 2,366 bytes in `db/mysql/testdata/fuzz`, replayed in `fuzz_test.odin` |
