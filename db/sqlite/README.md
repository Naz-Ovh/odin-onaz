# onaz:db/sqlite — pure-Odin SQLite foundation

Phases 1 through 4 of the pure-Odin SQLite port. Phase 1 is the sans-I/O
storage stack: VFS boundary, SQLite 3 file-format codecs, fixed-capacity read
pager, and a read-only B-tree cursor for table and index pages. Phase 2 adds
the zero-allocation SQL tokenizer, flat index-addressed AST and recursive-
descent parser. Phase 3 adds the schema catalog, VDBE bytecode virtual
machine, SQL `SELECT` query compiler, and prepared statement execution API
(`DB`, `Stmt`, `prepare`/`bind_*`/`step`/`column_*`/`reset`/`finalize`,
and `query_all`). Phase 4 adds the writable VFS, crash-safe rollback-journal
pager, writable table B-trees with page splits and freelist, SQL DDL/DML
execution (`CREATE TABLE`, `DROP TABLE`, `INSERT`, `UPDATE`, `DELETE`,
`BEGIN`/`COMMIT`/`ROLLBACK`), and high-tier `exec`/`with_transaction` helpers.
Phase 5 adds SQL identifier/literal sanitization, Go-style bound parameters,
zero-reflection pre-compiled struct scanning with strict validation, nested
savepoints and a first `-o:speed` benchmark. WAL and write-side indexes are
later phases.

## Architecture

```
Reader / high tier (read_schema)
        │
BTree_Cursor (table & index traversal, overflow chains)
        │
Pager (fixed LRU page cache, page bounds)
        │
VFS union { ^Memory_VFS, ^File_VFS }
```

- `error.odin`: shared `Error` enum.
- `format_write.odin`: 1–9 byte varint encoder, minimal-width signed integer
  serial types, IEEE-754 `f64`, NULL/TEXT/BLOB record encoder, and 100-byte
  SQLite database header serializer.
- `vfs_write.odin`: writable memory growth, `file_vfs_open_rw`, positional
  writes, truncate, sync, sibling `<path>-journal` file and hot-journal
  recovery.
- `pager_write.odin`: dirty-page snapshots, freelist allocation/free, rollback
  journal commit protocol (journal sync before DB writes), rollback and
  brand-new database formatting.
- `btree_write_page.odin`, `btree_write.odin`, `btree_write_delete.odin`:
  table leaf/interior cell codecs, page repacking/defragmentation, overflow
  page chains, leaf/interior/root splits, rowid insertion/deletion/update,
  ancestor key repair, empty-leaf removal and tree page freeing.
- `db_write.odin`: `db_open_memory_rw`, `db_open_file_rw`, `db_memory_bytes`
  and catalog refresh after DDL/rollback.
- `exec_write.odin`, `ddl_write.odin`, `dml_write_compile.odin`,
  `dml_write.odin`: write prepare dispatch, transaction statements, DDL/DML
  execution, `exec`, `last_insert_rowid`, `changes` and `with_transaction`.
- `sanitize.odin`: zero-allocation `quote_ident_into`/`quote_literal_into`
  and allocating `quote_ident`/`quote_literal`, plus the bound `Param` union.
- `scan.odin`: pre-compiled `Struct_Plan` and borrowed/owned row scanners.
- `query_params.odin`: `exec_params`, `query_all_struct` and
  `query_one_struct` built on prepared statements and real bound parameters.
- `savepoint.odin`: nested savepoint dirty-page snapshots, `tx_*` helpers
  and SQL `SAVEPOINT`/`RELEASE`/`ROLLBACK TO` support.
- `vfs.odin`: `Memory_VFS` over caller-owned bytes (no OS calls, no
  allocations) and portable `File_VFS` over `core:os`. The tagged union
  selects the backend; no procedure-pointer tables or `foreign` code.
- `format.odin`: 100-byte header parser, SQLite 1–9-byte big-endian varints
  (the ninth byte carries all eight bits), signed 8/16/24/32/48/64-bit
  big-endian integers, IEEE-754 doubles, constant 0/1, text/blob sizes, and
  `record_parse`.
