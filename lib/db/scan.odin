// Pre-compiled struct scanning, batch queries and owned-struct cleanup.
package db

import "base:runtime"
import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

// Scan_Options controls strict column checks and UTF-8 validation.
Scan_Options :: struct {
	strict_columns: bool,
	validate_utf8: bool,
}

// Struct_Plan_State is the tagged union of the four driver struct plans.
Struct_Plan_State :: union {
	postgres.Struct_Plan,
	mysql.Struct_Plan,
	sqlite.Struct_Plan,
	turso.Struct_Plan,
}

// Struct_Plan pre-resolves result columns to struct field offsets once.
Struct_Plan :: struct($T: typeid) {
	state:     Struct_Plan_State,
	driver:    Driver,
	allocator: runtime.Allocator,
}

// struct_plan_build resolves tags and field offsets for stmt's result columns.
@(require_results)
struct_plan_build :: proc(
	$T: typeid,
	stmt: ^Stmt,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (plan: Struct_Plan(T), err: Error) {
	if stmt == nil {
		return plan, .Invalid_Argument
	}
	a := _effective_allocator(allocator)
	#partial switch stmt.driver {
	case .SQLite:
		x := cast(^sqlite.Prepared_Stmt)stmt.handle
		p, e := sqlite.struct_plan_build(
			T,
			x,
			sqlite.Scan_Options{
				strict_columns = opts.strict_columns,
				validate_utf8 = opts.validate_utf8,
			},
			a,
		)
		if e != .None {
			return plan, _map_sqlite_err(e)
		}
		plan.state = p
		plan.driver = .SQLite
		plan.allocator = a
		return plan, .None
	case .Turso:
		x := cast(^turso.Stmt)stmt.handle
		p, e := turso.struct_plan_build(
			T,
			x,
			turso.Scan_Options{
				strict_columns = opts.strict_columns,
				validate_utf8 = opts.validate_utf8,
			},
			a,
		)
		if e != .None {
			return plan, _map_turso_err(e)
		}
		plan.state = p
		plan.driver = .Turso
		plan.allocator = a
		return plan, .None
	}
	return plan, .Unsupported_Query
}

// struct_plan_destroy releases any native spill storage owned by plan.
struct_plan_destroy :: proc(plan: ^Struct_Plan($T)) {
	if plan == nil {
		return
	}
	switch &x in &plan.state {
	case postgres.Struct_Plan:
		postgres.struct_plan_destroy(&x)
	case mysql.Struct_Plan:
		mysql.struct_plan_destroy(&x)
	case sqlite.Struct_Plan:
		sqlite.struct_plan_destroy(&x)
	case turso.Struct_Plan:
		turso.struct_plan_destroy(&x)
	}
	plan.state = nil
	plan.allocator = {}
}

// _plan_sqlite_ptr validates the driver tag and views the union as its SQLite plan.
@(private)
_plan_sqlite_ptr :: #force_inline proc(plan: ^Struct_Plan($T)) -> (^sqlite.Struct_Plan, bool) {
	if plan == nil || plan.driver != .SQLite {
		return nil, false
	}
	// Every Struct_Plan_State variant begins at union offset 0; driver matched.
	return cast(^sqlite.Struct_Plan)&plan.state, true
}

@(private)
_plan_turso_ptr :: #force_inline proc(plan: ^Struct_Plan($T)) -> (^turso.Struct_Plan, bool) {
	if plan == nil || plan.driver != .Turso {
		return nil, false
	}
	// Every Struct_Plan_State variant begins at union offset 0; driver matched.
	return cast(^turso.Struct_Plan)&plan.state, true
}

// _scan_sqlite_borrowed decodes one SQLite row into dst.
@(private, require_results)
_scan_sqlite_borrowed :: #force_inline proc(
	plan: ^Struct_Plan($T),
	st: ^sqlite.Prepared_Stmt,
	dst: ^T,
) -> Error {
	sp, ok := _plan_sqlite_ptr(plan)
	if !ok {
		return .Type_Mismatch
	}
	// The native scanner validates stmt and dst nil after this cast.
	return _map_sqlite_err(sqlite.scan_stmt_borrowed(sp, st, dst))
}

// _scan_turso_borrowed decodes one Turso row into dst.
@(private, require_results)
_scan_turso_borrowed :: #force_inline proc(
	plan: ^Struct_Plan($T),
	st: ^turso.Stmt,
	dst: ^T,
) -> Error {
	sp, ok := _plan_turso_ptr(plan)
	if !ok {
		return .Type_Mismatch
	}
	// The native scanner validates stmt and dst nil after this cast.
	return _map_turso_err(turso.scan_stmt_borrowed(sp, st, dst))
}

