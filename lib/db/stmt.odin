// Manual tagged unions for prepared statements, bindings and borrowed Row views.
package db

import "base:runtime"
import "core:strings"
import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

// Step_Result is the unified statement step outcome.
Step_Result :: enum u8 {
	Row,
	Done,
}

// Column_Type is the unified storage class of a result column.
Column_Type :: enum u8 {
	Null,
	Integer,
	Real,
	Text,
	Blob,
}

// PG_Stmt caches translated PostgreSQL SQL and bound parameters once.
PG_Stmt :: struct {
	conn:          ^postgres.Conn,
	allocator:     runtime.Allocator,
	sql:           string,
	inline_params: [16]postgres.Param,
	spill_params:  []postgres.Param,
	params:        []postgres.Param,
	param_len:     int,
}

// MySQL_Stmt caches MySQL SQL and bound parameters once.
MySQL_Stmt :: struct {
	conn:          ^mysql.Conn,
	allocator:     runtime.Allocator,
	sql:           string,
	inline_params: [16]mysql.Query_Param,
	spill_params:  []mysql.Query_Param,
	params:        []mysql.Query_Param,
	param_len:     int,
}

// Stmt is a tagged union: driver selects handle's native variant.
// handle is ^sqlite.Prepared_Stmt, ^turso.Stmt, ^PG_Stmt or ^MySQL_Stmt.
Stmt :: struct {
	driver: Driver,
	handle: rawptr,
}

// Rows is the tagged union of native row/result containers.
Rows :: union {
	^postgres.Result,
	^mysql.Query_Result,
	[]sqlite.Row_Owned,
	[]turso.Row_Owned,
}

// Row is a tagged union view: driver selects the native handle in stmt.
// handle is ^sqlite.Prepared_Stmt, ^turso.Stmt, ^PG_Stmt or ^MySQL_Stmt.
Row :: struct {
	driver: Driver,
	handle: rawptr,
}

// row_of resolves stmt once into a borrowed Row view for column accessors.
@(require_results)
row_of :: #force_inline proc(stmt: ^Stmt) -> Row {
	if stmt == nil {
		return {}
	}
	return Row{driver = stmt.driver, handle = stmt.handle}
}

@(private)
_pg_stmt_ptr :: #force_inline proc(handle: rawptr) -> ^PG_Stmt {
	// Callers checked driver == .Postgres; prepare stored a ^PG_Stmt here.
	return cast(^PG_Stmt)handle
}

@(private)
_mysql_stmt_ptr :: #force_inline proc(handle: rawptr) -> ^MySQL_Stmt {
	// Callers checked driver == .MySQL; prepare stored a ^MySQL_Stmt here.
	return cast(^MySQL_Stmt)handle
}

// prepare compiles SQL; PostgreSQL SQL is translated once and cached.
@(require_results)
prepare :: proc(
	c: Conn,
	sql: string,
	allocator := context.allocator,
) -> (s: Stmt, err: Error) {
	a := _effective_allocator(allocator)
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		translated, terr := translate_placeholders_qmark_to_dollar(sql, a)
		if terr != .None {
			return {}, terr
		}
		wrap := new(PG_Stmt, a)
		if wrap == nil {
			delete(transmute([]u8)translated, a)
			return {}, .Out_Of_Memory
		}
		wrap^ = PG_Stmt{conn = x, allocator = a, sql = translated}
		return Stmt{driver = .Postgres, handle = rawptr(wrap)}, .None
	case ^mysql.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		cloned, cerr := strings.clone(sql, a)
		if cerr != nil {
			return {}, .Out_Of_Memory
		}
		wrap := new(MySQL_Stmt, a)
		if wrap == nil {
			delete(cloned, a)
			return {}, .Out_Of_Memory
		}
		wrap^ = MySQL_Stmt{conn = x, allocator = a, sql = cloned}
		return Stmt{driver = .MySQL, handle = rawptr(wrap)}, .None
	case ^sqlite.DB:
		if x == nil {
			return {}, .Invalid_Argument
		}
		ptr := new(sqlite.Prepared_Stmt, a)
		if ptr == nil {
			return {}, .Out_Of_Memory
		}
		st, perr := sqlite.prepare(x, sql, a)
		if perr != .None {
			free(ptr, a)
			return {}, _map_sqlite_err(perr)
		}
		ptr^ = st
		return Stmt{driver = .SQLite, handle = rawptr(ptr)}, .None
	case ^turso.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		ptr := new(turso.Stmt, a)
		if ptr == nil {
			return {}, .Out_Of_Memory
		}
		st, perr := turso.prepare(x, sql, a)
		if perr != .None {
			free(ptr, a)
			return {}, _map_turso_err(perr)
		}
		ptr^ = st
		return Stmt{driver = .Turso, handle = rawptr(ptr)}, .None
	}
	return {}, .Invalid_Argument
}

