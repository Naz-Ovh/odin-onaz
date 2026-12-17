// Prepared statement API, parameter binding and high-tier execution helpers.
package turso

import "base:runtime"
import "core:strings"

// Row_Owned is one owned result row returned by query_all.
Row_Owned :: struct {
	values: []Mem,
}

// Stmt is one parsed and prepared SQL statement handle.
Stmt :: struct {
	c:              ^Conn,
	allocator:      runtime.Allocator,
	sql:            string,
	ast:            AST,
	stmt_id:        Stmt_Id,
	kind:           Ast_Stmt_Kind,
	is_select:      bool,
	bindings:       []Mem,
	binding_owned:  []bool,
	binding_caps:   []int,
	param_names:    [dynamic]string,
	param_slots:    []int,
	result_names:   []string,
	result_count:   int,
	result_rows:    []Row_Owned,
	result_pos:     int,
	current_row:    int,
	temps:          [dynamic][]u8,
	temp_slices:    [dynamic][]Mem,
	scratch_text:   [64]u8,
	started:        bool,
	done:           bool,
	failed:         bool,
	fail_err:       Error,
}

@(private = "package")
_free_temps :: proc(s: ^Stmt) {
	for t in s.temps {
		if t != nil {
			delete(t, s.allocator)
		}
	}
	if s.temps != nil {
		delete(s.temps)
	}
	s.temps = {}
	for sc in s.temp_slices {
		if sc != nil {
			delete(sc, s.allocator)
		}
	}
	if s.temp_slices != nil {
		delete(s.temp_slices)
	}
	s.temp_slices = {}
}

@(private = "package")
_free_result_rows :: proc(s: ^Stmt) {
	for row in s.result_rows {
		if row.values != nil {
			delete(row.values, s.allocator)
		}
	}
	if s.result_rows != nil {
		delete(s.result_rows, s.allocator)
	}
	s.result_rows = nil
}

@(private = "package")
_release_binding_slot :: proc(s: ^Stmt, slot: int) {
	if slot < 0 || slot >= len(s.bindings) {
		return
	}
	if slot < len(s.binding_owned) && s.binding_owned[slot] {
		if s.bindings[slot].bytes != nil {
			delete(s.bindings[slot].bytes, s.allocator)
		}
		s.binding_owned[slot] = false
	}
	if slot < len(s.binding_caps) {
		s.binding_caps[slot] = 0
	}
	s.bindings[slot] = Mem{}
}

@(private = "package")
_release_bindings :: proc(s: ^Stmt) {
	for i in 0 ..< len(s.bindings) {
		_release_binding_slot(s, i)
	}
}

@(private = "package", require_results)
_prepare_param_slots :: proc(s: ^Stmt) -> Error {
	count := len(s.ast.exprs)
	slots, serr := make([]int, count, s.allocator)
	if serr != nil {
		return .Out_Of_Memory
	}
	s.param_slots = slots
	s.param_names.allocator = s.allocator
	if _, aerr := append(&s.param_names, ""); aerr != nil {
		return .Out_Of_Memory
	}
	next_anon := 1
	max_idx := 0
	for i := 1; i < count; i += 1 {
		expr := s.ast.exprs[i]
		if expr.kind != .Param {
			continue
		}
		p, ok := expr.data.(Param_Expr)
		if !ok {
			return .Syntax_Error
		}
		text := p.text
		idx := 0
		if text == "?" {
			idx = next_anon
		} else if len(text) > 1 && text[0] == '?' {
			n := 0
			valid := true
			for k in 1 ..< len(text) {
				c := text[k]
				if c < '0' || c > '9' { valid = false; break }
				n = n * 10 + int(c - '0')
				if n > 1000000 { valid = false; break }
			}
			if !valid || n <= 0 { return .Syntax_Error }
			idx = n
		} else {
			for k in 1 ..< len(s.param_names) {
				if s.param_names[k] == text {
					idx = k
					break
				}
			}
			if idx == 0 {
				idx = next_anon
			}
		}
		if idx <= 0 {
			return .Syntax_Error
		}
		for len(s.param_names) <= idx {
			if _, aerr2 := append(&s.param_names, ""); aerr2 != nil {
				return .Out_Of_Memory
			}
		}
		if len(s.param_names[idx]) == 0 {
			s.param_names[idx] = text
		}
		s.param_slots[i] = idx
		if idx > max_idx { max_idx = idx }
		if idx == next_anon {
			next_anon = idx + 1
			for next_anon < len(s.param_names) && len(s.param_names[next_anon]) != 0 {
				next_anon += 1
			}
		}
	}
	if max_idx > 0 {
		binds, berr := make([]Mem, max_idx, s.allocator)
		if berr != nil { return .Out_Of_Memory }
		owned, oerr := make([]bool, max_idx, s.allocator)
		if oerr != nil {
			delete(binds, s.allocator)
			return .Out_Of_Memory
		}
		caps, caperr := make([]int, max_idx, s.allocator)
		if caperr != nil {
			delete(owned, s.allocator)
			delete(binds, s.allocator)
			return .Out_Of_Memory
		}
		s.bindings = binds
		s.binding_owned = owned
		s.binding_caps = caps
	}
	return .None
}

