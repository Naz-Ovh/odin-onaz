# onaz:db/sqlite — pure-Odin SQLite foundation

Phases 1, 2 and 3 of the pure-Odin SQLite port. Phase 1 is the sans-I/O storage
stack: VFS boundary, SQLite 3 file-format codecs, fixed-capacity read pager,
and a read-only B-tree cursor for table and index pages. Phase 2 adds the
zero-allocation SQL tokenizer, flat index-addressed AST and recursive-descent
parser. Phase 3 adds the schema catalog, VDBE bytecode virtual machine, SQL
`SELECT` query compiler, and prepared statement execution API (`DB`, `Stmt`,
`prepare`/`bind_*`/`step`/`column_*`/`reset`/`finalize`, and `query_all`).
Write paths (WAL/rollback journal, B-tree mutations, DML execution) are later
phases.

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

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | varint, header, serial types, record decode |
| Live interop: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | tables, index, multi-level B-tree, >12 KiB overflow, page sizes 1024/4096/65536, all serial types, `read_schema` |
| Corrupt/fuzz robustness | pass 2026-12-17 | not run | not run | targeted corrupt files, 64 byte mutations, 32 random buffers, zero panics |
| Phase 2 SQL parser tests | pass 2026-12-17 | not run | not run | tokenizer, all expressions/statements, precedence, depth guard, 4000 deterministic malformed/mutated/truncated fuzz inputs, zero panics/leaks |
| Live schema DDL parse: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | parses every `sqlite_schema` CREATE TABLE/INDEX/VIEW SQL via Phase 1 `read_schema`, incl. CTE/compound view and `sqlite_sequence` |
| Phase 3 VDBE + SELECT differential interop: SQLite 3.53.4 | pass 2026-12-17 | not run | not run | 33/33 `db/sqlite` tests pass (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): expressions, WHERE, LIKE/GLOB, JOIN, GROUP BY/HAVING, aggregates, ORDER BY, LIMIT/OFFSET, bound params, `query_all` |
| Target check `odin check` | pass 2026-12-17 | not run | not run | vet flags + `-warnings-as-errors` |
| Cross-target `odin check` | n/a | pass (type-check) 2026-12-17 | pass (type-check) 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
