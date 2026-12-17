// Typed low-tier parameter bindings matching each driver's native bind procs.
package db

import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

@(private, require_results)
_pg_param_slot :: proc(x: ^PG_Stmt, index: int) -> (^postgres.Param, Error) {
	if index < 1 {
		return nil, .Parameter_Out_Of_Range
	}
	if index <= len(x.inline_params) {
		if x.param_len > len(x.inline_params) {
			copy(x.inline_params[:len(x.inline_params)], x.params[:len(x.inline_params)])
		}
		if x.param_len < index {
			for i in x.param_len ..< index {
				x.inline_params[i] = nil
			}
			x.param_len = index
		}
		x.params = x.inline_params[:x.param_len]
		return &x.inline_params[index - 1], .None
	}
	if len(x.spill_params) < index {
		if x.spill_params != nil {
			delete(x.spill_params, x.allocator)
		}
		buf, aerr := make([]postgres.Param, index, x.allocator)
		if aerr != nil {
			return nil, .Out_Of_Memory
		}
		x.spill_params = buf
		if x.param_len > 0 {
			n := min(x.param_len, len(x.inline_params))
			copy(x.spill_params[:n], x.params[:n])
		}
	}
	if x.param_len < index {
		for i in x.param_len ..< index {
			x.spill_params[i] = nil
		}
		x.param_len = index
	}
	x.params = x.spill_params[:x.param_len]
	return &x.spill_params[index - 1], .None
}

@(private, require_results)
_mysql_param_slot :: proc(x: ^MySQL_Stmt, index: int) -> (^mysql.Query_Param, Error) {
	if index < 1 {
		return nil, .Parameter_Out_Of_Range
	}
	if index <= len(x.inline_params) {
		if x.param_len > len(x.inline_params) {
			copy(x.inline_params[:len(x.inline_params)], x.params[:len(x.inline_params)])
		}
		if x.param_len < index {
			for i in x.param_len ..< index {
				x.inline_params[i] = nil
			}
			x.param_len = index
		}
		x.params = x.inline_params[:x.param_len]
		return &x.inline_params[index - 1], .None
	}
	if len(x.spill_params) < index {
		if x.spill_params != nil {
			delete(x.spill_params, x.allocator)
		}
		buf, aerr := make([]mysql.Query_Param, index, x.allocator)
		if aerr != nil {
			return nil, .Out_Of_Memory
		}
		x.spill_params = buf
		if x.param_len > 0 {
			n := min(x.param_len, len(x.inline_params))
			copy(x.spill_params[:n], x.params[:n])
		}
	}
	if x.param_len < index {
		for i in x.param_len ..< index {
			x.spill_params[i] = nil
		}
		x.param_len = index
	}
	x.params = x.spill_params[:x.param_len]
	return &x.spill_params[index - 1], .None
}

@(private, require_results)
_bind_slow :: proc(s: ^Stmt, index: int, p: Param) -> Error {
	if s.handle == nil {
		return .Invalid_Argument
	}
	switch s.driver {
	case .Postgres:
		slot, e := _pg_param_slot(_pg_stmt_ptr(s.handle), index)
		if e != .None {
			return e
		}
		switch v in p {
		case nil: slot^ = nil
		case i16: slot^ = v
		case i32: slot^ = v
		case i64: slot^ = v
		case f32: slot^ = v
		case f64: slot^ = v
		case bool: slot^ = v
		case string: slot^ = v
		case []u8: slot^ = v
		}
		return .None
	case .MySQL:
		slot, e := _mysql_param_slot(_mysql_stmt_ptr(s.handle), index)
		if e != .None {
			return e
		}
		switch v in p {
		case nil: slot^ = nil
		case i16: slot^ = v
		case i32: slot^ = v
		case i64: slot^ = v
		case f32: slot^ = v
		case f64: slot^ = v
		case bool: slot^ = v
		case string: slot^ = v
		case []u8: slot^ = v
		}
		return .None
	case .SQLite, .Turso:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

// bind_null binds SQL NULL to the 1-based parameter index.
@(require_results)
bind_null :: #force_inline proc(s: ^Stmt, index: int) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_null(cast(^sqlite.Prepared_Stmt)s.handle, index))
	case .Turso:
		return _map_turso_err(turso.bind_null(cast(^turso.Stmt)s.handle, index))
	}
	return _bind_slow(s, index, nil)
}

