// Writable open helpers, transaction API and high-tier exec/query helpers.
package turso

import "base:runtime"
import "core:os"
import "core:strings"

@(private = "package", require_results)
ensure_catalog :: proc(c: ^Conn) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if c.catalog.loaded {
		return .None
	}
	if c.catalog.allocator.procedure == nil {
		if cerr := catalog_init(&c.catalog, c.allocator); cerr != .None {
			return cerr
		}
	}
	return catalog_load(&c.catalog, c)
}

// open_memory_rw initializes c as a writable new in-memory database.
@(require_results)
open_memory_rw :: proc(c: ^Conn, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	c^ = Conn{allocator = allocator, kind = .Memory, owns_conn = false}
	if merr := memory_io_init_owned(&c.mem_io, allocator); merr != .None {
		c^ = {}
		return merr
	}
	c.io = &c.mem_io
	w := &c.wal_writer
	if ierr := wal_writer_init(w, allocator); ierr != .None {
		memory_io_destroy(&c.mem_io)
		c^ = {}
		return ierr
	}
	page_size: u32 = 4096
	if werr := _pager_write_header_and_page1(c, page_size); werr != .None {
		memory_io_destroy(&c.mem_io)
		c^ = {}
		return werr
	}
	h := header_default_new(page_size)
	h.write_version = 2
	h.read_version = 2
	c.wal_index.allocator = allocator
	if perr := pager_init(&c.pager, c.io, h, &c.wal_index, i64(page_size), allocator); perr != .None {
		memory_io_destroy(&c.mem_io)
		c^ = {}
		return perr
	}
	c.pager.owner = c
	if eerr := pager_enable_write(&c.pager); eerr != .None {
		pager_destroy(&c.pager)
		memory_io_destroy(&c.mem_io)
		c^ = {}
		return eerr
	}
	c.is_open = true
	if cerr := catalog_init(&c.catalog, allocator); cerr != .None {
		c^ = {}
		return cerr
	}
	if lerr := catalog_load(&c.catalog, c); lerr != .None {
		catalog_destroy(&c.catalog)
		pager_destroy(&c.pager)
		memory_io_destroy(&c.mem_io)
		c^ = {}
		return lerr
	}
	c.writable = true
	return .None
}

@(private = "package")
_close_rw_partial :: proc(c: ^Conn) {
	if c.kind == .File {
		file_io_close(&c.file_io)
	} else if c.kind == .Memory {
		memory_io_destroy(&c.mem_io)
	}
	catalog_destroy(&c.catalog)
	wal_writer_destroy(&c.wal_writer)
	pager_destroy(&c.pager)
	wal_index_destroy(&c.wal_index)
	c^ = {}
}

@(private = "package", require_results)
_open_file_rw_handles :: proc(c: ^Conn, path: string, allocator: runtime.Allocator) -> Error {
	main_file, main_err := os.open(path, {.Read, .Write, .Create}, os.Permissions_Default_File)
	if main_err != nil {
		return .IO_Error
	}
	wal_path, path_err := strings.concatenate({path, "-wal"}, allocator)
	if path_err != nil {
		_ = os.close(main_file)
		return .Out_Of_Memory
	}
	defer delete(wal_path, allocator)
	wal_file, wal_err := os.open(wal_path, {.Read, .Write, .Create}, os.Permissions_Default_File)
	if wal_err != nil {
		_ = os.close(main_file)
		return .IO_Error
	}
	if ferr := file_io_init(&c.file_io, main_file, wal_file); ferr != .None {
		_ = os.close(wal_file)
		_ = os.close(main_file)
		return ferr
	}
	c.io = &c.file_io
	if ierr := wal_writer_init(&c.wal_writer, allocator); ierr != .None {
		return ierr
	}
	return .None
}

