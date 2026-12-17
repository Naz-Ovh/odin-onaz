# db/turso

Pure-Odin port of the [Turso](https://github.com/tursodatabase/turso)
SQLite-compatible database engine. This package is completely separate
from `onaz:db/sqlite`: it never imports it and shares no code with it.

Status: **Phase 1 in progress**. Phase 1 implements the completion-driven
sans-I/O I/O boundary, SQLite-compatible file and record decoding, a
WAL frame/checksum reader, a WAL-aware pager with a fixed page cache, a
read-only table/index B-tree cursor, and schema reading. SQL execution,
the VDBE, and writes are planned.

## Turso feature checklist

Source: Turso `README.md`, `COMPAT.md`, and `core/` layout (checked
2026-12-17).

| Feature | Turso status / COMPAT.md note | Onaz status |
| --- | --- | --- |
| SQL parser, planner, optimizer | supported subset of SQLite SQL; fuller SQLite compatibility tracked in `COMPAT.md` | planned |
| VDBE / bytecode execution | Turso executes SQL through its VDBE-style bytecode engine | planned |
| Prepared statements, bind, step, columns | supported | planned |
| Transactions (BEGIN/COMMIT/ROLLBACK, savepoints) | supported, including interactive transactions | planned |
| B-tree storage format (table and index) | SQLite-compatible page format | in progress: read-only table/index cursor, overflow chains |
| Pager: page cache and file format | SQLite-compatible pager | in progress: read-only WAL-aware pager, fixed cache |
| Rollback journal | supported | planned |
| WAL (write-ahead log) | supported, WAL-first storage path | in progress: WAL header/frame/checksum reader, commit index |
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
| `sqlite3`-compatible file interop | files interoperate with SQLite | in progress: verified against SQLite 3.53.4 standard and WAL files |
| `COMPAT.md` full compatibility | tracked incrementally upstream | planned |

## Architecture map

Turso keeps the engine in `core/`. This package keeps the same layering
with flat Odin files:

| Turso `core/` area | Responsibility | Onaz file | Status |
| --- | --- | --- | --- |
| `io/`, completion traits / async I/O | non-blocking completion boundary | `io.odin` | done (Phase 1) |
| `storage/sqlite3_ondisk.rs` | database header, varint, record, page/cell format | `format.odin` | done (Phase 1, read) |
| `storage/wal.rs` | WAL header, frame header, cumulative checksum, frame index | `wal.odin` | done (Phase 1, read) |
| `storage/pager.rs` | WAL-aware pager, page cache, page reads | `pager.odin` | done (Phase 1, read) |
| `storage/btree.rs` | B-tree traversal, cursors, overflow chain guard | `btree.odin` | in progress (read-only traversal) |
| `connection.rs`, `statement.rs`, `schema.rs` | connection handle, schema rows | `db.odin` | in progress (open, header, schema read; `exec` stub) |
| `vdbe/`, `translate/`, `parser/` | SQL parser/planner/VDBE | — | planned |
| `storage/mvcc.rs` | MVCC concurrent write versioning | — | planned |
| `vector/` | vector search/indexes | — | planned |
| `ext/` | extensions/virtual tables | — | planned |
| `sync/`, `cdc/`, encryption | sync, CDC, encryption | — | planned |

## API sketch (Phase 1)

Low tier:
- `io_submit` / `io_step` drive `Completion` records over `Memory_IO` or
  `File_IO`.
- `parse_header`, `parse_varint`, `parse_record`, `parse_btree_page_header`
  and `parse_cell` decode SQLite bytes.
- `wal_scan` builds a `WAL_Index` from a `-wal` byte slice, exposing only
  frames up to the last valid commit.
- `pager_read_page` returns a borrowed page from a fixed-capacity cache,
  consulting the WAL index before the main database. It returns
  `.IO_Pending` when deferred completion stepping is needed;
  `pager_read_page_sync` drives the steps.
- `cursor_init`, `cursor_first`, `cursor_next`, `cursor_seek_rowid`,
  `cursor_rowid`, `cursor_payload_size`, `cursor_payload` walk table and
  index B-trees.

High tier (built only on the public low tier):
- `open_memory`, `open_file`, `close`, `header`, `wal_frame_count`,
  `table_cursor`, `index_cursor`, `read_schema`, `schema_rows_destroy`.
- `exec` is a Phase 1 stub returning `.Invalid_Argument`.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | 8 tests: completion stepping, format, LE/BE WAL, overflow cycle, corrupt fuzz |
| Interop: SQLite 3.53.4 file (rollback mode) | pass 2026-12-17 | not run | not run | 500 rows, multi-level table, index entries, overflow 5000/9000 bytes |
| Interop: SQLite 3.53.4 live `-wal` file | pass 2026-12-17 | not run | not run | WAL updates, overflow, ignored uncommitted/corrupt tail frames |
| Corrupt DB/WAL fuzzing | pass 2026-12-17 | not run | not run | deterministic byte mutations and truncation, zero panics or leaks |
| `odin check` (host) | pass 2026-12-17 | n/a | n/a | vet flags, warnings as errors |
| `check-cross` | builds 2026-12-17 | builds 2026-12-17 | builds 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` checks passed |
