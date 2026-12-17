# db/turso

Pure-Odin port of the [Turso](https://github.com/tursodatabase/turso)
SQLite-compatible database engine. This package is completely separate
from `onaz:db/sqlite`: it never imports it and shares no code with it.

Status: **Phase 2 in progress**. Phase 1 implements the completion-driven
sans-I/O I/O boundary, SQLite-compatible file and record decoding, a
WAL frame/checksum reader, a WAL-aware pager with a fixed page cache, a
read-only table/index B-tree cursor, and schema reading. Phase 2 adds a
standalone SQL tokenizer, flat AST, recursive-descent parser, expression
and query execution VM, prepared statements, WAL-first writes and
transactions, a writable B-tree with splits/overflow, sanitizers, bound
parameters and the zero-overhead `Struct_Plan` scanner.

## Turso feature checklist

Source: Turso `README.md`, `COMPAT.md`, and `core/` layout (checked
2026-12-17).

| Feature | Turso status / COMPAT.md note | Onaz status |
| --- | --- | --- |
| SQL parser, planner, optimizer | supported subset of SQLite SQL; fuller SQLite compatibility tracked in `COMPAT.md` | in progress: standalone lexer, flat AST, recursive-descent parser; SELECT/DML/DDL subset |
| VDBE / bytecode execution | Turso executes SQL through its VDBE-style bytecode engine | in progress: statement preparation, step VM, expression/aggregate/join evaluation |
| Prepared statements, bind, step, columns | supported | done: `prepare`, `bind_*`, `step`, `column_*`, `stmt_reset`, `stmt_finalize` |
| Transactions (BEGIN/COMMIT/ROLLBACK, savepoints) | supported, including interactive transactions | in progress: `tx_begin`/`tx_commit`/`tx_rollback`, `with_transaction`; savepoints planned |
| B-tree storage format (table and index) | SQLite-compatible page format | in progress: read-only table/index cursor, overflow chains; writable table B-tree with splits/overflow/freelist |
| Pager: page cache and file format | SQLite-compatible pager | in progress: WAL-aware read pager, fixed cache, writable dirty overlay |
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
| `storage/pager.rs` | WAL-aware pager, page cache, dirty overlay, transactions | `pager.odin`, `pager_write.odin` | done (read + write) |
| `storage/btree.rs` | B-tree traversal, cursors, overflow guard, writes | `btree.odin`, `btree_write_page.odin`, `btree_write.odin`, `btree_write_delete.odin` | done (read + table writes) |
| `connection.rs`, `statement.rs`, `schema.rs` | connection handle, schema catalog, prepared statements, high-tier API | `db.odin`, `db_rw.odin`, `catalog.odin`, `stmt.odin`, `query_params.odin` | done (Phase 2 subset) |
| `vdbe/`, `translate/`, `parser/` | SQL lexer/AST/parser and execution VM | `sql_keywords.odin`, `sql_lexer.odin`, `sql_ast.odin`, `sql_parser*.odin`, `vm*.odin`, `write_exec.odin`, `write_dml.odin` | in progress (SELECT/DML/DDL subset) |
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
  overflow chains.
- `prepare`, `bind_null` / `bind_i64` / `bind_f64` / `bind_text` /
  `bind_blob`, `step`, `column_count` / `column_name` / `column_value` /
  `column_i64` / `column_f64` / `column_text` / `column_blob` /
  `column_is_null`, `stmt_reset`, `stmt_finalize`.
- `tx_begin`, `tx_commit`, `tx_rollback`, `with_transaction`.
- `quote_ident_into`, `quote_literal_into`, `struct_plan_build`,
  `scan_stmt_borrowed`, `scan_stmt_owned`, `struct_plan_destroy`.

High tier (built only on the public low tier):
- `open_memory`, `open_file`, `open_memory_rw`, `open_file_rw`, `close`,
  `header`, `wal_frame_count`, `wal_checkpoint`, `table_cursor`,
  `index_cursor`, `read_schema`, `schema_rows_destroy`.
- `exec`, `exec_params`, `query_all`, `query_all_struct`,
  `query_one_struct`, `rows_destroy`.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | 14 tests: Phase 1 + SQL CRUD, aggregates/joins/distinct, WAL writer, transactions, sanitizer and struct scanning |
| Interop: SQLite 3.53.4 file (rollback mode) | pass 2026-12-17 | not run | not run | 500 rows, multi-level table, index entries, overflow 5000/9000 bytes |
| Interop: SQLite 3.53.4 live `-wal` file | pass 2026-12-17 | not run | not run | WAL updates, overflow, ignored uncommitted/corrupt tail frames |
| Interop: Odin-written `.db` + `-wal` opened by SQLite 3.53.4 | pass 2026-12-17 | not run | not run | `PRAGMA integrity_check` = `ok`; basic, 520-row split tree, 13 KiB overflow, edits, deletes, drop/freelist; tested before and after checkpoint |
| Interop: Odin mutation of live SQLite WAL file | pass 2026-12-17 | not run | not run | Transactional update/delete/insert, file rollback, checkpoint, `PRAGMA integrity_check` = `ok` |
| Corrupt DB/WAL fuzzing | pass 2026-12-17 | not run | not run | deterministic byte mutations and truncation, zero panics or leaks |
| `odin check` (host) | pass 2026-12-17 | n/a | n/a | vet flags, warnings as errors |
| `check-cross` | builds 2026-12-17 | builds 2026-12-17 | builds 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` checks passed |