// open_file_rw opens or creates a writable database file and its live WAL.
@(require_results)
open_file_rw :: proc(c: ^Conn, path: string, allocator := context.allocator) -> Error {
	if c == nil || len(path) == 0 {
		return .Invalid_Argument
	}
	c^ = Conn{allocator = allocator, kind = .File, owns_conn = false}
	if herr := _open_file_rw_handles(c, path, allocator); herr != .None {
		c^ = {}
		return herr
	}
	page_size: u32 = 4096
	h: Header
	if c.file_io.main_size == 0 {
		if werr := _pager_write_header_and_page1(c, page_size); werr != .None {
			_close_rw_partial(c)
			return werr
		}
		h = header_default_new(page_size)
		h.write_version = 2
		h.read_version = 2
	} else {
		if c.file_io.main_size < HEADER_SIZE {
			_close_rw_partial(c)
			return .Invalid_Header
		}
		hdr_buf: [HEADER_SIZE]u8
		if rerr := _wal_io_read(c, FILE_MAIN, 0, hdr_buf[:]); rerr != .None {
			_close_rw_partial(c)
			return rerr
		}
		parsed, herr := parse_header(hdr_buf[:])
		if herr != .None {
			_close_rw_partial(c)
			return herr
		}
		h = parsed
		page_size = h.page_size
	}
	if c.file_io.wal_size > 0 {
		wal_bytes, werr := _wal_read_all(c, FILE_WAL, allocator)
		if werr != .None {
			_close_rw_partial(c)
			return werr
		}
		idx, serr := wal_scan(wal_bytes, allocator)
		delete(wal_bytes, allocator)
		if serr != .None {
			_close_rw_partial(c)
			return serr
		}
		if idx.has_header && idx.header.page_size != page_size {
			wal_index_destroy(&idx)
			_close_rw_partial(c)
			return .Invalid_WAL
		}
		c.wal_index = idx
	} else {
		c.wal_index.allocator = allocator
	}
	if perr := pager_init(&c.pager, c.io, h, &c.wal_index, c.file_io.main_size, allocator); perr != .None {
		_close_rw_partial(c)
		return perr
	}
	c.pager.owner = c
	if c.wal_index.has_header && len(c.wal_index.entries) > 0 {
		page1, rerr := pager_read_page_sync(&c.pager, 1)
		if rerr == .None && len(page1) >= HEADER_SIZE {
			if latest, herr := parse_header(page1[:HEADER_SIZE]); herr == .None {
				c.pager.header = latest
			}
		}
	}
	if eerr := pager_enable_write(&c.pager); eerr != .None {
		_close_rw_partial(c)
		return eerr
	}
	c.is_open = true
	if cerr := catalog_init(&c.catalog, allocator); cerr != .None {
		_close_rw_partial(c)
		return cerr
	}
	if lerr := catalog_load(&c.catalog, c); lerr != .None {
		_close_rw_partial(c)
		return lerr
	}
	c.writable = true
	return .None
}

// tx_begin starts an explicit transaction on c.
@(require_results)
tx_begin :: proc(c: ^Conn) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.writable {
		return .Read_Only
	}
	if c.explicit_txn {
		return .Tx_Already_Active
	}
	if berr := pager_begin(&c.pager); berr != .None {
		return berr
	}
	c.explicit_txn = true
	return .None
}

// tx_commit commits the active explicit transaction.
@(require_results)
tx_commit :: proc(c: ^Conn) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.explicit_txn {
		return .Tx_Not_Active
	}
	err := pager_commit(&c.pager)
	c.explicit_txn = false
	_conn_savepoints_clear(c)
	if err != .None {
		_ = pager_rollback(&c.pager)
		wal_rollback_txn(c)
		return err
	}
	return .None
}

// tx_rollback discards the active explicit transaction.
@(require_results)
tx_rollback :: proc(c: ^Conn) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.explicit_txn {
		return .Tx_Not_Active
	}
	_ = pager_rollback(&c.pager)
	wal_rollback_txn(c)
	c.explicit_txn = false
	_conn_savepoints_clear(c)
	return refresh_catalog(c)
}

// with_transaction runs fn inside BEGIN/COMMIT, rolling back on error.
with_transaction :: proc{
	_with_transaction_ud,
	_with_transaction_simple,
}

@(private = "package", require_results)
_with_transaction_ud :: proc(
	c: ^Conn,
	user_data: rawptr,
	fn: proc(c: ^Conn, user_data: rawptr) -> Error,
) -> Error {
	if c == nil || fn == nil {
		return .Invalid_Argument
	}
	if berr := tx_begin(c); berr != .None {
		return berr
	}
	ferr := fn(c, user_data)
	if ferr != .None {
		_ = tx_rollback(c)
		return ferr
	}
	return tx_commit(c)
}

@(private = "package", require_results)
_with_transaction_simple :: proc(
	c: ^Conn,
	fn: proc(c: ^Conn) -> Error,
) -> Error {
	if c == nil || fn == nil {
		return .Invalid_Argument
	}
	if berr := tx_begin(c); berr != .None {
		return berr
	}
	ferr := fn(c)
	if ferr != .None {
		_ = tx_rollback(c)
		return ferr
	}
	return tx_commit(c)
}

// changes returns rows changed by the last DML statement on c.
@(require_results)
changes :: proc(c: ^Conn) -> i64 {
	if c == nil {
		return 0
	}
	return c.last_changes
}

