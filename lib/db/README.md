# onaz:db — thin shared SQL layer

`onaz:db` puts one small, explicit API over the four committed database
drivers: `onaz:db/postgres`, `onaz:db/mysql`, `onaz:db/sqlite` and
`onaz:db/turso`. Applications that use one engine can still call its driver
directly for engine-specific features such as PostgreSQL `COPY` and
pipelining.

## Design rules

- **One-way imports.** `db` imports the four drivers; no driver imports `db`
  and no driver file was modified.
- **Tagged unions, zero vtables.** `Conn` is the public tagged union
  `union { ^postgres.Conn, ^mysql.Conn, ^sqlite.DB, ^turso.Conn }`. `Stmt`
  and `Row` are manual tagged unions (`driver` tag plus native handle), and
  `Rows` / `Struct_Plan` carry the native driver variants. No procedure
  pointer table or virtual dispatch exists anywhere.
- **One switch per real-work call.** Every operation dispatches on its tagged
  driver once: `exec`, `exec_params`, `prepare`, `step`, `bind_params`,
  `tx_*`, `with_transaction`, `query_all`, `query_all_struct`,
  `query_one_struct`, `scan_stmt_*` and `scan_row_*`.
- **Borrowed rows.** The low-tier `Row` view reads column text/blob slices
  straight from the native statement buffers for the current row; nothing is
  boxed into a generic heap value and bytes are only copied when the caller
  asks for `*_owned`.
- **Placeholder translation once.** PostgreSQL SQL with portable `?` is
  rewritten to `$1, $2, ...` once at `prepare` time (or once per one-shot
  `exec_params` / `query_all_struct` call because the blocking driver has no
  persistent server-side prepared handle). MySQL, SQLite and Turso receive SQL
  unchanged with no rewrite or allocation.
- **No temp allocator.** Library code uses explicit allocators and `defer`
  frees; `context.temp_allocator` never appears.

## API reference

### `db.odin` / `bind.odin` / `rows.odin`

- `Conn`, `Driver`, `Error`, `Param`, `Exec_Result`.
- `exec(c, sql, allocator) -> Error`, `exec_params(c, sql, params..) -> (Exec_Result, Error)`.
- `ping(c) -> Error`, `close(c) -> Error`, `changes(c) -> i64`,
  `last_insert_rowid(c) -> i64`.
- Typed low-tier bindings matching the drivers: `bind_null`, `bind_i16`,
  `bind_i32`, `bind_i64`, `bind_f32`, `bind_f64`, `bind_bool`,
  `bind_text`, `bind_blob`.
- `query_all(c, sql, allocator) -> (Rows, Error)`, `rows_count(rows)`,
  `rows_destroy(rows, allocator)`.

`Param` is `union { i16, i32, i64, f32, f64, bool, string, []u8 }` with
`nil` meaning SQL NULL. Parameters always travel through each driver's
binary/wire binding path; values are never interpolated into SQL text.

### `placeholder.odin`

- `translate_placeholders_qmark_to_dollar(sql, allocator) -> (string, Error)`
  and `_into` variant; `translate_placeholders_dollar_to_qmark` and `_into`.
  The scanner preserves `'...'`, `"..."`, backtick identifiers, `--` line
  comments and nested `/* ... */` block comments.
- Dialect sanitizers: `quote_ident_into(driver, dst, ident)`,
  `quote_literal_into(driver, dst, text)`, allocating `quote_ident` and
  `quote_literal`. PostgreSQL/SQLite/Turso use double quotes for identifiers;
  MySQL uses backticks; each dialect's escaping and NUL/empty checks are
  delegated to the native driver sanitizer.

### `tx.odin`

- `Tx`, `Tx_Options`, `Isolation_Level`, `Tx_Callback`.
- `tx_begin(c, opts) -> (Tx, Error)`, `tx_commit`, `tx_rollback`,
  `tx_savepoint`, `tx_release`, `tx_rollback_to`, `with_transaction`.
  SQLite/Turso ignore isolation/read-only options because their engines only
  expose plain BEGIN semantics.

### `stmt.odin` / `scan.odin`

- `prepare(c, sql, allocator) -> (Stmt, Error)`, `bind_params(stmt, params)`,
  `step`, `reset`, `finalize`.
- `row_of(stmt) -> Row` resolves a borrowed view once; `row_column_count`,
  `row_column_name`, `row_column_type`, `row_is_null`, `row_i64`,
  `row_f64`, `row_text`, `row_blob` read the current row.
- `Scan_Options{strict_columns, validate_utf8}`, `Struct_Plan(T)`,
  `struct_plan_build(T, stmt, opts, allocator)`, `struct_plan_destroy`.
