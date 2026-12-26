// Unified thin SQL layer over the four committed database drivers.
package db

import "base:runtime"
import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

// Driver identifies the concrete database backend behind a Conn.
Driver :: enum u8 {
	Postgres = 1,
	Turso    = 64,
	SQLite   = 128,
	MySQL    = 192,
}

// Error is the unified database error enum; driver error values keep their exact name.
Error :: enum u16 {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Protocol_Error,
	Sequence_Mismatch,
	Auth_Failed,
	Unsupported_Auth_Plugin,
	Local_Infile_Disabled,
	Server_Error,
	Unsupported_Server_Version,
	Unsupported_Protocol,
	Copy_In_Progress,
	Pool_Full,
	Pool_Invalid_Handle,
	Pool_Wait_Timeout,
	IO_Pending,
	IO_Error,
	Invalid_Header,
	Invalid_WAL,
	Unsupported_Format,
	Corrupt_Database,
	Corrupt_Page,
	Corrupt_Record,
	Page_Out_Of_Range,
	Overflow_Cycle,
	Cache_Full,
	Not_Found,
	Invalid_Argument,
	Out_Of_Memory,
	Syntax_Error,
	Unexpected_Token,
	Unterminated_Literal,
	Nesting_Too_Deep,
	No_Such_Table,
	No_Such_Column,
	Type_Mismatch,
	Constraint_Violation,
	Unsupported_Query,
	Parameter_Out_Of_Range,
	Division_By_Zero,
	Read_Only,
	Null_Into_Non_Null,
	Integer_Overflow,
	Invalid_UTF8,
	Missing_Column,
	Unknown_Column,
	Invalid_Identifier,
	Null_Byte_In_SQL,
	Tx_Not_Active,
	Tx_Already_Active,
	No_Rows,
	Too_Many_Rows,
	Unknown_Savepoint,
	No_Such_Savepoint,
	Driver_Error,
	Timeout,
}

// error_from_postgres maps PostgreSQL driver errors into the shared Error enum.
@(require_results)
error_from_postgres :: proc(e: postgres.Error) -> Error {
	switch e {
	case .None: return .None
	case .Need_More_Data: return .Need_More_Data
	case .Output_Too_Small: return .Output_Too_Small
	case .Invalid_State: return .Invalid_State
	case .Protocol_Error: return .Protocol_Error
	case .Unsupported_Server_Version: return .Unsupported_Server_Version
	case .Unsupported_Protocol: return .Unsupported_Protocol
	case .Auth_Failed: return .Auth_Failed
	case .Server_Error: return .Server_Error
	case .Copy_In_Progress: return .Copy_In_Progress
	case .Pool_Full: return .Pool_Full
	case .Pool_Invalid_Handle: return .Pool_Invalid_Handle
	case .Pool_Wait_Timeout: return .Pool_Wait_Timeout
	case .IO_Error: return .IO_Error
	case .Invalid_Argument: return .Invalid_Argument
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Null_Into_Non_Null: return .Null_Into_Non_Null
	case .Integer_Overflow: return .Integer_Overflow
	case .Type_Mismatch: return .Type_Mismatch
	case .Invalid_UTF8: return .Invalid_UTF8
	case .Missing_Column: return .Missing_Column
	case .Unknown_Column: return .Unknown_Column
	case .Invalid_Identifier: return .Invalid_Identifier
	case .Null_Byte_In_SQL: return .Null_Byte_In_SQL
	case .Tx_Not_Active: return .Tx_Not_Active
	case .Tx_Already_Active: return .Tx_Already_Active
	case .No_Rows: return .No_Rows
	case .Too_Many_Rows: return .Too_Many_Rows
	case .Timeout: return .Timeout
	}
	return .Driver_Error
}

