// DB wrapper, prepared statement API, bindings and high-tier query_all.
package sqlite

import "base:runtime"
import "core:strings"

// DB wraps a Reader, its loaded schema Catalog and write-transaction state.
DB :: struct {
	reader:       Reader,
	catalog:      Catalog,
	allocator:    runtime.Allocator,
	writable:       bool,
	explicit_txn:   bool,
	txn_from_begin: bool,
	last_rowid:     i64,
	last_changes: i64,
}

// db_open_memory opens a database backed by caller-owned bytes.
@(require_results)
db_open_memory :: proc(
	db: ^DB,
	data: []u8,
	max_cached_pages := MEMORY_DEFAULT_CACHE_PAGES,
	allocator := context.allocator,
) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	db^ = {}
	if err := reader_open_memory(&db.reader, data, max_cached_pages, allocator); err != .None {
		db^ = {}
		return err
	}
	db.allocator = allocator
	if cerr := catalog_init(&db.catalog, allocator); cerr != .None {
		_ = reader_close(&db.reader)
		db^ = {}
		return cerr
	}
	if lerr := catalog_load(&db.catalog, &db.reader); lerr != .None {
		catalog_destroy(&db.catalog)
		_ = reader_close(&db.reader)
		db^ = {}
		return lerr
	}
	return .None
}

// db_open_file opens a database file and loads its schema catalog.
@(require_results)
db_open_file :: proc(
	db: ^DB,
	path: string,
	max_cached_pages := DEFAULT_CACHE_PAGES,
	allocator := context.allocator,
) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	db^ = {}
	if err := reader_open_file(&db.reader, path, max_cached_pages, allocator); err != .None {
		db^ = {}
		return err
	}
	db.allocator = allocator
	if cerr := catalog_init(&db.catalog, allocator); cerr != .None {
		_ = reader_close(&db.reader)
		db^ = {}
		return cerr
	}
	if lerr := catalog_load(&db.catalog, &db.reader); lerr != .None {
		catalog_destroy(&db.catalog)
		_ = reader_close(&db.reader)
		db^ = {}
		return lerr
	}
	return .None
}

// db_close releases the catalog, pager cache and any open file handle.
@(require_results)
db_close :: proc(db: ^DB) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	catalog_destroy(&db.catalog)
	cerr := reader_close(&db.reader)
	db^ = {}
	return cerr
}

// Prepared_Stmt is one prepared SELECT or write statement.
Prepared_Stmt :: struct {
	db:            ^DB,
	allocator:     runtime.Allocator,
	write_alloc:   runtime.Allocator,
	sql:           string,
	ast:           AST,
	program:       Program,
	vm:            VDBE,
	write_scratch: Arena_State,
	write_stmt_id: Stmt_Id,
	is_write:      bool,
}

@(private, require_results)
stmt_temp_alloc :: proc(s: ^Prepared_Stmt) -> runtime.Allocator {
	if s.write_alloc.procedure != nil {
		return s.write_alloc
	}
	return s.allocator
}

@(private)
stmt_free_sql :: proc(s: ^Prepared_Stmt) {
	if len(s.sql) > 0 && raw_data(s.sql) != nil {
		delete(s.sql, s.allocator)
	}
	s.sql = ""
}

@(private)
vm_release_bindings :: proc(s: ^Prepared_Stmt) {
	vm := &s.vm
	for i in 0 ..< len(vm.binding_owned) {
		if i >= len(vm.bindings) {
			break
		}
		if i < len(vm.binding_bufs) && raw_data(vm.binding_bufs[i]) != nil {
			delete(vm.binding_bufs[i], s.allocator)
			vm.binding_bufs[i] = nil
		}
		vm.binding_owned[i] = false
		vm.bindings[i] = Mem{}
	}
}

@(private)
vm_destroy :: proc(s: ^Prepared_Stmt) {
	vm := &s.vm
	allocator := s.allocator
	for i in 0 ..< len(vm.cursors) {
		cs := &vm.cursors[i]
		if cs.open {
			cursor_destroy(&cs.cursor)
			cs.open = false
		}
		if raw_data(cs.values) != nil {
			delete(cs.values)
		}
		if raw_data(cs.mems) != nil {
			delete(cs.mems)
		}
	}
	arena_destroy_state(&vm.scratch)
	arena_destroy_state(&vm.exec)
	if raw_data(vm.regs) != nil { delete(vm.regs, allocator) }
	if raw_data(vm.output) != nil { delete(vm.output, allocator) }
	if raw_data(vm.cursors) != nil { delete(vm.cursors, allocator) }
	if raw_data(vm.sorters) != nil { delete(vm.sorters, allocator) }
	if raw_data(vm.aggs) != nil { delete(vm.aggs, allocator) }
	if raw_data(vm.bindings) != nil { delete(vm.bindings, allocator) }
	if raw_data(vm.binding_bufs) != nil { delete(vm.binding_bufs, allocator) }
	if raw_data(vm.binding_owned) != nil { delete(vm.binding_owned, allocator) }
	vm^ = {}
}