// prepare compiles one SQL statement into a reusable Stmt.
@(require_results)
prepare :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> (s: Stmt, err: Error) {
	if c == nil || !c.is_open {
		return s, .Invalid_Argument
	}
	if len(sql) == 0 {
		return s, .Syntax_Error
	}
	if _sql_has_nul(sql) {
		return s, .Null_Byte_In_SQL
	}
	s.allocator = allocator
	s.c = c
	cloned, cerr := strings.clone(sql, allocator)
	if cerr != nil {
		s.allocator = {}
		return s, .Out_Of_Memory
	}
	s.sql = cloned
	if aerr := ast_init(&s.ast, allocator); aerr != .None {
		stmt_finalize(&s)
		return s, aerr
	}
	stmts, perr := parse_sql(s.sql, &s.ast)
	if perr.err != .None {
		stmt_finalize(&s)
		return s, perr.err
	}
	if len(stmts) != 1 {
		stmt_finalize(&s)
		return s, .Syntax_Error
	}
	s.stmt_id = stmts[0]
	ast_stmt_ptr := ast_stmt(&s.ast, s.stmt_id)
	if ast_stmt_ptr == nil {
		stmt_finalize(&s)
		return s, .Syntax_Error
	}
	s.kind = ast_stmt_ptr.kind
	s.is_select = s.kind == .Select
	if pverr := _prepare_param_slots(&s); pverr != .None {
		stmt_finalize(&s)
		return s, pverr
	}
	if s.is_select {
		if eerr := ensure_catalog(c); eerr != .None {
			stmt_finalize(&s)
			return s, eerr
		}
		sel: Select_Stmt
		#partial switch value in ast_stmt_ptr.data {
		case Select_Stmt:
			sel = value
		case:
			stmt_finalize(&s)
			return s, .Syntax_Error
		}
		names, nerr := select_result_names(c, &s.ast, sel, allocator)
		if nerr != .None {
			stmt_finalize(&s)
			return s, nerr
		}
		s.result_names = names
		s.result_count = len(names)
		s.current_row = -1
		return s, .None
	}
	switch s.kind {
	case .Insert, .Update, .Delete, .Create_Table, .Drop:
		if !c.writable {
			stmt_finalize(&s)
			return s, .Read_Only
		}
	case .Begin, .Commit, .Rollback, .Savepoint, .Release:
	case .Select, .Create_Index, .Create_View, .Pragma, .Explain:
		stmt_finalize(&s)
		return s, .Unsupported_Query
	}
	s.current_row = -1
	return s, .None
}