// error_from_mysql maps MySQL driver errors into the shared Error enum.
@(require_results)
error_from_mysql :: proc(e: mysql.Error) -> Error {
	switch e {
	case .None: return .None
	case .Need_More_Data: return .Need_More_Data
	case .Output_Too_Small: return .Output_Too_Small
	case .Invalid_State: return .Invalid_State
	case .Protocol_Error: return .Protocol_Error
	case .Sequence_Mismatch: return .Sequence_Mismatch
	case .Auth_Failed: return .Auth_Failed
	case .Server_Error: return .Server_Error
	case .Unsupported_Auth_Plugin: return .Unsupported_Auth_Plugin
	case .Local_Infile_Disabled: return .Local_Infile_Disabled
	case .Pool_Full: return .Pool_Full
	case .Pool_Invalid_Handle: return .Pool_Invalid_Handle
	case .Pool_Wait_Timeout: return .Pool_Wait_Timeout
	case .IO_Error: return .IO_Error
	case .Invalid_Argument: return .Invalid_Argument
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Null_Into_Non_Null: return .Null_Into_Non_Null
	case .Integer_Overflow: return .Integer_Overflow
	case .Type_Mismatch: return .Type_Mismatch
	case .Invalid_UTF8: return .Invalid_UTF8
	case .Missing_Column: return .Missing_Column
	case .Unknown_Column: return .Unknown_Column
	case .Invalid_Identifier: return .Invalid_Identifier
	case .Null_Byte_In_SQL: return .Null_Byte_In_SQL
	case .Tx_Not_Active: return .Tx_Not_Active
	case .Tx_Already_Active: return .Tx_Already_Active
	case .No_Rows: return .No_Rows
	case .Too_Many_Rows: return .Too_Many_Rows
	case .Timeout: return .Timeout
	}
	return .Driver_Error
}

// error_from_sqlite maps SQLite driver errors into the shared Error enum.
@(require_results)
error_from_sqlite :: proc(e: sqlite.Error) -> Error {
	switch e {
	case .None: return .None
	case .Invalid_Header: return .Invalid_Header
	case .Unsupported_Format: return .Unsupported_Format
	case .Corrupt_Database: return .Corrupt_Database
	case .Corrupt_Page: return .Corrupt_Page
	case .Corrupt_Record: return .Corrupt_Record
	case .Page_Out_Of_Range: return .Page_Out_Of_Range
	case .Overflow_Cycle: return .Overflow_Cycle
	case .IO_Error: return .IO_Error
	case .Cache_Full: return .Cache_Full
	case .Not_Found: return .Not_Found
	case .Invalid_Argument: return .Invalid_Argument
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Syntax_Error: return .Syntax_Error
	case .Unexpected_Token: return .Unexpected_Token
	case .Unterminated_Literal: return .Unterminated_Literal
	case .Nesting_Too_Deep: return .Nesting_Too_Deep
	case .No_Such_Table: return .No_Such_Table
	case .No_Such_Column: return .No_Such_Column
	case .Type_Mismatch: return .Type_Mismatch
	case .Constraint_Violation: return .Constraint_Violation
	case .Unsupported_Query: return .Unsupported_Query
	case .Parameter_Out_Of_Range: return .Parameter_Out_Of_Range
	case .Division_By_Zero: return .Division_By_Zero
	case .Read_Only: return .Read_Only
	case .Null_Into_Non_Null: return .Null_Into_Non_Null
	case .Integer_Overflow: return .Integer_Overflow
	case .Invalid_UTF8: return .Invalid_UTF8
	case .Missing_Column: return .Missing_Column
	case .Unknown_Column: return .Unknown_Column
	case .Invalid_Identifier: return .Invalid_Identifier
	case .Null_Byte_In_SQL: return .Null_Byte_In_SQL
	case .Tx_Not_Active: return .Tx_Not_Active
	case .Tx_Already_Active: return .Tx_Already_Active
	case .No_Rows: return .No_Rows
	case .Too_Many_Rows: return .Too_Many_Rows
	case .Unknown_Savepoint: return .Unknown_Savepoint
	}
	return .Driver_Error
}