// _scan_sqlite_owned decodes one SQLite row copying text/blob with a.
@(private, require_results)
_scan_sqlite_owned :: #force_inline proc(
	plan: ^Struct_Plan($T),
	st: ^sqlite.Prepared_Stmt,
	dst: ^T,
	a: runtime.Allocator,
) -> Error {
	sp, ok := _plan_sqlite_ptr(plan)
	if !ok {
		return .Type_Mismatch
	}
	// The native scanner validates stmt and dst nil after this cast.
	return _map_sqlite_err(sqlite.scan_stmt_owned(sp, st, dst, a))
}

// _scan_turso_owned decodes one Turso row copying text/blob with a.
@(private, require_results)
_scan_turso_owned :: #force_inline proc(
	plan: ^Struct_Plan($T),
	st: ^turso.Stmt,
	dst: ^T,
	a: runtime.Allocator,
) -> Error {
	sp, ok := _plan_turso_ptr(plan)
	if !ok {
		return .Type_Mismatch
	}
	// The native scanner validates stmt and dst nil after this cast.
	return _map_turso_err(turso.scan_stmt_owned(sp, st, dst, a))
}

// scan_stmt_borrowed decodes the current row borrowing text/blob from Stmt.
@(require_results)
scan_stmt_borrowed :: #force_inline proc(plan: ^Struct_Plan($T), stmt: ^Stmt, dst: ^T) -> Error {
	if stmt == nil {
		return .Invalid_Argument
	}
	#partial switch stmt.driver {
	case .SQLite:
		return _scan_sqlite_borrowed(plan, cast(^sqlite.Prepared_Stmt)stmt.handle, dst)
	case .Turso:
		return _scan_turso_borrowed(plan, cast(^turso.Stmt)stmt.handle, dst)
	}
	return .Unsupported_Query
}

// scan_stmt_owned decodes the current row copying text/blob with allocator.
@(require_results)
scan_stmt_owned :: #force_inline proc(
	plan: ^Struct_Plan($T),
	stmt: ^Stmt,
	dst: ^T,
	allocator := context.allocator,
) -> Error {
	if stmt == nil {
		return .Invalid_Argument
	}
	a := _effective_allocator(allocator)
	#partial switch stmt.driver {
	case .SQLite:
		return _scan_sqlite_owned(plan, cast(^sqlite.Prepared_Stmt)stmt.handle, dst, a)
	case .Turso:
		return _scan_turso_owned(plan, cast(^turso.Stmt)stmt.handle, dst, a)
	}
	return .Unsupported_Query
}

// scan_borrowed is the short alias for scan_stmt_borrowed.
@(require_results)
scan_borrowed :: #force_inline proc(plan: ^Struct_Plan($T), stmt: ^Stmt, dst: ^T) -> Error {
	return scan_stmt_borrowed(plan, stmt, dst)
}

// scan_owned is the short alias for scan_stmt_owned.
@(require_results)
scan_owned :: #force_inline proc(
	plan: ^Struct_Plan($T),
	stmt: ^Stmt,
	dst: ^T,
	allocator := context.allocator,
) -> Error {
	return scan_stmt_owned(plan, stmt, dst, allocator)
}

// scan_row_borrowed decodes a borrowed Row view into dst.
@(require_results)
scan_row_borrowed :: #force_inline proc(plan: ^Struct_Plan($T), row: Row, dst: ^T) -> Error {
	#partial switch row.driver {
	case .SQLite:
		return _scan_sqlite_borrowed(plan, cast(^sqlite.Prepared_Stmt)row.handle, dst)
	case .Turso:
		return _scan_turso_borrowed(plan, cast(^turso.Stmt)row.handle, dst)
	}
	return .Unsupported_Query
}

// scan_row_owned decodes a borrowed Row view copying text/blob with allocator.
@(require_results)
scan_row_owned :: #force_inline proc(
	plan: ^Struct_Plan($T),
	row: Row,
	dst: ^T,
	allocator := context.allocator,
) -> Error {
	a := _effective_allocator(allocator)
	#partial switch row.driver {
	case .SQLite:
		return _scan_sqlite_owned(plan, cast(^sqlite.Prepared_Stmt)row.handle, dst, a)
	case .Turso:
		return _scan_turso_owned(plan, cast(^turso.Stmt)row.handle, dst, a)
	case:
		return .Unsupported_Query
	}
	return .Invalid_Argument
}