// last_insert_rowid returns the last inserted rowid on c.
@(require_results)
last_insert_rowid :: proc(c: ^Conn) -> i64 {
	if c == nil {
		return 0
	}
	return c.last_rowid
}

@(private = "package", require_results)
_exec_one_sql :: proc(
	c: ^Conn,
	sql: string,
	params: []Param,
	has_params: bool,
	allocator: runtime.Allocator,
) -> Error {
	st, perr := prepare(c, sql, allocator)
	if perr != .None {
		return perr
	}
	defer stmt_finalize(&st)
	if has_params {
		if berr := bind_params_slice(&st, params); berr != .None {
			return berr
		}
	}
	for {
		res, serr := step(&st)
		if serr != .None {
			return serr
		}
		if res == .Done {
			return .None
		}
	}
}

@(private = "package", require_results)
_run_sql_script :: proc(
	c: ^Conn,
	sql: string,
	params: []Param,
	has_params: bool,
	allocator: runtime.Allocator,
) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	if len(sql) == 0 {
		return .None
	}
	lex: Lexer
	lexer_init(&lex, sql)
	start := -1
	for {
		tok := lexer_next(&lex)
		if tok.kind == .Invalid {
			if lex.last_err != .None {
				return lex.last_err
			}
			return .Syntax_Error
		}
		if tok.kind == .EOF {
			break
		}
		if start < 0 {
			if tok.kind == .Semicolon {
				continue
			}
			start = tok.pos
		}
		if tok.kind == .Semicolon {
			if err := _exec_one_sql(c, sql[start:tok.pos], params, has_params, allocator); err != .None {
				return err
			}
			start = -1
		}
	}
	if start >= 0 {
		if err := _exec_one_sql(c, sql[start:], params, has_params, allocator); err != .None {
			return err
		}
	}
	return .None
}

// exec runs every semicolon-separated statement in sql.
@(require_results)
exec :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> Error {
	return _run_sql_script(c, sql, nil, false, allocator)
}

@(private = "package", require_results)
_query_all_core :: proc(
	c: ^Conn,
	sql: string,
	params: []Param,
	has_params: bool,
	allocator: runtime.Allocator,
) -> (rows: []Row_Owned, err: Error) {
	st, perr := prepare(c, sql, allocator)
	if perr != .None {
		return nil, perr
	}
	defer stmt_finalize(&st)
	if has_params {
		if berr := bind_params_slice(&st, params); berr != .None {
			return nil, berr
		}
	}
	out: [dynamic]Row_Owned
	out.allocator = allocator
	ok := false
	defer if !ok {
		for i in 0 ..< len(out) {
			row_destroy_one(&out[i], allocator)
		}
		delete(out)
	}
	for {
		res, serr := step(&st)
		if serr != .None {
			return nil, serr
		}
		if res == .Done {
			break
		}
		row, rerr := _capture_current_row(&st, allocator)
		if rerr != .None {
			return nil, rerr
		}
		if _, aerr := append(&out, row); aerr != nil {
			row_destroy_one(&row, allocator)
			return nil, .Out_Of_Memory
		}
	}
	final, ferr := make([]Row_Owned, len(out), allocator)
	if ferr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< len(out) {
		final[i] = out[i]
	}
	delete(out)
	ok = true
	return final, .None
}

@(private = "package")
row_destroy_one :: proc(row: ^Row_Owned, allocator: runtime.Allocator) {
	for m in row.values {
		if (m.kind == .Text || m.kind == .Blob) && raw_data(m.bytes) != nil {
			delete(m.bytes, allocator)
		}
	}
	if row.values != nil {
		delete(row.values, allocator)
	}
	row^ = {}
}

// query_all runs a SELECT and returns every row with owned values.
@(require_results)
query_all :: proc(
	c: ^Conn,
	sql: string,
	allocator := context.allocator,
) -> (rows: []Row_Owned, err: Error) {
	return _query_all_core(c, sql, nil, false, allocator)
}

// query_all_params runs a parameterized SELECT into owned rows.
@(require_results)
query_all_params :: proc(
	c: ^Conn,
	sql: string,
	params: []Param,
	allocator := context.allocator,
) -> (rows: []Row_Owned, err: Error) {
	return _query_all_core(c, sql, params, true, allocator)
}

// checkpoint flushes committed WAL frames into the main database file.
@(require_results)
checkpoint :: proc(c: ^Conn, allocator := context.allocator) -> Error {
	return wal_checkpoint(c, allocator)
}