@(private, require_results)
vm_allocate :: proc(s: ^Prepared_Stmt) -> Error {
	prog := &s.program
	vm := &s.vm
	vm^ = {}
	vm.pager = &s.db.reader.pager
	vm.allocator = s.allocator
	param_count := len(prog.param_names) - 1
	if param_count < 0 {
		param_count = 0
	}
	reg_count := prog.max_regs
	if reg_count < 0 {
		reg_count = 0
	}
	regs, e1 := make([]Mem, reg_count, s.allocator)
	output, e2 := make([]Mem, prog.result_count, s.allocator)
	cursors, e3 := make([]Cursor_State, prog.cursor_count, s.allocator)
	sorters, e4 := make([]Sorter, prog.sorter_count, s.allocator)
	aggs, e5 := make([]Agg_State, prog.agg_count, s.allocator)
	bindings, e6 := make([]Mem, param_count, s.allocator)
	owned, e7 := make([]bool, param_count, s.allocator)
	bufs, e8 := make([][]u8, param_count, s.allocator)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil || e5 != nil ||
		e6 != nil || e7 != nil || e8 != nil {
		if e1 == nil { delete(regs, s.allocator) }
		if e2 == nil { delete(output, s.allocator) }
		if e3 == nil { delete(cursors, s.allocator) }
		if e4 == nil { delete(sorters, s.allocator) }
		if e5 == nil { delete(aggs, s.allocator) }
		if e6 == nil { delete(bindings, s.allocator) }
		if e7 == nil { delete(owned, s.allocator) }
		if e8 == nil { delete(bufs, s.allocator) }
		vm^ = {}
		return .Out_Of_Memory
	}
	vm.regs = regs
	vm.output = output
	vm.cursors = cursors
	vm.sorters = sorters
	vm.aggs = aggs
	vm.bindings = bindings
	vm.binding_bufs = bufs
	vm.binding_owned = owned
	return .None
}

// prepare compiles a single SELECT statement into a reusable Prepared_Stmt.
@(require_results)
prepare :: proc(db: ^DB, sql: string, allocator := context.allocator) -> (s: Prepared_Stmt, err: Error) {
	if db == nil {
		return s, .Invalid_Argument
	}
	s.allocator = allocator
	s.db = db
	if len(sql) == 0 {
		return s, .Syntax_Error
	}
	cloned, cerr := strings.clone(sql, allocator)
	if cerr != nil {
		s.allocator = {}
		s.db = nil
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
	if len(stmts) == 0 {
		stmt_finalize(&s)
		return s, .Syntax_Error
	}
	stmt := ast_stmt(&s.ast, stmts[0])
	if stmt == nil {
		stmt_finalize(&s)
		return s, .Syntax_Error
	}
	if stmt.kind != .Select {
		if !db.writable {
			stmt_finalize(&s)
			return s, .Read_Only
		}
		if !write_kind_supported(stmt.kind) {
			stmt_finalize(&s)
			return s, .Unsupported_Query
		}
		if perr_init := program_init(&s.program, allocator); perr_init != .None {
			stmt_finalize(&s)
			return s, perr_init
		}
		s.is_write = true
		s.write_stmt_id = stmts[0]
		if wprep := compile_write_prepare(&s, db, stmts[0]); wprep != .None {
			stmt_finalize(&s)
			return s, wprep
		}
		if verr := vm_allocate(&s); verr != .None {
			stmt_finalize(&s)
			return s, verr
		}
		return s, .None
	}
	sel_val: Select_Stmt
	#partial switch value in stmt.data {
	case Select_Stmt:
		sel_val = value
	case:
		stmt_finalize(&s)
		return s, .Syntax_Error
	}
	if perr_init := program_init(&s.program, allocator); perr_init != .None {
		stmt_finalize(&s)
		return s, perr_init
	}
	if cerr2 := compile_select(&s.program, &s.ast, db, &sel_val); cerr2 != .None {
		stmt_finalize(&s)
		return s, cerr2
	}
	if verr := vm_allocate(&s); verr != .None {
		stmt_finalize(&s)
		return s, verr
	}
	return s, .None
}