- `scan_stmt_borrowed` / `scan_stmt_owned`, aliases `scan_borrowed` /
  `scan_owned`, and `scan_row_borrowed` / `scan_row_owned`.
- `query_all_struct(T, c, sql, params, opts, allocator)`,
  `query_one_struct(T, c, sql, params, opts, allocator)`,
  `free_owned_struct`, `free_owned_structs`.

Strict validation follows every driver: NULL into non-`Maybe`
(`.Null_Into_Non_Null`), checked narrowing overflow
(`.Integer_Overflow`), storage class mismatch (`.Type_Mismatch`), optional
UTF-8 validation (`.Invalid_UTF8`), and strict column mapping
(`.Unknown_Column`, `.Missing_Column`). `db:"name"` and `db:"-"` tags
and `Maybe(V)` fields work on every driver.

### Driver-specific boundaries

The blocking PostgreSQL and MySQL drivers expose one-shot extended queries
(`exec_params`, `query_all_struct`, `query_one_struct`), not a persistent
server-side prepared handle. On those drivers `db.prepare` validates and
caches the SQL (including the one-time `?` -> `$1` translation for
PostgreSQL), and `db.step` executes it through the native batched path;
low-tier per-row column cursors are fully native on SQLite and Turso. For
PostgreSQL `COPY`, pipelining, `LISTEN`/`NOTIFY` and pool control, switch on
`Conn` or keep the native handle.

## Verification

This table is a dated record from 2026-12-17. It is not a current-status claim.

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check db -no-entry-point` (vet flags) | pass 2026-12-17 | pass (cross-check) 2026-12-17 | pass (cross-check) 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
| `odin test db` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) | pass 2026-12-17 | not run | not run | 4 tests, zero leaks: placeholder/sanitize + SQLite/Turso shared suite + PostgreSQL and MySQL loopback mock suites |
| `odin check tools/bench_db` (vet flags) | pass 2026-12-17 | pass (cross-check) 2026-12-17 | pass (cross-check) 2026-12-17 | all targets |
| `tools/bench_db` (`-o:speed`) | pass 2026-12-17 | not run | not run | see below |

The cross-driver test suite runs the same generic procs against real
in-memory SQLite, real in-memory Turso, and loopback mock PostgreSQL 18 /
MySQL servers built on `core:net`. It covers portable `?` queries
(including `?` inside literals and comments), placeholder translation on
PostgreSQL only, injection payloads bound as parameters, transactions,
rollback, nested savepoints, `with_transaction`, `query_all_struct`,
`query_one_struct`, typed and untyped binding, strict validation errors and
per-dialect quoting.

## Benchmarks

`mkdir -p build/.tmp && odin build tools/bench_db -collection:onaz=lib -o:speed -out:build/.tmp/bench_db && ./build/.tmp/bench_db`

Measured 2026-12-17 on Linux x86_64 (Intel Core i3-10100, `-o:speed`). The
benchmark runs the same SQL workload through native drivers and `onaz:db`,
alternates the order, reports the best-of-N CPU time per pass, and asserts
every hot-path workload is at or below the 1.00% overhead budget. Workloads
use each layer's batch query/query-one API (`query_all`, `query_all_struct`,
`exec_params`, `query_one_struct`) so the comparison isolates the shared
layer's dispatch/cache cost.

| Workload (per pass) | Direct ms | DB ms | Direct ns/op | DB ns/op | Overhead |
| --- | ---: | ---: | ---: | ---: | ---: |
| sqlite 10k inserts (in tx) | 118.326 | 117.899 | 11832.6 | 11789.9 | -0.36% |
| sqlite 10k `SELECT *` | 2.326 | 2.337 | 232.6 | 233.7 | +0.49% |
| sqlite 10k `Struct_Plan` scan | 2.166 | 2.167 | 216.6 | 216.7 | +0.08% |
| sqlite 10k point lookups | 46.087 | 45.767 | 4608.7 | 4576.7 | -0.70% |
| turso 10k `SELECT *` | 6.294 | 6.194 | 629.4 | 619.4 | -1.59% |
| turso 10k `Struct_Plan` scan | 6.816 | 6.868 | 681.6 | 686.8 | +0.75% |
| turso 1k point lookups | 4.294 | 4.237 | 4294.2 | 4237.3 | -1.33% |
| PostgreSQL `?` -> `$N` translation (100k, prepare-time) | - | 27.460 ms | - | 274.6 ns | prepare-time only |

Peak RSS (`VmHWM`): 13580 KiB. All hot-path workloads pass the <= 1.00%
budget. PostgreSQL/MySQL batch struct scans delegate directly to the native
driver's tight scan loop; placeholder translation is paid once per prepare
and is therefore excluded from the per-operation hot-path budget.
