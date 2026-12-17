package mysql

import "base:runtime"

// Query_Param is one typed binary prepared-statement parameter; nil encodes SQL NULL.
Query_Param :: union {
	i16,
	i32,
	i64,
	u64,
	f32,
	f64,
	bool,
	string,
	[]u8,
}

@(private)
query_param_to_binary :: proc(qp: Query_Param) -> (p: Param, ok: bool) {
	switch v in qp {
	case nil:
		return Param{kind = .Null}, true
	case i16:
		return Param{kind = .Int, i = i64(v)}, true
	case i32:
		return Param{kind = .Int, i = i64(v)}, true
	case i64:
		return Param{kind = .Int, i = v}, true
	case u64:
		return Param{kind = .Uint, u = v}, true
	case f32:
		return Param{kind = .Float, f = f64(v)}, true
	case f64:
		return Param{kind = .Double, f = v}, true
	case bool:
		return Param{kind = .Int, i = 1 if v else 0}, true
	case string:
		return Param{kind = .String, bytes = transmute([]u8)v}, true
	case []u8:
		return Param{kind = .Blob, bytes = v}, true
	}
	return {}, false
}

@(private)
query_params_convert :: proc(
	inline: ^[32]Param,
	spill: ^[]Param,
	params: []Query_Param,
	allocator: runtime.Allocator,
) -> (
	out: []Param,
	err: Error,
) {
	if len(params) <= len(inline) {
		out = inline[:len(params)]
	} else {
		buf, aerr := make([]Param, len(params), allocator)
		if aerr != .None {
			return nil, .Out_Of_Memory
		}
		spill^ = buf
		out = buf
	}
	for qp, i in params {
		p, ok := query_param_to_binary(qp)
		if !ok {
			if len(spill^) > 0 {
				delete(spill^, allocator)
				spill^ = nil
			}
			return nil, .Invalid_Argument
		}
		out[i] = p
	}
	return out, .None
}