// stmt_finalize frees the statement and every owned buffer.
stmt_finalize :: proc(s: ^Stmt) {
	if s == nil {
		return
	}
	allocator := s.allocator
	if allocator.procedure != nil {
		_release_bindings(s)
		if s.bindings != nil { delete(s.bindings, allocator) }
		if s.binding_owned != nil { delete(s.binding_owned, allocator) }
		if s.binding_caps != nil { delete(s.binding_caps, allocator) }
		if s.param_names != nil { delete(s.param_names) }
		if s.param_slots != nil { delete(s.param_slots, allocator) }
		for name in s.result_names {
			if len(name) > 0 { delete(name, allocator) }
		}
		if s.result_names != nil { delete(s.result_names, allocator) }
		_free_result_rows(s)
		_free_temps(s)
		ast_destroy(&s.ast)
		if len(s.sql) > 0 && raw_data(s.sql) != nil {
			delete(s.sql, allocator)
		}
	}
	s^ = {}
}

// stmt_reset resets execution state while keeping compiled SQL and bindings.
stmt_reset :: proc(s: ^Stmt) {
	if s == nil || s.allocator.procedure == nil {
		return
	}
	_free_result_rows(s)
	_free_temps(s)
	s.result_pos = 0
	s.current_row = -1
	s.started = false
	s.done = false
	s.failed = false
	s.fail_err = .None
}

// stmt_clear_bindings resets every bound parameter to NULL.
stmt_clear_bindings :: proc(s: ^Stmt) {
	if s == nil || s.allocator.procedure == nil {
		return
	}
	_release_bindings(s)
}

@(private = "package", require_results)
_bind_slot :: proc(s: ^Stmt, index: int) -> (int, Error) {
	if s == nil || s.allocator.procedure == nil {
		return 0, .Invalid_Argument
	}
	if index < 1 || index > len(s.bindings) {
		return 0, .Parameter_Out_Of_Range
	}
	return index - 1, .None
}

// bind_null binds SQL NULL to the 1-based parameter index.
@(require_results)
bind_null :: proc(s: ^Stmt, index: int) -> Error {
	slot, err := _bind_slot(s, index)
	if err != .None { return err }
	_release_binding_slot(s, slot)
	return .None
}

// bind_i64 binds an integer parameter.
@(require_results)
bind_i64 :: proc(s: ^Stmt, index: int, value: i64) -> Error {
	slot, err := _bind_slot(s, index)
	if err != .None { return err }
	_release_binding_slot(s, slot)
	s.bindings[slot] = mem_int(value)
	return .None
}

// bind_f64 binds a real parameter.
@(require_results)
bind_f64 :: proc(s: ^Stmt, index: int, value: f64) -> Error {
	slot, err := _bind_slot(s, index)
	if err != .None { return err }
	_release_binding_slot(s, slot)
	s.bindings[slot] = mem_real(value)
	return .None
}

@(private = "package", require_results)
_bind_bytes_kind :: proc(s: ^Stmt, index: int, value: []u8, kind: Mem_Kind) -> Error {
	slot, err := _bind_slot(s, index)
	if err != .None { return err }
	if len(value) == 0 {
		_release_binding_slot(s, slot)
		s.bindings[slot] = Mem{kind = kind}
		return .None
	}
	old_owned := slot < len(s.binding_owned) && s.binding_owned[slot]
	old_bytes := s.bindings[slot].bytes
	old_cap := s.binding_caps[slot] if slot < len(s.binding_caps) else 0
	if old_owned && old_bytes != nil && old_cap >= len(value) {
		dst := old_bytes[:len(value)]
		copy(dst, value)
		s.bindings[slot] = Mem{kind = kind, bytes = dst}
		s.binding_owned[slot] = true
		return .None
	}
	data, aerr := make([]u8, len(value), s.allocator)
	if aerr != nil { return .Out_Of_Memory }
	copy(data, value)
	_release_binding_slot(s, slot)
	s.bindings[slot] = Mem{kind = kind, bytes = data}
	s.binding_owned[slot] = true
	if slot < len(s.binding_caps) {
		s.binding_caps[slot] = len(value)
	}
	return .None
}