@(private, require_results)
_bind_one_sqlite :: #force_inline proc(st: ^sqlite.Prepared_Stmt, index: int, p: ^Param) -> Error {
	switch v in p^ {
	case nil: return _map_sqlite_err(sqlite.bind_null(st, index))
	case bool: return _map_sqlite_err(sqlite.bind_i64(st, index, 1 if v else 0))
	case i16: return _map_sqlite_err(sqlite.bind_i64(st, index, i64(v)))
	case i32: return _map_sqlite_err(sqlite.bind_i64(st, index, i64(v)))
	case i64: return _map_sqlite_err(sqlite.bind_i64(st, index, v))
	case f32: return _map_sqlite_err(sqlite.bind_f64(st, index, f64(v)))
	case f64: return _map_sqlite_err(sqlite.bind_f64(st, index, v))
	case string: return _map_sqlite_err(sqlite.bind_text(st, index, v))
	case []u8: return _map_sqlite_err(sqlite.bind_blob(st, index, v))
	}
	return .Invalid_Argument
}

@(private, require_results)
_bind_one_turso :: #force_inline proc(st: ^turso.Stmt, index: int, p: ^Param) -> Error {
	switch v in p^ {
	case nil: return _map_turso_err(turso.bind_null(st, index))
	case bool: return _map_turso_err(turso.bind_i64(st, index, 1 if v else 0))
	case i16: return _map_turso_err(turso.bind_i64(st, index, i64(v)))
	case i32: return _map_turso_err(turso.bind_i64(st, index, i64(v)))
	case i64: return _map_turso_err(turso.bind_i64(st, index, v))
	case f32: return _map_turso_err(turso.bind_f64(st, index, f64(v)))
	case f64: return _map_turso_err(turso.bind_f64(st, index, v))
	case string: return _map_turso_err(turso.bind_text(st, index, v))
	case []u8: return _map_turso_err(turso.bind_blob(st, index, v))
	}
	return .Invalid_Argument
}

// bind_params binds parameters by 1-based position without SQL interpolation.
@(require_results)
bind_params :: #force_inline proc(s: ^Stmt, params: []Param) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	#partial switch s.driver {
	case .SQLite:
		x := cast(^sqlite.Prepared_Stmt)s.handle
		for &p, i in params {
			if e := _bind_one_sqlite(x, i + 1, &p); e != .None {
				return e
			}
		}
		return .None
	case .Turso:
		x := cast(^turso.Stmt)s.handle
		for &p, i in params {
			if e := _bind_one_turso(x, i + 1, &p); e != .None {
				return e
			}
		}
		return .None
	}
	return _bind_params_slow(s, params)
}

@(private, require_results)
_bind_params_slow :: proc(s: ^Stmt, params: []Param) -> Error {
	if s.handle == nil {
		return .Invalid_Argument
	}
	switch s.driver {
	case .Postgres:
		return _store_pg_params(_pg_stmt_ptr(s.handle), params)
	case .MySQL:
		return _store_mysql_params(_mysql_stmt_ptr(s.handle), params)
	case .SQLite, .Turso:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

@(private, require_results)
_store_pg_params :: proc(x: ^PG_Stmt, params: []Param) -> Error {
	if len(params) <= len(x.inline_params) {
		x.params = x.inline_params[:len(params)]
	} else {
		if len(x.spill_params) < len(params) {
			if x.spill_params != nil {
				delete(x.spill_params, x.allocator)
			}
			buf, aerr := make([]postgres.Param, len(params), x.allocator)
			if aerr != nil {
				return .Out_Of_Memory
			}
			x.spill_params = buf
		}
		x.params = x.spill_params[:len(params)]
	}
	x.param_len = len(params)
	_fill_postgres_params(x.params, params)
	return .None
}

@(private, require_results)
_store_mysql_params :: proc(x: ^MySQL_Stmt, params: []Param) -> Error {
	if len(params) <= len(x.inline_params) {
		x.params = x.inline_params[:len(params)]
	} else {
		if len(x.spill_params) < len(params) {
			if x.spill_params != nil {
				delete(x.spill_params, x.allocator)
			}
			buf, aerr := make([]mysql.Query_Param, len(params), x.allocator)
			if aerr != nil {
				return .Out_Of_Memory
			}
			x.spill_params = buf
		}
		x.params = x.spill_params[:len(params)]
	}
	x.param_len = len(params)
	_fill_mysql_params(x.params, params)
	return .None
}

// step advances the statement to the next row or completion.
@(require_results)
step :: #force_inline proc(s: ^Stmt) -> (Step_Result, Error) {
	if s == nil {
		return .Done, .Invalid_Argument
	}
	#partial switch s.driver {
	case .SQLite:
		x := cast(^sqlite.Prepared_Stmt)s.handle
		res, e := sqlite.step(x)
		// Step_Result has the same u8 order (Row=0, Done=1) in every driver.
		return Step_Result(res), _map_sqlite_err(e)
	case .Turso:
		x := cast(^turso.Stmt)s.handle
		res, e := turso.step(x)
		return Step_Result(res), _map_turso_err(e)
	}
	return _step_slow(s)
}