// error_from_turso maps Turso driver errors into the shared Error enum.
@(require_results)
error_from_turso :: proc(e: turso.Error) -> Error {
	switch e {
	case .None: return .None
	case .IO_Pending: return .IO_Pending
	case .Invalid_Header: return .Invalid_Header
	case .Invalid_WAL: return .Invalid_WAL
	case .Corrupt_Database: return .Corrupt_Database
	case .Corrupt_Page: return .Corrupt_Page
	case .Corrupt_Record: return .Corrupt_Record
	case .Page_Out_Of_Range: return .Page_Out_Of_Range
	case .Overflow_Cycle: return .Overflow_Cycle
	case .IO_Error: return .IO_Error
	case .Cache_Full: return .Cache_Full
	case .Not_Found: return .Not_Found
	case .Invalid_Argument: return .Invalid_Argument
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Syntax_Error: return .Syntax_Error
	case .No_Such_Table: return .No_Such_Table
	case .No_Such_Column: return .No_Such_Column
	case .Type_Mismatch: return .Type_Mismatch
	case .Null_Into_Non_Null: return .Null_Into_Non_Null
	case .Integer_Overflow: return .Integer_Overflow
	case .Invalid_UTF8: return .Invalid_UTF8
	case .Missing_Column: return .Missing_Column
	case .Unknown_Column: return .Unknown_Column
	case .Invalid_Identifier: return .Invalid_Identifier
	case .Null_Byte_In_SQL: return .Null_Byte_In_SQL
	case .Tx_Not_Active: return .Tx_Not_Active
	case .Tx_Already_Active: return .Tx_Already_Active
	case .No_Rows: return .No_Rows
	case .Too_Many_Rows: return .Too_Many_Rows
	case .Read_Only: return .Read_Only
	case .Unsupported_Query: return .Unsupported_Query
	case .Parameter_Out_Of_Range: return .Parameter_Out_Of_Range
	case .No_Such_Savepoint: return .No_Such_Savepoint
	}
	return .Driver_Error
}

@(private)
_map_postgres_err :: #force_inline proc(e: postgres.Error) -> Error {
	if e == .None {
		return .None
	}
	return error_from_postgres(e)
}

@(private)
_map_mysql_err :: #force_inline proc(e: mysql.Error) -> Error {
	if e == .None {
		return .None
	}
	return error_from_mysql(e)
}

@(private)
_map_sqlite_err :: #force_inline proc(e: sqlite.Error) -> Error {
	if e == .None {
		return .None
	}
	return error_from_sqlite(e)
}

@(private)
_map_turso_err :: #force_inline proc(e: turso.Error) -> Error {
	if e == .None {
		return .None
	}
	return error_from_turso(e)
}

// Param is one wire-bound SQL parameter; nil encodes SQL NULL.
Param :: union {
	i16,
	i32,
	i64,
	f32,
	f64,
	bool,
	string,
	[]u8,
}

// Exec_Result carries the affected-row count, insert id and optional command tag.
Exec_Result :: struct {
	rows_affected: i64,
	last_insert_id: i64,
	tag: string,
}

// Conn is the tagged union of all four native connection handles.
Conn :: union {
	^postgres.Conn,
	^mysql.Conn,
	^sqlite.DB,
	^turso.Conn,
}

@(private)
_effective_allocator :: #force_inline proc(a: runtime.Allocator) -> runtime.Allocator {
	if a.procedure == nil {
		return context.allocator
	}
	return a
}

@(private)
_conn_allocator :: proc(c: Conn) -> runtime.Allocator {
	switch x in c {
	case ^postgres.Conn:
		if x != nil && x.allocator.procedure != nil {
			return x.allocator
		}
	case ^mysql.Conn:
		if x != nil && x.allocator.procedure != nil {
			return x.allocator
		}
	case ^sqlite.DB:
		if x != nil && x.allocator.procedure != nil {
			return x.allocator
		}
	case ^turso.Conn:
		if x != nil && x.allocator.procedure != nil {
			return x.allocator
		}
	}
	return context.allocator
}