// stmt_finalize frees the statement and every owned buffer.
stmt_finalize :: proc(s: ^Prepared_Stmt) {
	if s == nil {
		return
	}
	if s.allocator.procedure != nil {
		vm_release_bindings(s)
		vm_destroy(s)
		arena_destroy_state(&s.write_scratch)
		program_destroy(&s.program)
		ast_destroy(&s.ast)
		stmt_free_sql(s)
	}
	s^ = {}
}

// stmt_reset resets execution state, keeps compiled bytecode and bindings.
stmt_reset :: proc(s: ^Prepared_Stmt) {
	if s == nil || s.allocator.procedure == nil {
		return
	}
	vm := &s.vm
	for i in 0 ..< len(vm.cursors) {
		cs := &vm.cursors[i]
		if cs.open {
			cursor_destroy(&cs.cursor)
			cs.open = false
		}
		cs.decoded = false
	}
	for i in 0 ..< len(vm.regs) {
		vm.regs[i] = Mem{}
	}
	for i in 0 ..< len(vm.output) {
		vm.output[i] = Mem{}
	}
	for i in 0 ..< len(vm.sorters) {
		vm.sorters[i] = Sorter{}
	}
	for i in 0 ..< len(vm.aggs) {
		vm.aggs[i] = Agg_State{}
	}
	arena_free_all(&vm.scratch)
	arena_free_all(&vm.exec)
	vm.pc = 0
	vm.started = false
	vm.done = false
	vm.failed = false
	vm.yielded = false
	vm.fail_err = .None
}

// stmt_clear_bindings resets every bound parameter to NULL.
stmt_clear_bindings :: proc(s: ^Prepared_Stmt) {
	if s == nil || s.allocator.procedure == nil {
		return
	}
	vm_release_bindings(s)
}

@(private, require_results)
bind_slot :: proc(s: ^Prepared_Stmt, index: int) -> (slot: int, err: Error) {
	if s == nil || s.allocator.procedure == nil {
		return 0, .Invalid_Argument
	}
	if index < 1 || index > len(s.vm.bindings) {
		return 0, .Parameter_Out_Of_Range
	}
	return index - 1, .None
}

@(private)
binding_release_slot :: proc(s: ^Prepared_Stmt, slot: int) {
	vm := &s.vm
	if slot < 0 || slot >= len(vm.bindings) {
		return
	}
	if slot < len(vm.binding_owned) {
		vm.binding_owned[slot] = false
	}
	vm.bindings[slot] = Mem{}
}

// bind_null binds SQL NULL to the 1-based parameter index.
@(require_results)
bind_null :: proc(s: ^Prepared_Stmt, index: int) -> Error {
	slot, err := bind_slot(s, index)
	if err != .None {
		return err
	}
	binding_release_slot(s, slot)
	return .None
}

// bind_i64 binds an integer parameter.
@(require_results)
bind_i64 :: proc(s: ^Prepared_Stmt, index: int, value: i64) -> Error {
	slot, err := bind_slot(s, index)
	if err != .None {
		return err
	}
	binding_release_slot(s, slot)
	s.vm.bindings[slot] = Mem{kind = .Int, i = value}
	return .None
}

// bind_f64 binds a real parameter.
@(require_results)
bind_f64 :: proc(s: ^Prepared_Stmt, index: int, value: f64) -> Error {
	slot, err := bind_slot(s, index)
	if err != .None {
		return err
	}
	binding_release_slot(s, slot)
	s.vm.bindings[slot] = Mem{kind = .Real, r = value}
	return .None
}

@(private, require_results)
bind_bytes_kind :: proc(s: ^Prepared_Stmt, index: int, value: []u8, kind: Mem_Kind) -> Error {
	slot, err := bind_slot(s, index)
	if err != .None {
		return err
	}
	vm := &s.vm
	if len(value) == 0 {
		binding_release_slot(s, slot)
		return .None
	}
	buf := vm.binding_bufs[slot]
	if len(buf) < len(value) {
		grown, aerr := make([]u8, len(value), s.allocator)
		if aerr != nil {
			return .Out_Of_Memory
		}
		if raw_data(buf) != nil {
			delete(buf, s.allocator)
		}
		buf = grown
		vm.binding_bufs[slot] = buf
	}
	copy(buf[:len(value)], value)
	binding_release_slot(s, slot)
	vm.bindings[slot] = Mem{kind = kind, bytes = buf[:len(value)]}
	vm.binding_owned[slot] = true
	return .None
}