// bind_i16 binds a 16-bit integer parameter.
@(require_results)
bind_i16 :: #force_inline proc(s: ^Stmt, index: int, value: i16) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_i64(cast(^sqlite.Prepared_Stmt)s.handle, index, i64(value)))
	case .Turso:
		return _map_turso_err(turso.bind_i64(cast(^turso.Stmt)s.handle, index, i64(value)))
	}
	return _bind_slow(s, index, value)
}

// bind_i32 binds a 32-bit integer parameter.
@(require_results)
bind_i32 :: #force_inline proc(s: ^Stmt, index: int, value: i32) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_i64(cast(^sqlite.Prepared_Stmt)s.handle, index, i64(value)))
	case .Turso:
		return _map_turso_err(turso.bind_i64(cast(^turso.Stmt)s.handle, index, i64(value)))
	}
	return _bind_slow(s, index, value)
}

// bind_i64 binds a 64-bit integer parameter.
@(require_results)
bind_i64 :: #force_inline proc(s: ^Stmt, index: int, value: i64) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_i64(cast(^sqlite.Prepared_Stmt)s.handle, index, value))
	case .Turso:
		return _map_turso_err(turso.bind_i64(cast(^turso.Stmt)s.handle, index, value))
	}
	return _bind_slow(s, index, value)
}

// bind_f32 binds a 32-bit real parameter.
@(require_results)
bind_f32 :: #force_inline proc(s: ^Stmt, index: int, value: f32) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_f64(cast(^sqlite.Prepared_Stmt)s.handle, index, f64(value)))
	case .Turso:
		return _map_turso_err(turso.bind_f64(cast(^turso.Stmt)s.handle, index, f64(value)))
	}
	return _bind_slow(s, index, value)
}

// bind_f64 binds a 64-bit real parameter.
@(require_results)
bind_f64 :: #force_inline proc(s: ^Stmt, index: int, value: f64) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_f64(cast(^sqlite.Prepared_Stmt)s.handle, index, value))
	case .Turso:
		return _map_turso_err(turso.bind_f64(cast(^turso.Stmt)s.handle, index, value))
	}
	return _bind_slow(s, index, value)
}

// bind_bool binds a boolean parameter.
@(require_results)
bind_bool :: #force_inline proc(s: ^Stmt, index: int, value: bool) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_i64(cast(^sqlite.Prepared_Stmt)s.handle, index, 1 if value else 0))
	case .Turso:
		return _map_turso_err(turso.bind_i64(cast(^turso.Stmt)s.handle, index, 1 if value else 0))
	}
	return _bind_slow(s, index, value)
}

// bind_text binds a text parameter without SQL interpolation.
@(require_results)
bind_text :: #force_inline proc(s: ^Stmt, index: int, value: string) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_text(cast(^sqlite.Prepared_Stmt)s.handle, index, value))
	case .Turso:
		return _map_turso_err(turso.bind_text(cast(^turso.Stmt)s.handle, index, value))
	}
	return _bind_slow(s, index, value)
}

// bind_blob binds a blob parameter without SQL interpolation.
@(require_results)
bind_blob :: #force_inline proc(s: ^Stmt, index: int, value: []u8) -> Error {
	if s == nil { return .Invalid_Argument }
	#partial switch s.driver {
	case .SQLite:
		return _map_sqlite_err(sqlite.bind_blob(cast(^sqlite.Prepared_Stmt)s.handle, index, value))
	case .Turso:
		return _map_turso_err(turso.bind_blob(cast(^turso.Stmt)s.handle, index, value))
	}
	return _bind_slow(s, index, value)
}