@(private)
conn_write_stmt_prepare :: proc(c: ^Conn, sql: string) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	for {
		if len(c.tx) < 1024 {
			resize(&c.tx, max(len(c.tx), 1024))
		}
		bw, werr := write_stmt_prepare(&c.core, c.tx[:], sql)
		if werr == .Output_Too_Small {
			resize(&c.tx, len(c.tx) * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		c.tx_len = bw
		if ferr := conn_flush_tx(c); ferr != .None {
			c.tx_len = 0
			return ferr
		}
		return .None
	}
}

@(private)
conn_write_stmt_execute :: proc(c: ^Conn, stmt_id: u32, params: []Param) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	for {
		if len(c.tx) < 1024 {
			resize(&c.tx, max(len(c.tx), 1024))
		}
		bw, werr := write_stmt_execute(&c.core, c.tx[:], stmt_id, params)
		if werr == .Output_Too_Small {
			resize(&c.tx, len(c.tx) * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		c.tx_len = bw
		if ferr := conn_flush_tx(c); ferr != .None {
			c.tx_len = 0
			return ferr
		}
		return .None
	}
}

@(private)
conn_write_stmt_close :: proc(c: ^Conn, stmt_id: u32) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	for {
		if len(c.tx) < 64 {
			resize(&c.tx, max(len(c.tx), 64))
		}
		bw, werr := write_stmt_close(&c.core, c.tx[:], stmt_id)
		if werr == .Output_Too_Small {
			resize(&c.tx, len(c.tx) * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		c.tx_len = bw
		if ferr := conn_flush_tx(c); ferr != .None {
			c.tx_len = 0
			return ferr
		}
		return .None
	}
}

@(private)
Stmt_Prepare_State :: struct {
	ok:  Prepare_OK,
	got: bool,
}

@(private)
stmt_prepare_cb :: proc(user: rawptr, ev: Event) -> Error {
	st := (^Stmt_Prepare_State)(user)
	if ev.kind == .Prepare_OK {
		st.ok = ev.prepare_ok
		st.got = true
	}
	return .None
}

@(private)
conn_stmt_prepare :: proc(c: ^Conn, sql: string) -> (Prepare_OK, Error) {
	if err := conn_write_stmt_prepare(c, sql); err != .None {
		return {}, err
	}
	st := Stmt_Prepare_State{}
	if err := conn_pump(c, stmt_prepare_cb, &st, true); err != .None {
		return {}, err
	}
	if !st.got {
		return {}, .Protocol_Error
	}
	return st.ok, .None
}

@(private)
Stmt_Exec_State :: struct {
	ok:  OK_Packet,
	got: bool,
}

@(private)
stmt_exec_cb :: proc(user: rawptr, ev: Event) -> Error {
	st := (^Stmt_Exec_State)(user)
	if ev.kind == .OK {
		st.ok = ev.ok
		st.got = true
	}
	return .None
}

@(private)
conn_stmt_close :: proc(c: ^Conn, stmt_id: u32) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	return conn_write_stmt_close(c, stmt_id)
}

// exec_params prepares, executes and closes a binary prepared statement.
@(require_results)
exec_params :: proc(c: ^Conn, sql: string, params: ..Query_Param) -> (OK_Packet, Error) {
	if c == nil || !c.connected || c.core.state != .Ready {
		return {}, .Invalid_State
	}
	a := use_allocator(c.allocator)
	inline: [32]Param = {}
	spill: []Param = nil
	binary, cerr := query_params_convert(&inline, &spill, params, a)
	if cerr != .None {
		return {}, cerr
	}
	defer if spill != nil {
		delete(spill, a)
	}
	prep, perr := conn_stmt_prepare(c, sql)
	if perr != .None {
		return {}, perr
	}
	stmt_id := prep.statement_id
	if int(prep.num_params) != len(binary) {
		if close_err := conn_stmt_close(c, stmt_id); close_err != .None {
			return {}, close_err
		}
		return {}, .Invalid_Argument
	}
	run_err := conn_write_stmt_execute(c, stmt_id, binary)
	ok: OK_Packet
	if run_err == .None {
		st := Stmt_Exec_State{}
		run_err = conn_pump(c, stmt_exec_cb, &st, true)
		if run_err == .None && st.got {
			ok = st.ok
		}
	}
	if c.connected && c.core.state == .Ready {
		if close_err := conn_stmt_close(c, stmt_id); run_err == .None {
			run_err = close_err
		}
	}
	return ok, run_err
}

@(private)
Query_Struct_State :: struct($T: typeid) {
	allocator:  runtime.Allocator,
	opts:       Scan_Options,
	cols:       [dynamic]Column_Def,
	plan:       Struct_Plan,
	plan_built: bool,
	rows:       [dynamic]T,
	max_rows:   int,
	row_count:  int,
	err:        Error,
}

@(private)
query_struct_event :: proc($T: typeid, st: ^Query_Struct_State(T), ev: Event) {
	if st.err != .None {
		return
	}
	switch ev.kind {
	case .Column_Def:
		name, cerr := clone_owned_string(ev.column.name, st.allocator)
		if cerr != .None {
			st.err = .Out_Of_Memory
			return
		}
		append(&st.cols, Column_Def{name = name})
	case .Binary_Row, .Text_Row:
		if !st.plan_built {
			plan, perr := struct_plan_build(T, st.cols[:], st.opts, st.allocator)
			st.plan = plan
			st.plan_built = true
			if perr != .None {
				st.err = perr
				return
			}
		}
		if st.max_rows >= 0 && st.row_count >= st.max_rows {
			st.err = .Too_Many_Rows
			return
		}
		zero: T
		append(&st.rows, zero)
		row := &st.rows[len(st.rows) - 1]
		serr: Error
		if ev.kind == .Binary_Row {
			serr = scan_binary_row_owned(&st.plan, ev.values, row, st.allocator)
		} else {
			serr = scan_text_row_owned(&st.plan, ev.values, row, st.allocator)
		}
		if serr != .None {
			resize(&st.rows, len(st.rows) - 1)
			st.err = serr
			return
		}
		st.row_count += 1
	case .None, .Need_Flush, .Need_TLS, .Ready, .OK, .ERR, .EOF, .Prepare_OK,
	     .Result_Set_End:
	}
}

@(private)
query_struct_pump :: proc($T: typeid, c: ^Conn, st: ^Query_Struct_State(T)) -> Error {
	for {
		if c.tx_len > 0 {
			if ferr := conn_flush_tx(c); ferr != .None {
				return ferr
			}
		}
		consumed, sw, ev, ferr := core_feed(&c.core, c.rx[:c.rx_len], c.tx[:])
		if ferr == .Output_Too_Small {
			conn_shift_rx(c, consumed)
			resize(&c.tx, max(len(c.tx) * 2, 1024))
			continue
		}
		if sw > 0 {
			c.tx_len = sw
			if werr := conn_flush_tx(c); werr != .None {
				return werr
			}
		}
		if ferr == .Need_More_Data {
			conn_shift_rx(c, consumed)
			if rerr := conn_read_some(c); rerr != .None {
				return rerr
			}
			continue
		}
		if ferr != .None {
			if ev.kind == .ERR {
				conn_store_err(c, ev.err_packet)
			}
			conn_shift_rx(c, consumed)
			return ferr
		}
		if ev.kind != .None {
			query_struct_event(T, st, ev)
		}
		conn_shift_rx(c, consumed)
		if c.core.state == .Ready {
			return .None
		}
		if sw == 0 && consumed == 0 && ev.kind == .None {
			if rerr := conn_read_some(c); rerr != .None {
				return rerr
			}
		}
	}
}

@(private)
query_struct_state_destroy :: proc($T: typeid, st: ^Query_Struct_State(T), free_rows: bool) {
	if free_rows && st.plan_built {
		for i in 0 ..< len(st.rows) {
			struct_value_destroy(T, &st.rows[i], st.allocator)
		}
	}
	delete(st.rows)
	if st.plan_built {
		struct_plan_destroy(&st.plan)
	}
	for col in st.cols {
		if len(col.name) > 0 {
			delete(transmute([]u8)col.name, st.allocator)
		}
	}
	delete(st.cols)
	st^ = {}
}

@(private)
query_struct_run :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Query_Param,
	opts: Scan_Options,
	allocator: runtime.Allocator,
	max_rows: int,
) -> (
	out: []T,
	err: Error,
) {
	if c == nil || !c.connected || c.core.state != .Ready {
		return nil, .Invalid_State
	}
	a := use_allocator(allocator)
	inline: [32]Param = {}
	spill: []Param = nil
	binary, cerr := query_params_convert(&inline, &spill, params, a)
	if cerr != .None {
		return nil, cerr
	}
	defer if spill != nil {
		delete(spill, a)
	}
	prep, perr := conn_stmt_prepare(c, sql)
	if perr != .None {
		return nil, perr
	}
	stmt_id := prep.statement_id
	if int(prep.num_params) != len(binary) {
		if close_err := conn_stmt_close(c, stmt_id); close_err != .None {
			return nil, close_err
		}
		return nil, .Invalid_Argument
	}
	st := Query_Struct_State(T){
		allocator = a,
		opts      = opts,
		cols      = make([dynamic]Column_Def, 0, 0, a),
		rows      = make([dynamic]T, 0, 0, a),
		max_rows  = max_rows,
	}
	run_err := conn_write_stmt_execute(c, stmt_id, binary)
	if run_err == .None {
		run_err = query_struct_pump(T, c, &st)
	}
	if run_err == .None && st.err != .None {
		run_err = st.err
	}
	if c.connected && c.core.state == .Ready {
		if close_err := conn_stmt_close(c, stmt_id); run_err == .None {
			run_err = close_err
		}
	}
	if run_err != .None {
		query_struct_state_destroy(T, &st, true)
		return nil, run_err
	}
	if len(st.rows) > 0 {
		buf, aerr := make([]T, len(st.rows), a)
		if aerr != .None {
			query_struct_state_destroy(T, &st, true)
			return nil, .Out_Of_Memory
		}
		copy(buf, st.rows[:])
		out = buf
	}
	query_struct_state_destroy(T, &st, false)
	return out, .None
}

// query_all_struct runs a binary prepared query and scans all rows into owned structs.
@(require_results)
query_all_struct :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Query_Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> ([]T, Error) {
	return query_struct_run(T, c, sql, params, opts, allocator, -1)
}

// query_one_struct runs a binary prepared query and scans exactly one row into an owned struct.
@(require_results)
query_one_struct :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Query_Param = nil,
	opts := Scan_Options{},
	allocator := context.allocator,
) -> (T, Error) {
	rows, err := query_struct_run(T, c, sql, params, opts, allocator, 1)
	if err != .None {
		zero: T
		return zero, err
	}
	if len(rows) == 0 {
		zero: T
		return zero, .No_Rows
	}
	a := use_allocator(allocator)
	result := rows[0]
	rows[0] = {}
	delete(rows, a)
	return result, .None
}