// bind_text copies value into statement storage and binds a text parameter.
@(require_results)
bind_text :: proc(s: ^Stmt, index: int, value: string) -> Error {
	return _bind_bytes_kind(s, index, transmute([]u8)value, .Text)
}

// bind_blob copies value into statement storage and binds a blob parameter.
@(require_results)
bind_blob :: proc(s: ^Stmt, index: int, value: []u8) -> Error {
	return _bind_bytes_kind(s, index, value, .Blob)
}

// bind_parameter_index returns the 1-based slot for a named/explicit parameter.
@(require_results)
bind_parameter_index :: proc(s: ^Stmt, name: string) -> int {
	if s == nil || len(name) == 0 || s.allocator.procedure == nil {
		return 0
	}
	for i in 1 ..< len(s.param_names) {
		if s.param_names[i] == name {
			return i
		}
	}
	if name[0] == '?' && len(name) > 1 {
		n := 0
		valid := true
		for i in 1 ..< len(name) {
			c := name[i]
			if c < '0' || c > '9' { valid = false; break }
			n = n * 10 + int(c - '0')
		}
		if valid && n >= 1 && n <= len(s.bindings) {
			return n
		}
	}
	if name[0] != '?' && name[0] != ':' && name[0] != '@' && name[0] != '$' {
		for i in 1 ..< len(s.param_names) {
			stored := s.param_names[i]
			if len(stored) > 1 && stored[1:] == name {
				return i
			}
		}
	}
	return 0
}

@(private = "package", require_results)
bind_params_slice :: proc(s: ^Stmt, params: []Param) -> Error {
	for i in 0 ..< len(params) {
		switch p in params[i] {
		case nil:
			if berr := bind_null(s, i + 1); berr != .None { return berr }
		case i16:
			if berr := bind_i64(s, i + 1, i64(p)); berr != .None { return berr }
		case i32:
			if berr := bind_i64(s, i + 1, i64(p)); berr != .None { return berr }
		case i64:
			if berr := bind_i64(s, i + 1, p); berr != .None { return berr }
		case f32:
			if berr := bind_f64(s, i + 1, f64(p)); berr != .None { return berr }
		case f64:
			if berr := bind_f64(s, i + 1, p); berr != .None { return berr }
		case bool:
			if berr := bind_i64(s, i + 1, 1 if p else 0); berr != .None { return berr }
		case string:
			if berr := bind_text(s, i + 1, p); berr != .None { return berr }
		case []u8:
			if berr := bind_blob(s, i + 1, p); berr != .None { return berr }
		}
	}
	return .None
}

// step executes bytecode until the next result row or completion.
@(require_results)
step :: proc(s: ^Stmt) -> (Step_Result, Error) {
	if s == nil || s.c == nil || s.allocator.procedure == nil {
		return .Done, .Invalid_Argument
	}
	if s.done {
		if s.failed {
			return .Done, s.fail_err
		}
		return .Done, .None
	}
	if !s.started {
		s.started = true
		if s.is_select {
			ast_stmt_ptr := ast_stmt(&s.ast, s.stmt_id)
			if ast_stmt_ptr == nil {
				s.done = true; s.failed = true; s.fail_err = .Syntax_Error
				return .Done, .Syntax_Error
			}
			sel: Select_Stmt
			#partial switch value in ast_stmt_ptr.data {
			case Select_Stmt:
				sel = value
			case:
				s.done = true; s.failed = true; s.fail_err = .Syntax_Error
				return .Done, .Syntax_Error
			}
			rows, rerr := execute_select(s, sel, s.allocator)
			if rerr != .None {
				s.done = true; s.failed = true; s.fail_err = rerr
				return .Done, rerr
			}
			s.result_rows = rows
			s.result_pos = 0
		} else {
			err := _step_write_stmt(s)
			s.done = true
			if err != .None {
				s.failed = true
				s.fail_err = err
				return .Done, err
			}
			return .Done, .None
		}
	}
	if s.result_pos >= len(s.result_rows) {
		s.done = true
		return .Done, .None
	}
	s.current_row = s.result_pos
	s.result_pos += 1
	return .Row, .None
}