@(private, require_results)
_query_all_sqlite :: #force_inline proc(
	$T: typeid,
	db: ^sqlite.DB,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> ([]T, Error) {
	inline_params: [16]sqlite.Param
	conv: []sqlite.Param
	spill: []sqlite.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]sqlite.Param, len(params), a)
			if aerr != nil {
				return nil, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_sqlite_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	rows, e := sqlite.query_all_struct(
		T,
		db,
		sql,
		conv,
		sqlite.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return rows, _map_sqlite_err(e)
}

@(private, require_results)
_query_all_turso :: #force_inline proc(
	$T: typeid,
	c: ^turso.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> ([]T, Error) {
	inline_params: [16]turso.Param
	conv: []turso.Param
	spill: []turso.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]turso.Param, len(params), a)
			if aerr != nil {
				return nil, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_turso_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	rows, e := turso.query_all_struct(
		T,
		c,
		sql,
		conv,
		turso.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return rows, _map_turso_err(e)
}

@(private, require_results)
_query_all_postgres :: #force_inline proc(
	$T: typeid,
	c: ^postgres.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> ([]T, Error) {
	translated, terr := translate_placeholders_qmark_to_dollar(sql, a)
	if terr != .None {
		return nil, terr
	}
	defer delete(transmute([]u8)translated, a)
	inline_params: [16]postgres.Param
	conv: []postgres.Param
	spill: []postgres.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]postgres.Param, len(params), a)
			if aerr != nil {
				return nil, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_postgres_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	rows, e := postgres.query_all_struct(
		T,
		c,
		translated,
		conv,
		postgres.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return rows, _map_postgres_err(e)
}

@(private, require_results)
_query_all_mysql :: #force_inline proc(
	$T: typeid,
	c: ^mysql.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> ([]T, Error) {
	inline_params: [16]mysql.Query_Param
	conv: []mysql.Query_Param
	spill: []mysql.Query_Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]mysql.Query_Param, len(params), a)
			if aerr != nil {
				return nil, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_mysql_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	rows, e := mysql.query_all_struct(
		T,
		c,
		sql,
		conv,
		mysql.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return rows, _map_mysql_err(e)
}

// query_all_struct runs a parameterized SELECT and scans every row owned.
@(require_results)
query_all_struct :: proc(
	$T: typeid,
	c: Conn,
	sql: string,
	params: []Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> ([]T, Error) {
	a := _effective_allocator(allocator)
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		return _query_all_postgres(T, x, sql, params, opts, a)
	case ^mysql.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		return _query_all_mysql(T, x, sql, params, opts, a)
	case ^sqlite.DB:
		if x == nil {
			return nil, .Invalid_Argument
		}
		return _query_all_sqlite(T, x, sql, params, opts, a)
	case ^turso.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		return _query_all_turso(T, x, sql, params, opts, a)
	}
	return nil, .Invalid_Argument
}

@(private, require_results)
_query_one_sqlite :: #force_inline proc(
	$T: typeid,
	db: ^sqlite.DB,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> (val: T, err: Error) {
	inline_params: [16]sqlite.Param
	conv: []sqlite.Param
	spill: []sqlite.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]sqlite.Param, len(params), a)
			if aerr != nil {
				return val, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_sqlite_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	out, e := sqlite.query_one_struct(
		T,
		db,
		sql,
		conv,
		sqlite.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return out, _map_sqlite_err(e)
}

@(private, require_results)
_query_one_turso :: #force_inline proc(
	$T: typeid,
	c: ^turso.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> (val: T, err: Error) {
	inline_params: [16]turso.Param
	conv: []turso.Param
	spill: []turso.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]turso.Param, len(params), a)
			if aerr != nil {
				return val, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_turso_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	out, e := turso.query_one_struct(
		T,
		c,
		sql,
		conv,
		turso.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return out, _map_turso_err(e)
}

@(private, require_results)
_query_one_postgres :: #force_inline proc(
	$T: typeid,
	c: ^postgres.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> (val: T, err: Error) {
	translated, terr := translate_placeholders_qmark_to_dollar(sql, a)
	if terr != .None {
		return val, terr
	}
	defer delete(transmute([]u8)translated, a)
	inline_params: [16]postgres.Param
	conv: []postgres.Param
	spill: []postgres.Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]postgres.Param, len(params), a)
			if aerr != nil {
				return val, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_postgres_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	out, e := postgres.query_one_struct(
		T,
		c,
		translated,
		conv,
		postgres.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return out, _map_postgres_err(e)
}

@(private, require_results)
_query_one_mysql :: #force_inline proc(
	$T: typeid,
	c: ^mysql.Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	a: runtime.Allocator,
) -> (val: T, err: Error) {
	inline_params: [16]mysql.Query_Param
	conv: []mysql.Query_Param
	spill: []mysql.Query_Param
	if len(params) > 0 {
		if len(params) <= len(inline_params) {
			conv = inline_params[:len(params)]
		} else {
			buf, aerr := make([]mysql.Query_Param, len(params), a)
			if aerr != nil {
				return val, .Out_Of_Memory
			}
			spill = buf
			conv = spill
		}
		_fill_mysql_params(conv, params)
	}
	defer if spill != nil {
		delete(spill, a)
	}
	out, e := mysql.query_one_struct(
		T,
		c,
		sql,
		conv,
		mysql.Scan_Options{
			strict_columns = opts.strict_columns,
			validate_utf8 = opts.validate_utf8,
		},
		a,
	)
	return out, _map_mysql_err(e)
}