@(private)
scan_free_scalar :: proc(base_ti: ^runtime.Type_Info, p: rawptr, allocator: runtime.Allocator) {
	if _, ok := base_ti.variant.(^runtime.Type_Info_String); ok {
		old := (^string)(p)^
		if len(old) > 0 {
			delete(transmute([]u8)old, allocator)
		}
		(^string)(p)^ = ""
		return
	}
	if _, ok := base_ti.variant.(^runtime.Type_Info_Slice); ok {
		old := (^[]u8)(p)^
		if len(old) > 0 {
			delete(old, allocator)
		}
		(^[]u8)(p)^ = nil
	}
}

// struct_value_destroy frees owned string/[]u8 fields of one scanned struct value.
struct_value_destroy :: proc($T: typeid, dst: ^T, allocator := context.allocator) {
	if dst == nil {
		return
	}
	a := use_allocator(allocator)
	ti := runtime.type_info_base(type_info_of(T))
	si, ok := ti.variant.(^runtime.Type_Info_Struct)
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
			scan_free_scalar(runtime.type_info_base(u.variants[0]), p, a)
		} else {
			scan_free_scalar(fti, p, a)
		}
	}
	dst^ = {}
}

// struct_values_destroy frees owned fields of each row and then the returned slice.
struct_values_destroy :: proc($T: typeid, values: []T, allocator := context.allocator) {
	if len(values) == 0 {
		return
	}
	a := use_allocator(allocator)
	for i in 0 ..< len(values) {
		struct_value_destroy(T, &values[i], a)
	}
	delete(values, a)
}
