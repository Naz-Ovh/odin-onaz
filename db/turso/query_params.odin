// Parameterized exec/query helpers and high-tier owned struct queries.
package turso

import "base:runtime"

@(private = "package", require_results)
_bind_params :: proc(s: ^Stmt, params: []Param) -> Error {
	return bind_params_slice(s, params)
}

// exec_params binds params to a prepared write/DDL statement and runs it.
@(require_results)
exec_params :: proc(c: ^Conn, sql: string, params: ..Param) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	if _sql_has_nul(sql) {
		return .Null_Byte_In_SQL
	}
	st, perr := prepare(c, sql, c.allocator)
	if perr != .None {
		return perr
	}
	defer stmt_finalize(&st)
	if berr := _bind_params(&st, params); berr != .None {
		return berr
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

// query_all_struct runs a parameterized SELECT and scans every row owned.
@(require_results)
query_all_struct :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> ([]T, Error) {
	rows, plan, err := _collect_structs(T, c, sql, params, opts, allocator)
	struct_plan_destroy(&plan)
	return rows, err
}

// query_one_struct runs a parameterized SELECT, returning No_Rows or Too_Many_Rows.
@(require_results)
query_one_struct :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (T, Error) {
	zero: T
	rows, plan, err := _collect_structs(T, c, sql, params, opts, allocator)
	if err != .None {
		return zero, err
	}
	defer struct_plan_destroy(&plan)
	if len(rows) == 0 {
		if raw_data(rows) != nil {
			delete(rows, allocator)
		}
		return zero, .No_Rows
	}
	if len(rows) > 1 {
		_scan_destroy_rows(T, rows, &plan, allocator)
		delete(rows, allocator)
		return zero, .Too_Many_Rows
	}
	val := rows[0]
	delete(rows, allocator)
	return val, .None
}

@(private = "package", require_results)
_collect_structs :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	allocator: runtime.Allocator,
) -> (out: []T, plan: Struct_Plan, err: Error) {
	if c == nil {
		return nil, {}, .Invalid_Argument
	}
	if _sql_has_nul(sql) {
		return nil, {}, .Null_Byte_In_SQL
	}
	st, perr := prepare(c, sql, allocator)
	if perr != .None {
		return nil, {}, perr
	}
	defer stmt_finalize(&st)
	p, berr := struct_plan_build(T, &st, opts, allocator)
	if berr != .None {
		return nil, {}, berr
	}
	plan = p
	if err2 := _bind_params(&st, params); err2 != .None {
		struct_plan_destroy(&plan)
		return nil, {}, err2
	}
	rows, derr := make([dynamic]T, 0, 8, allocator)
	if derr != nil {
		struct_plan_destroy(&plan)
		return nil, {}, .Out_Of_Memory
	}
	pending: Error = .None
	for {
		res, serr := step(&st)
		if serr != .None {
			pending = serr
			break
		}
		if res == .Done {
			break
		}
		item: T
		scan_err := scan_stmt_owned(&plan, &st, &item, allocator)
		if scan_err != .None {
			pending = scan_err
			break
		}
		if _, aerr := append(&rows, item); aerr != nil {
			_scan_cleanup_item(&plan, &item, allocator)
			pending = .Out_Of_Memory
			break
		}
	}
	if pending != .None {
		_scan_destroy_rows(T, rows[:], &plan, allocator)
		delete(rows)
		struct_plan_destroy(&plan)
		return nil, {}, pending
	}
	if len(rows) == 0 {
		delete(rows)
		return nil, plan, .None
	}
	exact, aerr := make([]T, len(rows), allocator)
	if aerr != nil {
		_scan_destroy_rows(T, rows[:], &plan, allocator)
		delete(rows)
		struct_plan_destroy(&plan)
		return nil, {}, .Out_Of_Memory
	}
	copy(exact, rows[:])
	delete(rows)
	return exact, plan, .None
}

@(private = "package")
_scan_cleanup_item :: proc(plan: ^Struct_Plan, item: rawptr, allocator: runtime.Allocator) {
	_cleanup_owned(cast(uintptr)item, _plan_bindings(plan), allocator)
}

@(private = "package")
_scan_destroy_rows :: proc(
	$T: typeid,
	rows: []T,
	plan: ^Struct_Plan,
	allocator: runtime.Allocator,
) {
	_ = T
	bindings := _plan_bindings(plan)
	for &row in rows {
		_cleanup_owned(cast(uintptr)&row, bindings, allocator)
	}
}