- `pager.odin`: header validation, 512–65536 page sizes (encoded page size
  `1` means `65536`), usable size `page_size - reserved_space`, and a
  fixed-capacity LRU cache `pager_get_page` returning borrowed pages.
- `btree.odin`: table leaf/interior (`0x0d`/`0x05`) and index leaf/interior
  (`0x0a`/`0x02`) traversal, cell pointer checks, page-1 offset 100, local
  payload math, and overflow chains guarded by visited-page bits and a
  hop limit.
- `reader.odin`: ownership wrapper (`reader_open_memory`,
  `reader_open_file`, `reader_close`, `reader_header`,
  `reader_table_cursor`), plus the high-tier `read_schema` and
  `schema_entries_destroy`. The high tier calls only public low-tier procs.
- `sql_lexer.odin` / `sql_keywords.odin`: zero-allocation SQLite tokenizer.
  Tokens borrow slices of the input SQL; handles comments, quoted identifiers,
  strings, blobs, numbers, parameters, operators and all SQLite keywords.
- `sql_ast.odin`: flat AST using `Expr_Id` / `Stmt_Id` handles into
  `AST`'s contiguous dynamic pools, with `ast_init`, `ast_reset` and
  `ast_destroy`. Stores SELECT/DML/DDL/transaction PRAGMA/EXPLAIN statements.
- `sql_parser.odin`, `sql_parser_expr.odin`,
  `sql_parser_expr_primary.odin`, `sql_parser_stmt.odin`,
  `sql_parser_dml.odin`, `sql_parser_ddl.odin`,
  `sql_parser_ddl_objects.odin`: `parse_sql` with semicolon-separated
  statements, Pratt expression precedence, `MAX_PARSE_DEPTH` = 128 and
  `Parse_Error` positions.

## Current scope and contracts

- Read-only main database file. WAL sidecar replay is not part of Phase 1;
  both legacy and WAL header versions are accepted by the header parser.
- `pager_get_page` returns a slice valid until a later cache miss evicts the
  slot (or `pager_destroy`). `cursor_payload` and `cursor_rowid` return
  values valid until the next cursor step or reset; decoded `Value` slices
  borrow the payload.
- `cursor_first` / `cursor_next` return `.None` on an entry and
  `.Not_Found` at the end (or on an empty tree). `cursor_seek_rowid` is a
  table-cursor lower bound (first rowid >= target), returning
  `.Invalid_Argument` on index cursors.
- `record_parse` fills up to `len(cols)` columns and returns the number
  written; malformed serial types, truncated bodies and trailing body bytes
  return `.Corrupt_Record`.
- Non-overflow rows allocate nothing per step. Overflow rows reuse an internal
  scratch buffer owned by the cursor; overflow cycle chains return
  `.Overflow_Cycle`, truncated chains return a corruption error.
- Library code never uses `context.temp_allocator`; all allocations take an
  explicit allocator and are paired with destroy procs.
- Phase 2 parser handles semicolon-separated SELECT (WITH, joins, grouping,
  ordering, LIMIT/OFFSET, compounds), INSERT (OR conflict, VALUES, SELECT,
  ON CONFLICT, RETURNING), UPDATE, DELETE, CREATE TABLE/INDEX/VIEW, DROP,
  transactions, PRAGMA and EXPLAIN. Triggers and DDL beyond that list remain
  for a later phase. The returned statement id slice borrows `AST` and stays
  valid until the next parse, `ast_reset` or `ast_destroy`. A parse error
  clears the AST and returns `Parse_Error` with no allocations left behind.

## Phase 4 write path

- `db_open_memory_rw(db, allocator)` creates a new writable in-memory SQLite 3
  database. `db_open_file_rw(db, path, allocator)` opens an existing database
  or creates a new one, recovering a hot sibling journal first.
- Writable transactions snapshot original pages before mutation. Commit writes
  a SQLite-format rollback journal (magic `d9 d5 05 f9 20 a1 63 d7`, header
  padded to a 512-byte sector), syncs it, writes dirty pages, syncs the
  database, then removes the journal. Rollback discards all dirty pages and
  restores the original header, database size and cached schema.