@(private, require_results)
_step_slow :: proc(s: ^Stmt) -> (Step_Result, Error) {
	if s.handle == nil {
		return .Done, .Invalid_Argument
	}
	switch s.driver {
	case .Postgres:
		x := _pg_stmt_ptr(s.handle)
		_, e := postgres.exec_params(x.conn, x.sql, ..x.params)
		return .Done, _map_postgres_err(e)
	case .MySQL:
		x := _mysql_stmt_ptr(s.handle)
		_, e := mysql.exec_params(x.conn, x.sql, ..x.params)
		return .Done, _map_mysql_err(e)
	case .SQLite, .Turso:
		return .Done, .Invalid_Argument
	}
	return .Done, .Invalid_Argument
}

// reset resets execution state while keeping cached SQL and bindings.
reset :: #force_inline proc(s: ^Stmt) {
	if s == nil {
		return
	}
	#partial switch s.driver {
	case .SQLite:
		sqlite.stmt_reset(cast(^sqlite.Prepared_Stmt)s.handle)
	case .Turso:
		turso.stmt_reset(cast(^turso.Stmt)s.handle)
	}
}

// finalize frees the prepared statement and all owned SQL/parameter storage.
finalize :: proc(s: ^Stmt) {
	if s == nil {
		return
	}
	if s.handle == nil {
		s^ = {}
		return
	}
	switch s.driver {
	case .SQLite:
		x := cast(^sqlite.Prepared_Stmt)s.handle
		a := x.allocator
		sqlite.stmt_finalize(x)
		free(x, a)
	case .Turso:
		x := cast(^turso.Stmt)s.handle
		a := x.allocator
		turso.stmt_finalize(x)
		free(x, a)
	case .Postgres:
		x := _pg_stmt_ptr(s.handle)
		a := x.allocator
		if len(x.sql) > 0 {
			delete(transmute([]u8)x.sql, a)
		}
		if x.spill_params != nil {
			delete(x.spill_params, a)
		}
		free(x, a)
	case .MySQL:
		x := _mysql_stmt_ptr(s.handle)
		a := x.allocator
		if len(x.sql) > 0 {
			delete(transmute([]u8)x.sql, a)
		}
		if x.spill_params != nil {
			delete(x.spill_params, a)
		}
		free(x, a)
	}
	s^ = {}
}

// row_column_count returns the number of result columns in the current statement.
@(require_results)
row_column_count :: #force_inline proc(row: Row) -> int {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_count(cast(^sqlite.Prepared_Stmt)row.handle)
	case .Turso:
		return turso.column_count(cast(^turso.Stmt)row.handle)
	}
	return 0
}

// row_column_name returns a borrowed result column name.
@(require_results)
row_column_name :: #force_inline proc(row: Row, index: int) -> string {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_name(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_name(cast(^turso.Stmt)row.handle, index)
	}
	return ""
}

// row_column_type returns the unified storage class of a result column.
@(require_results)
row_column_type :: #force_inline proc(row: Row, index: int) -> Column_Type {
	#partial switch row.driver {
	case .SQLite:
		return _map_type(sqlite.column_type(cast(^sqlite.Prepared_Stmt)row.handle, index))
	case .Turso:
		return _map_turso_type(turso.column_type(cast(^turso.Stmt)row.handle, index))
	}
	return .Null
}

@(private)
_map_type :: proc(t: sqlite.Column_Type) -> Column_Type {
	switch t {
	case .Null: return .Null
	case .Integer: return .Integer
	case .Real: return .Real
	case .Text: return .Text
	case .Blob: return .Blob
	}
	return .Null
}

@(private)
_map_turso_type :: proc(t: turso.Column_Type) -> Column_Type {
	switch t {
	case .Null: return .Null
	case .Integer: return .Integer
	case .Real: return .Real
	case .Text: return .Text
	case .Blob: return .Blob
	}
	return .Null
}

// row_is_null reports whether a result column is SQL NULL.
@(require_results)
row_is_null :: #force_inline proc(row: Row, index: int) -> bool {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_is_null(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_is_null(cast(^turso.Stmt)row.handle, index)
	}
	return true
}

// row_i64 reads a result column with integer coercion.
@(require_results)
row_i64 :: #force_inline proc(row: Row, index: int) -> i64 {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_i64(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_i64(cast(^turso.Stmt)row.handle, index)
	}
	return 0
}

// row_f64 reads a result column with real coercion.
@(require_results)
row_f64 :: #force_inline proc(row: Row, index: int) -> f64 {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_f64(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_f64(cast(^turso.Stmt)row.handle, index)
	}
	return 0
}

// row_text returns a borrowed text view valid until the next step or reset.
@(require_results)
row_text :: #force_inline proc(row: Row, index: int) -> string {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_text(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_text(cast(^turso.Stmt)row.handle, index)
	}
	return ""
}

// row_blob returns borrowed bytes valid until the next step or reset.
@(require_results)
row_blob :: #force_inline proc(row: Row, index: int) -> []u8 {
	#partial switch row.driver {
	case .SQLite:
		return sqlite.column_blob(cast(^sqlite.Prepared_Stmt)row.handle, index)
	case .Turso:
		return turso.column_blob(cast(^turso.Stmt)row.handle, index)
	}
	return nil
}