@(private = "package", require_results)
_step_write_stmt :: proc(s: ^Stmt) -> Error {
	ast_stmt_ptr := ast_stmt(&s.ast, s.stmt_id)
	if ast_stmt_ptr == nil {
		return .Syntax_Error
	}
	switch ast_stmt_ptr.kind {
	case .Begin:
		return tx_begin(s.c)
	case .Commit:
		return tx_commit(s.c)
	case .Rollback:
		#partial switch value in ast_stmt_ptr.data {
		case Rollback_Stmt:
			if len(value.savepoint) > 0 {
				return tx_rollback_to(s.c, value.savepoint)
			}
		}
		return tx_rollback(s.c)
	case .Savepoint:
		#partial switch value in ast_stmt_ptr.data {
		case Savepoint_Stmt:
			if len(value.name) == 0 {
				return .Syntax_Error
			}
			return tx_savepoint(s.c, value.name)
		}
		return .Syntax_Error
	case .Release:
		#partial switch value in ast_stmt_ptr.data {
		case Release_Stmt:
			if len(value.name) == 0 {
				return .Syntax_Error
			}
			return tx_release(s.c, value.name)
		}
		return .Syntax_Error
	case .Select:
		return .Invalid_Argument
	case .Insert, .Update, .Delete, .Create_Table, .Drop:
		return _execute_write_core(s, ast_stmt_ptr)
	case .Create_Index, .Create_View, .Pragma, .Explain:
		return .Unsupported_Query
	}
	return .Unsupported_Query
}

@(private = "package", require_results)
_execute_write_core :: proc(s: ^Stmt, ast_stmt_ptr: ^Ast_Stmt) -> Error {
	c := s.c
	if !c.writable {
		return .Read_Only
	}
	auto_tx := !c.explicit_txn
	if auto_tx {
		if berr := pager_begin(&c.pager); berr != .None {
			return berr
		}
	}
	c.last_changes = 0
	err: Error = .None
	switch value in ast_stmt_ptr.data {
	case Insert_Stmt:
		err = execute_insert(s, value)
	case Update_Stmt:
		err = execute_update(s, value)
	case Delete_Stmt:
		err = execute_delete(s, value)
	case Create_Table_Stmt:
		err = execute_create_table(s, value)
	case Drop_Stmt:
		err = execute_drop_table(s, value)
	case Select_Stmt, Create_Index_Stmt, Create_View_Stmt, Begin_Stmt,
		Commit_Stmt, Rollback_Stmt, Savepoint_Stmt, Release_Stmt, Pragma_Stmt,
		Explain_Stmt:
		err = .Unsupported_Query
	}
	if auto_tx {
		if err == .None {
			if cerr := pager_commit(&c.pager); cerr != .None {
				_ = pager_rollback(&c.pager)
				err = cerr
			}
		} else {
			_ = pager_rollback(&c.pager)
		}
	}
	return err
}

