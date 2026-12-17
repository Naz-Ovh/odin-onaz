# db/turso

Pure-Odin port of the [Turso](https://github.com/tursodatabase/turso)
SQLite-compatible database engine. This package is completely separate
from `onaz:db/sqlite`: it never imports it and shares no code with it.

Status: **Phase 3 in progress**. Phase 1 implements the completion-driven
sans-I/O I/O boundary, SQLite-compatible file and record decoding, a
WAL frame/checksum reader, a WAL-aware pager with a fixed page cache, a
read-only table/index B-tree cursor, and schema reading. Phase 2 adds a
standalone SQL tokenizer, flat AST, recursive-descent parser, expression
and query execution VM, prepared statements, WAL-first writes and
transactions, a writable B-tree with splits/overflow, sanitizers, bound
parameters and the zero-overhead `Struct_Plan` scanner. Phase 3 adds
nested savepoints, O(log N) rowid point lookups, prepared binding buffer
reuse, the `tools/bench_turso` benchmark and a persistent 30-seed fuzz
corpus with a 100k mutation campaign.

## Turso feature checklist

Source: Turso `README.md`, `COMPAT.md`, and `core/` layout (checked
2026-12-17).

| Feature | Turso status / COMPAT.md note | Onaz status |
| --- | --- | --- |
| SQL parser, planner, optimizer | supported subset of SQLite SQL; fuller SQLite compatibility tracked in `COMPAT.md` | in progress: standalone lexer, flat AST, recursive-descent parser; SELECT/DML/DDL subset |
| VDBE / bytecode execution | Turso executes SQL through its VDBE-style bytecode engine | in progress: statement preparation, step VM, expression/aggregate/join evaluation |
| Prepared statements, bind, step, columns | supported | done: `prepare`, `bind_*`, `step`, `column_*`, `stmt_reset`, `stmt_finalize` |
| Transactions (BEGIN/COMMIT/ROLLBACK, savepoints) | supported, including interactive transactions | done: `tx_begin`/`tx_commit`/`tx_rollback`, `with_transaction`, nested savepoints via SQL and `tx_savepoint`/`tx_release`/`tx_rollback_to` |
| B-tree storage format (table and index) | SQLite-compatible page format | in progress: read-only table/index cursor with O(log N) `cursor_seek_rowid`, overflow chains; writable table B-tree with splits/overflow/freelist |
| Pager: page cache and file format | SQLite-compatible pager | in progress: WAL-aware read pager, fixed cache, writable dirty overlay, nested savepoint snapshots |
| Rollback journal | supported | planned |
| WAL (write-ahead log) | supported, WAL-first storage path | in progress: WAL reader + salt-chained writer, atomic commit index, checkpoint |
| MVCC concurrent writes | Turso's MVCC mode for concurrent writers | planned |
| Async / completion I/O | Turso `IO` completion abstraction; `io_uring` on Linux, completion-based on other platforms | in progress: completion submission/stepping, in-memory and portable file drivers; OS event backends planned |
| Encryption at rest (AES-GCM / SQLCipher-style) | supported in Turso builds | planned |
| Change Data Capture (CDC) | Turso CDC API and pragma | planned |
| Vector search and vector indexes | Turso vector search / vector index support | planned |
| Extensions / virtual tables | supported subset; extension loading and virtual tables vary by target | planned |
| FTS (FTS3/4/5) | supported subset tracked in `COMPAT.md` | planned |
| JSON functions | supported subset tracked in `COMPAT.md` | planned |
| Window functions | supported | planned |
| CTEs and recursive CTEs | supported | planned |
| Views and triggers | supported subset | planned |
| PRAGMAs | common pragmas supported; compatibility tracked in `COMPAT.md` | planned |
| SQL injection safety | identifier/literal quoting and bound parameters | done: `quote_ident_into`, `quote_literal_into` (NUL reject), `?`/`:name` binds, strict `Struct_Plan` scanner |
| `sqlite3`-compatible file interop | files interoperate with SQLite | done: verified both ways against SQLite 3.53.4 standard and WAL files, including checkpoint integrity checks |
| `COMPAT.md` full compatibility | tracked incrementally upstream | planned |

## Architecture map

Turso keeps the engine in `core/`. This package keeps the same layering
with flat Odin files:

| Turso `core/` area | Responsibility | Onaz file | Status |
| --- | --- | --- | --- |
| `io/`, completion traits / async I/O | non-blocking completion boundary | `io.odin` | done (writable memory/file drivers) |
| `storage/sqlite3_ondisk.rs` | database header, varint, record, page/cell format | `format.odin`, `format_write.odin`, `btree_page.odin` | done (read + write codecs) |
| `storage/wal.rs` | WAL header, frame header, checksum, frame index, writer | `wal.odin`, `wal_write.odin` | done (read + append + checkpoint) |
| `storage/pager.rs` | WAL-aware pager, page cache, dirty overlay, transactions | `pager.odin`, `pager_write.odin`, `savepoint.odin` | done (read + write + nested savepoints) |
| `storage/btree.rs` | B-tree traversal, cursors, overflow guard, writes | `btree.odin`, `btree_write_page.odin`, `btree_write.odin`, `btree_write_delete.odin` | done (read + table writes) |
| `connection.rs`, `statement.rs`, `schema.rs` | connection handle, schema catalog, prepared statements, high-tier API | `db.odin`, `db_rw.odin`, `catalog.odin`, `stmt.odin`, `query_params.odin` | done (Phase 2 subset) |
| `vdbe/`, `translate/`, `parser/` | SQL lexer/AST/parser and execution VM | `sql_keywords.odin`, `sql_lexer.odin`, `sql_ast.odin`, `sql_parser*.odin`, `vm*.odin`, `vm_query_seek.odin`, `write_exec.odin`, `write_dml.odin` | in progress (SELECT/DML/DDL subset, rowid point seek) |
| sanitization & struct scanning | identifier quoting, bound parameters, pre-compiled struct plans | `sanitize.odin`, `scan.odin` | done |
| `storage/mvcc.rs` | MVCC concurrent write versioning | — | planned |
| `vector/` | vector search/indexes | — | planned |
| `ext/` | extensions/virtual tables | — | planned |
| `sync/`, `cdc/`, encryption | sync, CDC, encryption | — | planned |

## API sketch (Phase 2)

Low tier:
- `io_submit` / `io_step` drive `Completion` records over `Memory_IO` or
  `File_IO`; `Memory_IO` supports allocator-owned growth for writable
  connections.
- `parse_header`, `parse_varint`, `parse_record`, `parse_btree_page_header`
  and `parse_cell` decode SQLite bytes; `record_encode`, `encode_varint`
  and `header_encode` encode them.
- `wal_scan` builds a `WAL_Index`; `wal_append_frame` appends checksummed
  salt-chained frames and publishes commits atomically; `wal_checkpoint`
  flushes committed frames into main storage, syncs and resets the WAL.
- `pager_read_page` / `pager_read_page_sync` read main or WAL pages;
  `pager_get_write_page`, `pager_alloc_page`, `pager_begin`,
  `pager_commit`, `pager_rollback` provide WAL-first transactions.
- `btree_insert_cell`, `btree_update_rowid`, `btree_delete_rowid`,
  `btree_free_tree` mutate table B-trees with leaf/interior splits and
  overflow chains; `table_seek_rowid` materializes one rowid in O(log N).
- `prepare`, `bind_null` / `bind_i64` / `bind_f64` / `bind_text` /
  `bind_blob`, `step`, `column_count` / `column_name` / `column_value` /
  `column_i64` / `column_f64` / `column_text` / `column_blob` /
  `column_is_null`, `stmt_reset`, `stmt_finalize`.
- `tx_begin`, `tx_commit`, `tx_rollback`, `tx_savepoint`,
  `tx_release`, `tx_rollback_to`, `with_transaction`.
- `quote_ident_into`, `quote_literal_into`, `struct_plan_build`,
  `scan_stmt_borrowed`, `scan_stmt_owned`, `struct_plan_destroy`.

High tier (built only on the public low tier):
- `open_memory`, `open_file`, `open_memory_rw`, `open_file_rw`, `close`,
  `header`, `wal_frame_count`, `wal_checkpoint`, `table_cursor`,
  `index_cursor`, `read_schema`, `schema_rows_destroy`.
- `exec`, `exec_params`, `query_all`, `query_all_struct`,
  `query_one_struct`, `rows_destroy`.

## Savepoints

SQL statements `SAVEPOINT name`, `RELEASE [SAVEPOINT] name` and
`ROLLBACK [TRANSACTION] TO [SAVEPOINT] name` map to the direct Odin
helpers:

- `tx_savepoint(c, name)` pushes a new savepoint. If no explicit
  transaction is active, it starts one; releasing that outermost
  savepoint commits the implicit transaction.
- `tx_rollback_to(c, name)` restores the pager dirty overlay, database
  header, page count and catalog/schema state to the named savepoint.
  The savepoint remains active and newer savepoints are discarded.
- `tx_release(c, name)` removes the named savepoint and all newer ones,
  keeping their changes. Inside an explicit transaction the transaction
  stays active; an implicitly started transaction commits when its
  outermost savepoint is released.

Names are case-insensitive and resolved from the newest savepoint down.
A missing name returns `Error.No_Such_Savepoint`. Pager snapshots own
deep copies of dirty pages and are freed on release, full rollback,
commit, close and `pager_destroy`.

## Benchmarks

Linux release run on 2026-12-17 with `-o:speed`:

```
odin build tools/bench_turso -collection:onaz=. -o:speed -out:/tmp/bench_turso && /tmp/bench_turso
```

| Benchmark (10,000 rows unless noted) | db/turso (in-memory WAL-first) | SQLite 3.53.4 file WAL (Python `sqlite3`, sync=OFF) | SQLite 3.53.4 `:memory:` |
| --- | --- | --- | --- |
| Transactional INSERT (prepared + bound, WAL) | 117.397 ms, 11739.7 ns/row | 11.567 ms, 1156.7 ns/row | 11.332 ms, 1133.2 ns/row |
| Full scan (`step` + `column_*` / `fetchone`) | 7.753 ms, 775.3 ns/row | 6.321 ms, 632.1 ns/row | 6.606 ms, 660.6 ns/row |
| Struct_Plan borrowed scan | 7.392 ms, 739.2 ns/row | n/a | n/a |
| Manual strict column scan | 7.667 ms, 766.7 ns/row | n/a | n/a |
| Struct_Plan overhead | -3.58% (limit <= 1.00%, PASS) | n/a | n/a |
| 1,000 point lookups by `INTEGER PRIMARY KEY` | 1.763 ms, 1762.9 ns/lookup | 3.031 ms, 3031.3 ns/lookup | 2.065 ms, 2064.8 ns/lookup |
| WAL checkpoint (8 cycles, 149 frames / 175 frames) | 0.113 ms, 5437.7 MB/s | 0.507 ms, 1421.2 MB/s | n/a |
| Peak RSS (`VmHWM`) | 12492 KiB | not measured | not measured |

The SQLite column is from a one-off, uncommitted `python3` `sqlite3`
3.53.4 script using the same schema, row count and prepared statements;
its wall time includes Python loop overhead. `tools/bench_turso`
verifies the `Struct_Plan` overhead limit and exits non-zero if it
exceeds 1%.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | 21 tests: Phase 1/2 plus nested savepoints, catalog rollback, point seek, prepared reuse, 30-seed corpus replay and 500-iteration default fuzz campaign |
| Interop: SQLite 3.53.4 file (rollback mode) | pass 2026-12-17 | not run | not run | 500 rows, multi-level table, index entries, overflow 5000/9000 bytes |
| Interop: SQLite 3.53.4 live `-wal` file | pass 2026-12-17 | not run | not run | WAL updates, overflow, ignored uncommitted/corrupt tail frames |
| Interop: Odin-written `.db` + `-wal` opened by SQLite 3.53.4 | pass 2026-12-17 | not run | not run | `PRAGMA integrity_check` = `ok`; basic, 520-row split tree, 13 KiB overflow, edits, deletes, drop/freelist; tested before and after checkpoint |
| Interop: Odin mutation of live SQLite WAL file | pass 2026-12-17 | not run | not run | Transactional update/delete/insert, file rollback, checkpoint, `PRAGMA integrity_check` = `ok` |
| Fuzz corpus replay | pass 2026-12-17 | not run | not run | 30 seeds (`.db`, `.wal`, `.sql`) in `testdata/fuzz/`; malformed headers/B-tree/overflow/varint, bad WAL salts/checksums/frame sizes, hostile SQL; deterministic, zero panics or leaks |
| Fuzz campaign (100,000 iterations) | pass 2026-12-17 | not run | not run | `ONAZ_FUZZ_TURSO_ITERS=100000` via `ODIN_TEST_NAMES=turso.test_turso_fuzz_campaign`; 0.92 s, zero panics or leaks |
| Benchmark tool (release, Linux) | pass 2026-12-17 | not run | not run | `tools/bench_turso` `-o:speed`; Struct_Plan borrowed overhead -3.58% <= 1% PASS, peak RSS 12492 KiB |
| `odin check` (host) | pass 2026-12-17 | n/a | n/a | vet flags, warnings as errors |
| `check-cross` | builds 2026-12-17 | builds 2026-12-17 | builds 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` checks passed |