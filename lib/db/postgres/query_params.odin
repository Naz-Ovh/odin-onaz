// Blocking extended-query parameterized helpers and struct scans.
package postgres

import tls "onaz:crypto/tls"
import "core:mem"
import "core:strconv"

// Command_Result is the command tag and affected-row count of exec_params.
// tag borrows the connection send buffer until the next operation on Conn.
Command_Result :: struct {
	tag:           string,
	rows_affected: i64,
}

// exec_params runs a parameterized statement with Parse/Bind/Describe/Execute/Sync.
@(require_results)
exec_params :: proc(c: ^Conn, sql: string, params: ..Param) -> (res: Command_Result, err: Error) {
	if c == nil {
		return {}, .Invalid_Argument
	}
	if c.core.state != .Ready {
		return {}, .Invalid_State
	}
	if serr := _send_extended(c, sql, params, nil); serr != .None {
		return {}, serr
	}
	state: Exec_State
	pump: Event_Pump
	pending: Error = .None
	for {
		ev, ready, srv_err, perr := _pump_next_event(c, &pump)
		if perr != .None {
			_conn_shrink(c)
			return {}, perr
		}
		if srv_err {
			if pending == .None {
				pending = .Server_Error
			}
			continue
		}
		if ready {
			break
		}
		switch ev.kind {
		case .Command_Complete:
			_copy_exec_tag(&state, ev.tag)
		case .Copy_In_Response:
		case .Need_Flush, .Row_Description, .Data_Row, .Empty_Query, .Parse_Complete,
		     .Bind_Complete, .Close_Complete, .Parameter_Description, .No_Data,
		     .Portal_Suspended, .Notice, .Notification, .Copy_Out_Response,
		     .Copy_Data, .Copy_Done, .None, .Server_Error, .Ready:
		}
	}
	_conn_shrink(c)
	if pending != .None {
		return {}, pending
	}
	if len(c.send_buf) < state.tag_len {
		if gerr := _conn_ensure_send(c, state.tag_len); gerr != .None {
			return {}, gerr
		}
	}
	if state.tag_len > 0 {
		copy(c.send_buf[:state.tag_len], state.tag_buf[:state.tag_len])
	}
	res.tag = string(c.send_buf[:state.tag_len])
	res.rows_affected = state.rows_affected
	return res, .None
}

// query_all_struct runs an extended query and scans every row owned into allocator.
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

// query_one_struct runs an extended query, returning No_Rows or Too_Many_Rows when needed.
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
		_destroy_owned_rows(T, rows, &plan, allocator)
		delete(rows, allocator)
		return zero, .Too_Many_Rows
	}
	val := rows[0]
	delete(rows, allocator)
	return val, .None
}

// --- extended query framing and event pump ---

@(private)
Exec_State :: struct {
	tag_buf:       [128]u8,
	tag_len:       int,
	rows_affected: i64,
}

@(private)
_copy_exec_tag :: proc(st: ^Exec_State, tag: string) {
	n := min(len(tag), len(st.tag_buf))
	copy(st.tag_buf[:n], transmute([]byte)tag[:n])
	st.tag_len = n
	st.rows_affected = _parse_rows_affected(tag)
}

@(private)
_parse_rows_affected :: proc(tag: string) -> i64 {
	last := len(tag)
	for last > 0 && tag[last - 1] == ' ' {
		last -= 1
	}
	start := last
	for start > 0 && tag[start - 1] != ' ' {
		start -= 1
	}
	if start >= last {
		return 0
	}
	v, ok := strconv.parse_i64_of_base(tag[start:last], 10)
	if !ok {
		return 0
	}
	return v
}

@(private)
_send_extended :: proc(c: ^Conn, sql: string, params: []Param, result_formats: []Format_Code) -> Error {
	for {
		n, werr := _build_extended_frame(c.send_buf, sql, params, result_formats)
		if werr == .Output_Too_Small {
			if gerr := _conn_ensure_send(c, max(len(c.send_buf) * 2, len(c.send_buf) + 64)); gerr != .None {
				return gerr
			}
			continue
		}
		if werr != .None {
			return werr
		}
		return _conn_send_plain(c, c.send_buf[:n])
	}
}

@(private)
_build_extended_frame :: proc(
	buf: []u8,
	sql: string,
	params: []Param,
	result_formats: []Format_Code,
) -> (int, Error) {
	pos := 0
	n, err := _write_parse_params(buf[pos:], "", sql, params)
	if err != .None {
		return 0, err
	}
	pos += n
	n, err = _write_bind_params(buf[pos:], "", "", params, result_formats)
	if err != .None {
		return 0, err
	}
	pos += n
	n, err = write_describe(buf[pos:], .Portal, "")
	if err != .None {
		return 0, err
	}
	pos += n
	n, err = write_execute(buf[pos:], "", 0)
	if err != .None {
		return 0, err
	}
	pos += n
	n, err = write_sync(buf[pos:])
	if err != .None {
		return 0, err
	}
	return pos + n, .None
}