// query_one_struct runs a parameterized SELECT, returning No_Rows or Too_Many_Rows.
@(require_results)
query_one_struct :: proc(
	$T: typeid,
	c: Conn,
	sql: string,
	params: []Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (T, Error) {
	a := _effective_allocator(allocator)
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			zero: T
			return zero, .Invalid_Argument
		}
		return _query_one_postgres(T, x, sql, params, opts, a)
	case ^mysql.Conn:
		if x == nil {
			zero: T
			return zero, .Invalid_Argument
		}
		return _query_one_mysql(T, x, sql, params, opts, a)
	case ^sqlite.DB:
		if x == nil {
			zero: T
			return zero, .Invalid_Argument
		}
		return _query_one_sqlite(T, x, sql, params, opts, a)
	case ^turso.Conn:
		if x == nil {
			zero: T
			return zero, .Invalid_Argument
		}
		return _query_one_turso(T, x, sql, params, opts, a)
	}
	zero: T
	return zero, .Invalid_Argument
}

@(private)
_free_scalar_field :: proc(ti: ^runtime.Type_Info, p: rawptr, allocator: runtime.Allocator) {
	base := runtime.type_info_base(ti)
	if _, ok := base.variant.(^runtime.Type_Info_String); ok {
		s := (^string)(p)^
		if len(s) > 0 {
			delete(transmute([]u8)s, allocator)
		}
		(^string)(p)^ = ""
		return
	}
	if _, ok := base.variant.(^runtime.Type_Info_Slice); ok {
		sl := (^[]u8)(p)^
		if len(sl) > 0 {
			delete(sl, allocator)
		}
		(^[]u8)(p)^ = nil
	}
}

// free_owned_struct frees string and []u8 fields of one owned query_all_struct row.
free_owned_struct :: proc($T: typeid, dst: ^T, allocator := context.allocator) {
	if dst == nil {
		return
	}
	a := _effective_allocator(allocator)
	base := runtime.type_info_base(type_info_of(T))
	si, ok := base.variant.(^runtime.Type_Info_Struct)
	if !ok {
		dst^ = {}
		return
	}
	for fi in 0 ..< int(si.field_count) {
		p := rawptr(uintptr(dst) + si.offsets[fi])
		fti := runtime.type_info_base(si.types[fi])
		if u, uok := fti.variant.(^runtime.Type_Info_Union); uok {
			if u.no_nil || u.shared_nil || len(u.variants) != 1 || u.tag_type == nil {
				continue
			}
			if (^u64)(rawptr(uintptr(p) + u.tag_offset))^ == 0 {
				continue
			}
			_free_scalar_field(runtime.type_info_base(u.variants[0]), p, a)
		} else {
			_free_scalar_field(fti, p, a)
		}
	}
	dst^ = {}
}

// free_owned_structs frees every owned row and the row slice itself.
free_owned_structs :: proc($T: typeid, rows: []T, allocator := context.allocator) {
	if len(rows) == 0 {
		return
	}
	a := _effective_allocator(allocator)
	for i in 0 ..< len(rows) {
		free_owned_struct(T, &rows[i], a)
	}
	delete(rows, a)
}