@(private)
_to_sqlite_param :: #force_inline proc(p: Param) -> sqlite.Param {
	switch v in p {
	case nil: return nil
	case bool: return v
	case i16: return v
	case i32: return v
	case i64: return v
	case f32: return v
	case f64: return v
	case string: return v
	case []u8: return v
	}
	return nil
}

@(private)
_to_turso_param :: #force_inline proc(p: Param) -> turso.Param {
	switch v in p {
	case nil: return nil
	case bool: return v
	case i16: return v
	case i32: return v
	case i64: return v
	case f32: return v
	case f64: return v
	case string: return v
	case []u8: return v
	}
	return nil
}

@(private)
_to_postgres_param :: #force_inline proc(p: Param) -> postgres.Param {
	switch v in p {
	case nil: return nil
	case bool: return v
	case i16: return v
	case i32: return v
	case i64: return v
	case f32: return v
	case f64: return v
	case string: return v
	case []u8: return v
	}
	return nil
}

@(private)
_to_mysql_param :: #force_inline proc(p: Param) -> mysql.Query_Param {
	switch v in p {
	case nil: return nil
	case bool: return v
	case i16: return v
	case i32: return v
	case i64: return v
	case f32: return v
	case f64: return v
	case string: return v
	case []u8: return v
	}
	return nil
}

@(private)
_fill_sqlite_params :: #force_inline proc(dst: []sqlite.Param, params: []Param) {
	for p, i in params {
		dst[i] = _to_sqlite_param(p)
	}
}

@(private)
_fill_turso_params :: #force_inline proc(dst: []turso.Param, params: []Param) {
	for p, i in params {
		dst[i] = _to_turso_param(p)
	}
}

@(private)
_fill_postgres_params :: #force_inline proc(dst: []postgres.Param, params: []Param) {
	for p, i in params {
		dst[i] = _to_postgres_param(p)
	}
}

@(private)
_fill_mysql_params :: #force_inline proc(dst: []mysql.Query_Param, params: []Param) {
	for p, i in params {
		dst[i] = _to_mysql_param(p)
	}
}

@(private, require_results)
_exec_params_sqlite :: proc(
	db: ^sqlite.DB,
	sql: string,
	params: []Param,
	allocator: runtime.Allocator,
) -> (Exec_Result, Error) {
	inline_params: [16]sqlite.Param
	conv: []sqlite.Param
	spill: []sqlite.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]sqlite.Param, len(params), allocator)
			if aerr != nil {
				return {}, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_sqlite_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, allocator)
	}
	if err := sqlite.exec_params(db, sql, ..conv); err != .None {
		return {}, error_from_sqlite(err)
	}
	return Exec_Result{
		rows_affected = sqlite.changes(db),
		last_insert_id = sqlite.last_insert_rowid(db),
	}, .None
}

@(private, require_results)
_exec_params_turso :: proc(
	c: ^turso.Conn,
	sql: string,
	params: []Param,
	allocator: runtime.Allocator,
) -> (Exec_Result, Error) {
	inline_params: [16]turso.Param
	conv: []turso.Param
	spill: []turso.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]turso.Param, len(params), allocator)
			if aerr != nil {
				return {}, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_turso_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, allocator)
	}
	if err := turso.exec_params(c, sql, ..conv); err != .None {
		return {}, error_from_turso(err)
	}
	return Exec_Result{
		rows_affected = turso.changes(c),
		last_insert_id = turso.last_insert_rowid(c),
	}, .None
}

@(private, require_results)
_exec_params_postgres :: proc(
	c: ^postgres.Conn,
	sql: string,
	params: []Param,
	allocator: runtime.Allocator,
) -> (Exec_Result, Error) {
	translated, terr := translate_placeholders_qmark_to_dollar(sql, allocator)
	if terr != .None {
		return {}, terr
	}
	defer delete(transmute([]u8)translated, allocator)
	inline_params: [16]postgres.Param
	conv: []postgres.Param
	spill: []postgres.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]postgres.Param, len(params), allocator)
			if aerr != nil {
				return {}, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_postgres_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, allocator)
	}
	res, err := postgres.exec_params(c, translated, ..conv)
	if err != .None {
		return {}, error_from_postgres(err)
	}
	return Exec_Result{
		rows_affected = res.rows_affected,
		tag = res.tag,
	}, .None
}