@(private)
Event_Pump :: struct {
	consumed: int,
}

@(private)
_pump_flush :: proc(c: ^Conn, pump: ^Event_Pump) {
	if pump.consumed <= 0 {
		return
	}
	rem := c.recv_len - pump.consumed
	if rem > 0 {
		copy(c.recv_buf[:rem], c.recv_buf[pump.consumed:c.recv_len])
	}
	c.recv_len = max(rem, 0)
	pump.consumed = 0
}

@(private)
_pump_next_event :: proc(
	c: ^Conn,
	pump: ^Event_Pump,
) -> (ev: Event, ready: bool, srv_err: bool, err: Error) {
	for {
		_pump_flush(c, pump)
		if c.recv_len > 0 {
			consumed, written, fev, ferr := core_feed(&c.core, c.recv_buf[:c.recv_len], c.send_buf)
			if ferr == .Output_Too_Small {
				if gerr := _conn_ensure_send(c, len(c.send_buf) * 2); gerr != .None {
					return {}, false, false, gerr
				}
				continue
			}
			if consumed > 0 {
				pump.consumed = consumed
			}
			if written > 0 {
				if serr := _conn_send_plain(c, c.send_buf[:written]); serr != .None {
					_pump_flush(c, pump)
					return {}, false, false, serr
				}
			}
			if ferr == .Need_More_Data {
				_pump_flush(c, pump)
			} else if ferr == .Server_Error {
				_pump_flush(c, pump)
				return fev, false, true, .None
			} else if ferr != .None {
				_pump_flush(c, pump)
				return {}, false, false, ferr
			} else if fev.kind == .Ready {
				_pump_flush(c, pump)
				return fev, true, false, .None
			} else if fev.kind == .Copy_In_Response {
				_pump_flush(c, pump)
				if cerr := _conn_send_copy_fail(c); cerr != .None {
					return {}, false, false, cerr
				}
				continue
			} else {
				return fev, false, false, .None
			}
		}
		if c.use_tls {
			if gerr := _conn_ensure_recv(c, c.recv_len + tls.MAX_PLAINTEXT_LEN); gerr != .None {
				return {}, false, false, gerr
			}
		} else if len(c.recv_buf) - c.recv_len < 1024 {
			if gerr := _conn_ensure_recv(c, c.recv_len + 4096); gerr != .None {
				return {}, false, false, gerr
			}
		}
		n, rerr := _conn_read_plain(c, c.recv_buf[c.recv_len:])
		if rerr != .None {
			return {}, false, false, rerr
		}
		if n <= 0 {
			return {}, false, false, .IO_Error
		}
		c.recv_len += n
	}
}

// --- struct collection ---

@(private)
_collect_structs :: proc(
	$T: typeid,
	c: ^Conn,
	sql: string,
	params: []Param,
	opts: Scan_Options,
	allocator: mem.Allocator,
) -> (out: []T, plan: Struct_Plan, err: Error) {
	if c == nil {
		return nil, {}, .Invalid_Argument
	}
	if c.core.state != .Ready {
		return nil, {}, .Invalid_State
	}
	formats := [1]Format_Code{.Binary}
	if serr := _send_extended(c, sql, params, formats[:]); serr != .None {
		return nil, {}, serr
	}
	rows, rerr := make([dynamic]T, 0, 8, allocator)
	if rerr != nil {
		return nil, {}, .Out_Of_Memory
	}
	plan_built := false
	pump: Event_Pump
	pending: Error = .None
	for {
		ev, ready, srv_err, perr := _pump_next_event(c, &pump)
		if perr != .None {
			pending = perr
			break
		}
		if srv_err {
			if pending == .None {
				pending = .Server_Error
			}
			continue
		}
		if ready {
			break
		}
		if ev.kind == .Row_Description {
			if pending == .None && !plan_built {
				p, berr := struct_plan_build(T, ev.columns, opts, allocator)
				if berr != .None {
					pending = berr
				} else {
					plan = p
					plan_built = true
				}
			}
		} else if ev.kind == .Data_Row {
			if pending != .None {
				continue
			}
			if !plan_built {
				pending = .Protocol_Error
				continue
			}
			item: T
			serr := scan_row_owned(&plan, ev.fields, &item, allocator)
			if serr != .None {
				pending = serr
				continue
			}
			append(&rows, item)
		}
	}
	_conn_shrink(c)
	if pending != .None {
		_destroy_owned_rows(T, rows[:], &plan, allocator)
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
		_destroy_owned_rows(T, rows[:], &plan, allocator)
		delete(rows)
		struct_plan_destroy(&plan)
		return nil, {}, .Out_Of_Memory
	}
	copy(exact, rows[:])
	delete(rows)
	return exact, plan, .None
}

@(private)
_destroy_owned_rows :: proc($T: typeid, rows: []T, plan: ^Struct_Plan, allocator: mem.Allocator) {
	bindings := _plan_bindings(plan)
	for &row in rows {
		_cleanup_owned(cast(uintptr)&row, bindings, allocator)
	}
}