// bind_text copies value into statement storage and binds a text parameter.
@(require_results)
bind_text :: proc(s: ^Prepared_Stmt, index: int, value: string) -> Error {
	return bind_bytes_kind(s, index, string_as_bytes(value), .Text)
}

// bind_blob copies value into statement storage and binds a blob parameter.
@(require_results)
bind_blob :: proc(s: ^Prepared_Stmt, index: int, value: []u8) -> Error {
	return bind_bytes_kind(s, index, value, .Blob)
}

// bind_parameter_index returns the 1-based slot for a named/explicit parameter.
@(require_results)
bind_parameter_index :: proc(s: ^Prepared_Stmt, name: string) -> int {
	if s == nil || len(name) == 0 || s.allocator.procedure == nil {
		return 0
	}
	names := s.program.param_names
	for i in 1 ..< len(names) {
		if names[i] == name {
			return i
		}
	}
	if name[0] == '?' && len(name) > 1 {
		n := 0
		valid := true
		for i in 1 ..< len(name) {
			c := name[i]
			if c < '0' || c > '9' {
				valid = false
				break
			}
			n = n * 10 + int(c - '0')
		}
		if valid && n >= 1 && n < len(names) {
			return n
		}
	}
	if name[0] != '?' && name[0] != ':' && name[0] != '@' && name[0] != '$' {
		for i in 1 ..< len(names) {
			stored := names[i]
			if len(stored) > 1 && stored[1:] == name {
				return i
			}
		}
	}
	return 0
}

// step executes bytecode until the next result row or completion.
@(require_results)
step :: proc(s: ^Prepared_Stmt) -> (Step_Result, Error) {
	if s == nil || s.db == nil || s.allocator.procedure == nil {
		return .Done, .Invalid_Argument
	}
	if s.is_write {
		return stmt_write_step(s)
	}
	vm := &s.vm
	if vm.done {
		if vm.failed {
			return .Done, vm.fail_err
		}
		return .Done, .None
	}
	if vm.scratch.ready {
		arena_free_all(&vm.scratch)
	}
	if !vm.started {
		vm.pc = 0
		vm.started = true
		vm.done = false
		vm.failed = false
		vm.yielded = false
	}
	return vm_execute_step(s)
}

// column_count returns the number of result columns.
@(require_results)
column_count :: proc(s: ^Prepared_Stmt) -> int {
	if s == nil || s.allocator.procedure == nil {
		return 0
	}
	return len(s.vm.output)
}

// column_name returns a borrowed result column name.
@(require_results)
column_name :: proc(s: ^Prepared_Stmt, index: int) -> string {
	if s == nil || s.allocator.procedure == nil || index < 0 ||
		index >= len(s.program.result_names) {
		return ""
	}
	return s.program.result_names[index]
}

@(private, require_results)
column_mem :: proc(s: ^Prepared_Stmt, index: int) -> (Mem, bool) {
	if s == nil || s.allocator.procedure == nil || index < 0 || index >= len(s.vm.output) {
		return Mem{}, false
	}
	return s.vm.output[index], true
}

// column_type returns the storage class of a result column.
@(require_results)
column_type :: proc(s: ^Prepared_Stmt, index: int) -> Column_Type {
	m, ok := column_mem(s, index)
	if !ok {
		return .Null
	}
	#partial switch m.kind {
	case .Null:
		return .Null
	case .Int:
		return .Integer
	case .Real:
		return .Real
	case .Text:
		return .Text
	case .Blob:
		return .Blob
	}
	return .Null
}

// column_is_null reports whether a result column is SQL NULL.
@(require_results)
column_is_null :: proc(s: ^Prepared_Stmt, index: int) -> bool {
	m, ok := column_mem(s, index)
	if !ok {
		return true
	}
	return m.kind == .Null
}

// column_i64 reads a result column with SQLite integer coercion.
@(require_results)
column_i64 :: proc(s: ^Prepared_Stmt, index: int) -> i64 {
	m, ok := column_mem(s, index)
	if !ok {
		return 0
	}
	return mem_to_i64(m)
}