@(private, require_results)
_exec_params_mysql :: proc(
	c: ^mysql.Conn,
	sql: string,
	params: []Param,
	allocator: runtime.Allocator,
) -> (Exec_Result, Error) {
	inline_params: [16]mysql.Query_Param
	conv: []mysql.Query_Param
	spill: []mysql.Query_Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]mysql.Query_Param, len(params), allocator)
			if aerr != nil {
				return {}, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_mysql_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, allocator)
	}
	ok, err := mysql.exec_params(c, sql, ..conv)
	if err != .None {
		return {}, error_from_mysql(err)
	}
	return Exec_Result{
		rows_affected = i64(ok.affected_rows),
		last_insert_id = i64(ok.last_insert_id),
	}, .None
}

// exec runs one or more SQL statements without parameters.
@(require_results)
exec :: proc(c: Conn, sql: string, allocator := context.allocator) -> Error {
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_postgres(postgres.exec(x, sql))
	case ^mysql.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_mysql(mysql.exec(x, sql))
	case ^sqlite.DB:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_sqlite(sqlite.exec(x, sql, allocator))
	case ^turso.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_turso(turso.exec(x, sql, allocator))
	}
	return .Invalid_Argument
}

// exec_params binds parameters and executes a statement without interpolation.
@(require_results)
exec_params :: proc(c: Conn, sql: string, params: ..Param) -> (Exec_Result, Error) {
	allocator := _conn_allocator(c)
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		return _exec_params_postgres(x, sql, params, allocator)
	case ^mysql.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		return _exec_params_mysql(x, sql, params, allocator)
	case ^sqlite.DB:
		if x == nil {
			return {}, .Invalid_Argument
		}
		return _exec_params_sqlite(x, sql, params, allocator)
	case ^turso.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		return _exec_params_turso(x, sql, params, allocator)
	}
	return {}, .Invalid_Argument
}

// ping verifies that the connection is alive.
@(require_results)
ping :: proc(c: Conn) -> Error {
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_postgres(postgres.exec(x, "SELECT 1"))
	case ^mysql.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_mysql(mysql.exec(x, "SELECT 1"))
	case ^sqlite.DB:
		if x == nil {
			return .Invalid_Argument
		}
		return .None
	case ^turso.Conn:
		if x == nil || !x.is_open {
			return .Invalid_Argument
		}
		return .None
	}
	return .Invalid_Argument
}

// close releases the connection through the matching driver.
@(require_results)
close :: proc(c: Conn) -> Error {
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_postgres(postgres.close(x))
	case ^mysql.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		mysql.close(x)
		return .None
	case ^sqlite.DB:
		if x == nil {
			return .Invalid_Argument
		}
		return error_from_sqlite(sqlite.db_close(x))
	case ^turso.Conn:
		if x == nil {
			return .Invalid_Argument
		}
		turso.close(x)
		return .None
	}
	return .Invalid_Argument
}

// changes returns rows changed by the most recent DML statement.
@(require_results)
changes :: proc(c: Conn) -> i64 {
	switch x in c {
	case ^postgres.Conn:
		return 0
	case ^mysql.Conn:
		return 0
	case ^sqlite.DB:
		if x == nil {
			return 0
		}
		return sqlite.changes(x)
	case ^turso.Conn:
		if x == nil {
			return 0
		}
		return turso.changes(x)
	}
	return 0
}

// last_insert_rowid returns the last inserted rowid for embedded drivers.
@(require_results)
last_insert_rowid :: proc(c: Conn) -> i64 {
	switch x in c {
	case ^postgres.Conn:
		return 0
	case ^mysql.Conn:
		return 0
	case ^sqlite.DB:
		if x == nil {
			return 0
		}
		return sqlite.last_insert_rowid(x)
	case ^turso.Conn:
		if x == nil {
			return 0
		}
		return turso.last_insert_rowid(x)
	}
	return 0
}