@(private = "package", require_results)
_capture_current_row :: proc(s: ^Stmt, allocator: runtime.Allocator) -> (Row_Owned, Error) {
	if s.current_row < 0 || s.current_row >= len(s.result_rows) {
		return {}, .No_Rows
	}
	src := s.result_rows[s.current_row].values
	vals, aerr := make([]Mem, len(src), allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	for i in 0 ..< len(src) {
		m := src[i]
		if (m.kind == .Text || m.kind == .Blob) && len(m.bytes) > 0 {
			buf, berr := make([]u8, len(m.bytes), allocator)
			if berr != nil {
				for k in 0 ..< i {
					if src[k].kind == .Text || src[k].kind == .Blob {
						// free clones made above
						delete(vals[k].bytes, allocator)
					}
				}
				delete(vals, allocator)
				return {}, .Out_Of_Memory
			}
			copy(buf, m.bytes)
			m.bytes = buf
		} else if m.kind == .Text || m.kind == .Blob {
			m.bytes = nil
		}
		vals[i] = m
	}
	return Row_Owned{values = vals}, .None
}

// column_count returns the number of result columns.
@(require_results)
column_count :: proc(s: ^Stmt) -> int {
	if s == nil || s.allocator.procedure == nil {
		return 0
	}
	return len(s.result_names)
}

// column_name returns a borrowed result column name.
@(require_results)
column_name :: proc(s: ^Stmt, index: int) -> string {
	if s == nil || s.allocator.procedure == nil || index < 0 || index >= len(s.result_names) {
		return ""
	}
	return s.result_names[index]
}

@(private = "package", require_results)
_column_mem :: #force_inline proc(s: ^Stmt, index: int) -> (Mem, bool) {
	if s == nil || s.current_row < 0 || s.current_row >= len(s.result_rows) || index < 0 {
		return Mem{}, false
	}
	row := s.result_rows[s.current_row]
	if index >= len(row.values) {
		return Mem{}, false
	}
	return row.values[index], true
}

// column_value returns a borrowed copy of the current column register.
@(require_results)
column_value :: proc(s: ^Stmt, index: int) -> Mem {
	m, ok := _column_mem(s, index)
	if !ok { return Mem{} }
	return m
}

// column_type returns the storage class of a result column.
@(require_results)
column_type :: proc(s: ^Stmt, index: int) -> Column_Type {
	m, ok := _column_mem(s, index)
	if !ok { return .Null }
	switch m.kind {
	case .Null: return .Null
	case .Int: return .Integer
	case .Real: return .Real
	case .Text: return .Text
	case .Blob: return .Blob
	}
	return .Null
}

// column_is_null reports whether a result column is SQL NULL.
@(require_results)
column_is_null :: proc(s: ^Stmt, index: int) -> bool {
	m, ok := _column_mem(s, index)
	if !ok { return true }
	return m.kind == .Null
}

// column_i64 reads a result column with SQLite integer coercion.
@(require_results)
column_i64 :: proc(s: ^Stmt, index: int) -> i64 {
	m, ok := _column_mem(s, index)
	if !ok { return 0 }
	return mem_to_i64(m)
}

// column_f64 reads a result column with SQLite real coercion.
@(require_results)
column_f64 :: proc(s: ^Stmt, index: int) -> f64 {
	m, ok := _column_mem(s, index)
	if !ok { return 0 }
	return mem_to_f64(m)
}

// column_text returns a borrowed text view valid until the next step or reset.
@(require_results)
column_text :: proc(s: ^Stmt, index: int) -> string {
	m, ok := _column_mem(s, index)
	if !ok || m.kind == .Null {
		return ""
	}
	if m.kind == .Text || m.kind == .Blob {
		return string(m.bytes)
	}
	text, _ := mem_text_buffer(m, s.scratch_text[:])
	return text
}

// column_blob returns borrowed bytes valid until the next step or reset.
@(require_results)
column_blob :: proc(s: ^Stmt, index: int) -> []u8 {
	m, ok := _column_mem(s, index)
	if !ok || m.kind == .Null {
		return nil
	}
	if m.kind == .Blob || m.kind == .Text {
		return m.bytes
	}
	text, _ := mem_text_buffer(m, s.scratch_text[:])
	return transmute([]u8)text
}

// rows_destroy frees all rows returned by query_all.
rows_destroy :: proc(rows: []Row_Owned, allocator := context.allocator) {
	for row in rows {
		for m in row.values {
			if (m.kind == .Text || m.kind == .Blob) && raw_data(m.bytes) != nil {
				delete(m.bytes, allocator)
			}
		}
		if row.values != nil {
			delete(row.values, allocator)
		}
	}
	if rows != nil {
		delete(rows, allocator)
	}
}