- Table B-trees keep the root page number stable on splits; page 1 preserves
  header bytes `0..100` and can itself split into an interior root. Insertion
  auto-assigns `max(rowid)+1` when no explicit rowid/`INTEGER PRIMARY KEY` is
  supplied. `INTEGER PRIMARY KEY` columns are stored as NULL in the record
  and read back from the rowid. Large payloads use overflow chains.
- `prepare`/`step` support `CREATE TABLE [IF NOT EXISTS]`,
  `DROP TABLE [IF EXISTS]`, `INSERT [OR IGNORE | OR REPLACE] INTO ... VALUES`
  (multi-row, named column lists, `?` and named parameters), `UPDATE ... SET
  ... [WHERE ...]`, `DELETE FROM ... [WHERE ...]`, and
  `BEGIN`/`COMMIT`/`ROLLBACK`. `exec` runs semicolon-separated scripts;
  `with_transaction(db, user_data, fn)` commits on `.None` and rolls back on
  error.
- Commit updates `change_counter`, `db_size_pages`, `version_valid_for`,
  `schema_cookie` and `sqlite_version`; page sizes of existing databases are
  preserved. `PRAGMA integrity_check` on files written by this package
  returns `ok` in SQLite 3.53.4.
- `prepare`/`step` support `SAVEPOINT`, `RELEASE [SAVEPOINT]` and
  `ROLLBACK TO [SAVEPOINT]`, including nested savepoints and implicit
  transactions started by a top-level `SAVEPOINT`.
- Not yet implemented: WAL commit mode, write-side `CREATE INDEX`, triggers,
  views, `ON CONFLICT` upserts, `INSERT ... SELECT`, `RETURNING`, and column
  constraint enforcement (NOT NULL/CHECK/UNIQUE) beyond rowid/primary-key
  conflicts.

## Phase 5 safer APIs, scanning and savepoints

- `quote_ident_into(dst, ident)` wraps an identifier in double quotes, doubles
  embedded `"`, rejects empty identifiers and embedded NUL bytes. `quote_ident`
  is the allocating wrapper. `quote_literal_into(dst, text)` / `quote_literal`
  wrap SQL strings in single quotes with `''` doubling and reject NUL bytes.
  A too-small destination buffer returns `.Invalid_Argument`.
- `Param :: union { i16, i32, i64, f32, f64, bool, string, []u8 }` with `nil`
  meaning SQL NULL. `exec_params(db, sql, params...)` binds each value through
  `bind_*`; user values never enter SQL text. `query_all_struct` and
  `query_one_struct` run prepared queries with bound parameters and scan rows
  into typed structs; `query_one_struct` returns `.No_Rows` or
  `.Too_Many_Rows`.
- `struct_plan_build($T, stmt, opts, allocator)` resolves `db:"col"` /
  `db:"-"` tags, default field names and field byte offsets once per result
  set into `Struct_Plan` (inline 32 bindings plus optional spill slice).
  `scan_stmt_borrowed` performs zero heap allocations per row and borrows
  string/byte slices from the `Stmt` until the next `step`/`reset`;
  `scan_stmt_owned` copies them with the explicit allocator.
- Strict row validation returns `.Null_Into_Non_Null` for NULL into a
  non-`Maybe` field, `.Integer_Overflow` for checked narrowing (and f32 range)
  overflow, `.Type_Mismatch` for incompatible storage classes, and
  `.Invalid_UTF8` when `Scan_Options.validate_utf8` is set. `Maybe(V)` fields
  accept NULL as `nil` and decode `Some(V)` from the payload/tag offsets
  discovered through `runtime.Type_Info_Union`. `Scan_Options.strict_columns`
  rejects unknown result columns (`.Unknown_Column`) and missing non-`Maybe`
  struct fields (`.Missing_Column`).