// column_f64 reads a result column with SQLite real coercion.
@(require_results)
column_f64 :: proc(s: ^Prepared_Stmt, index: int) -> f64 {
	m, ok := column_mem(s, index)
	if !ok {
		return 0
	}
	return mem_to_f64(m)
}

// column_text returns a borrowed text view valid until the next step or reset.
@(require_results)
column_text :: proc(s: ^Prepared_Stmt, index: int) -> string {
	m, ok := column_mem(s, index)
	if !ok || m.kind == .Null {
		return ""
	}
	if m.kind == .Text || m.kind == .Blob {
		return bytes_as_string(m.bytes)
	}
	return mem_to_text_string(&s.vm, m)
}

// column_blob returns borrowed bytes valid until the next step or reset.
@(require_results)
column_blob :: proc(s: ^Prepared_Stmt, index: int) -> []u8 {
	m, ok := column_mem(s, index)
	if !ok || m.kind == .Null {
		return nil
	}
	if m.kind == .Blob || m.kind == .Text {
		return m.bytes
	}
	b, err := mem_to_text_bytes(&s.vm, m)
	if err != .None {
		return nil
	}
	return b
}

// column_value returns a borrowed copy of the column register.
@(require_results)
column_value :: proc(s: ^Prepared_Stmt, index: int) -> Mem {
	m, ok := column_mem(s, index)
	if !ok {
		return Mem{}
	}
	return m
}

// Row_Owned is one owned high-tier query result row.
Row_Owned :: struct {
	values: []Mem,
}

@(private, require_results)
row_owned_capture :: proc(st: ^Prepared_Stmt, allocator: runtime.Allocator) -> (row: Row_Owned, err: Error) {
	count := column_count(st)
	if count < 0 {
		return row, .Invalid_Argument
	}
	vals, aerr := make([]Mem, count, allocator)
	if aerr != nil {
		return row, .Out_Of_Memory
	}
	row.values = vals
	for i in 0 ..< count {
		m := column_value(st, i)
		if m.kind == .Text || m.kind == .Blob {
			if len(m.bytes) > 0 {
				data, berr := make([]u8, len(m.bytes), allocator)
				if berr != nil {
					row_owned_destroy(&row, allocator)
					return Row_Owned{}, .Out_Of_Memory
				}
				copy(data, m.bytes)
				m.bytes = data
			} else {
				m.bytes = nil
			}
		}
		row.values[i] = m
	}
	return row, .None
}

@(private)
row_owned_destroy :: proc(row: ^Row_Owned, allocator: runtime.Allocator) {
	if row == nil {
		return
	}
	for &m in row.values {
		if (m.kind == .Text || m.kind == .Blob) && raw_data(m.bytes) != nil {
			delete(m.bytes, allocator)
		}
	}
	if raw_data(row.values) != nil {
		delete(row.values, allocator)
	}
	row^ = {}
}

// query_all runs a SELECT and returns every row with owned values.
@(require_results)
query_all :: proc(
	db: ^DB,
	sql: string,
	allocator := context.allocator,
) -> (rows: []Row_Owned, err: Error) {
	st, perr := prepare(db, sql, allocator)
	if perr != .None {
		return nil, perr
	}
	defer stmt_finalize(&st)
	dyn, derr := make([dynamic]Row_Owned, 0, 4, allocator)
	if derr != nil {
		return nil, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		for i in 0 ..< len(dyn) {
			row_owned_destroy(&dyn[i], allocator)
		}
		delete(dyn)
	}
	for {
		res, serr := step(&st)
		if serr != .None {
			return nil, serr
		}
		if res == .Done {
			break
		}
		row, rerr := row_owned_capture(&st, allocator)
		if rerr != .None {
			return nil, rerr
		}
		if _, aerr := append(&dyn, row); aerr != nil {
			row_owned_destroy(&row, allocator)
			return nil, .Out_Of_Memory
		}
	}
	out, oerr := make([]Row_Owned, len(dyn), allocator)
	if oerr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< len(dyn) {
		out[i] = dyn[i]
	}
	delete(dyn)
	ok = true
	return out, .None
}

// rows_destroy frees all rows returned by query_all.
rows_destroy :: proc(rows: []Row_Owned, allocator := context.allocator) {
	for i in 0 ..< len(rows) {
		row_owned_destroy(&rows[i], allocator)
	}
	if raw_data(rows) != nil {
		delete(rows, allocator)
	}
}