- `DB` savepoints use per-savepoint snapshots of current dirty pages, header
  and page count in the writable pager, so nested `tx_savepoint`,
  `tx_release` and `tx_rollback_to` restore uncommitted state without touching
  the on-disk journal. `tx_begin`/`tx_commit`/`tx_rollback` report
  `.Tx_Already_Active`/`.Tx_Not_Active`; `RELEASE` commits an outermost
  implicit savepoint transaction; `ROLLBACK TO` keeps the named savepoint and
  refreshes the catalog.

## Benchmarks

Measured 2026-12-17 on Intel Core i3-10100 @ 3.60 GHz, Linux x86_64,
Odin `dev-2026-12-nightly:709b1cf`, `-o:speed`, in-memory databases,
10,000 rows, best of 5 select/point-lookup runs, one insert run.
Official C SQLite 3.53.4 was called from a C program linked to
`libsqlite3.so.0` with prepared statements and bound parameters.

| Workload | Pure-Odin `db/sqlite` | C SQLite 3.53.4 | Gap |
| --- | ---: | ---: | ---: |
| 10,000-row insert (prepared, one txn) | 128.35 ms | 5.32 ms | 24.1x slower |
| 10,000-row select-all | 4.08 ms scan / 3.98 ms manual | 1.15 ms | 3.5x slower |
| 10,000 point lookups (`WHERE id = ?`) | 11.48 s | 4.13 ms | ~2780x slower |

- `scan_stmt_borrowed` vs manual `column_i64`/`column_text`/`column_f64`
  reading on the same 10,000-row select: 4.081 ms vs 3.980 ms, about
  +10.1 ns/row (+2.5%) including filling the typed struct.
- The point lookup gap is a known engine limitation: equality lookup currently
  scans the table B-tree instead of doing a rowid seek, so 10,000 lookups read
  roughly 100M rows. Closing insert/select/point-lookup gaps is remaining
  Phase 5+ performance work.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | varint, header, serial types, record decode |
| Live interop: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | tables, index, multi-level B-tree, >12 KiB overflow, page sizes 1024/4096/65536, all serial types, `read_schema` |
| Corrupt/fuzz robustness | pass 2026-12-17 | not run | not run | targeted corrupt files, 64 byte mutations, 32 random buffers, zero panics |
| Phase 2 SQL parser tests | pass 2026-12-17 | not run | not run | tokenizer, all expressions/statements, precedence, depth guard, 4000 deterministic malformed/mutated/truncated fuzz inputs, zero panics/leaks |
| Live schema DDL parse: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | parses every `sqlite_schema` CREATE TABLE/INDEX/VIEW SQL via Phase 1 `read_schema`, incl. CTE/compound view and `sqlite_sequence` |
| Phase 3 VDBE + SELECT differential interop: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | expressions, WHERE, LIKE/GLOB, JOIN, GROUP BY/HAVING, aggregates, ORDER BY, LIMIT/OFFSET, bound params, `query_all` |
| Phase 4 write tests | pass 2026-12-17 | not run | not run | CREATE/DROP/INSERT/UPDATE/DELETE, BEGIN/COMMIT/ROLLBACK, prepared write bind/reset, `exec`, `with_transaction`, 1500-row multi-level B-tree, page-1 schema splits, >12 KiB overflow, freelist reuse, hot-journal recovery |
| Phase 5 sanitizer/scan/savepoint tests | pass 2026-12-17 | not run | not run | 49/49 `db/sqlite` tests pass (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): quoting/NUL rejection, bound params, borrowed/owned struct scan, Maybe/tag/strict column validation, overflow/type/UTF-8 checks, nested SQL and helper savepoints, catalog rollback |
| Benchmark vs C SQLite 3.53.4 | done 2026-12-17 | not run | not run | see Benchmarks; scan_stmt_borrowed +10.1 ns/row vs manual, 10k insert/select/point-lookup recorded |
| Live write interop: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | new Odin files and Odin-mutated SQLite files: `PRAGMA integrity_check` = `ok`, exact row parity, page sizes 1024 and 4096 |
| Target check `odin check` | pass 2026-12-17 | not run | not run | vet flags + `-warnings-as-errors` |
| Cross-target `odin check` | n/a | pass (type-check) 2026-12-17 | pass (type-check) 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
