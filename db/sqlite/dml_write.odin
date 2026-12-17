// Execution of INSERT, UPDATE and DELETE over writable table B-trees.
package sqlite

import "base:runtime"

@(private, require_results)
capture_selected_row :: proc(s: ^Prepared_Stmt, allocator: runtime.Allocator) -> ([]Mem, Error) {
	count := len(s.vm.output)
	row, aerr := make([]Mem, count, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< count {
		m := s.vm.output[i]
		if (m.kind == .Text || m.kind == .Blob) && len(m.bytes) > 0 {
			buf, berr := make([]u8, len(m.bytes), allocator)
			if berr != nil {
				free_captured_row(row, allocator)
				return nil, .Out_Of_Memory
			}
			copy(buf, m.bytes)
			m.bytes = buf
		} else if m.kind == .Text || m.kind == .Blob {
			m.bytes = nil
		}
		row[i] = m
	}
	return row, .None
}

@(private)
free_captured_row :: proc(row: []Mem, allocator: runtime.Allocator) {
	for m in row {
		if (m.kind == .Text || m.kind == .Blob) && raw_data(m.bytes) != nil {
			delete(m.bytes, allocator)
		}
	}
	if raw_data(row) != nil {
		delete(row, allocator)
	}
}

@(private)
free_selected_rows :: proc(rows: ^[dynamic][]Mem, allocator: runtime.Allocator) {
	for i in 0 ..< len(rows^) {
		free_captured_row(rows^[i], allocator)
	}
	delete(rows^)
	rows^ = {}
}

@(private, require_results)
run_select_all :: proc(
	s: ^Prepared_Stmt,
	allocator: runtime.Allocator,
) -> ([dynamic][]Mem, Error) {
	rows: [dynamic][]Mem
	vm := &s.vm
	if !vm.started {
		vm.pc = 0
		vm.started = true
		vm.done = false
		vm.failed = false
		vm.yielded = false
		vm.fail_err = .None
	}
	ok := false
	defer if !ok {
		free_selected_rows(&rows, allocator)
	}
	for {
		res, err := vm_execute_step(s)
		if err != .None {
			return rows, err
		}
		if res == .Done {
			break
		}
		row, cerr := capture_selected_row(s, allocator)
		if cerr != .None {
			return rows, cerr
		}
		if _, aerr := append(&rows, row); aerr != nil {
			free_captured_row(row, allocator)
			return rows, .Out_Of_Memory
		}
		if vm.scratch.ready {
			arena_free_all(&vm.scratch)
		}
	}
	ok = true
	return rows, .None
}

@(private, require_results)
apply_column_affinity :: proc(
	vm: ^VDBE,
	m: Mem,
	affinity: Affinity,
) -> (Mem, Error) {
	adj, err := mem_apply_affinity(vm, m, affinity)
	if err != .None {
		return adj, err
	}
	if affinity == .Real && adj.kind == .Int {
		return Mem{kind = .Real, r = f64(adj.i)}, .None
	}
	return adj, .None
}

@(private, require_results)
value_from_mem :: proc(m: Mem) -> Value {
	switch m.kind {
	case .Null:
		return nil
	case .Int:
		return m.i
	case .Real:
		return m.r
	case .Text:
		return bytes_as_string(m.bytes)
	case .Blob:
		return m.bytes
	}
	return nil
}

@(private, require_results)
find_table_column :: proc(table: ^Table_Def, name: string) -> (int, bool) {
	for i in 0 ..< len(table.columns) {
		if catalog_eq_fold(table.columns[i].name, name) {
			return i, true
		}
	}
	return -1, false
}

@(private, require_results)
rowid_exists :: proc(
	s: ^Prepared_Stmt,
	table: ^Table_Def,
	rowid: i64,
) -> (exists: bool, err: Error) {
	cursor: BTree_Cursor
	if cerr := cursor_init(&cursor, &s.db.reader.pager, table.root_page, s.allocator); cerr != .None {
		return false, cerr
	}
	defer cursor_destroy(&cursor)
	serr := cursor_seek_rowid(&cursor, rowid)
	if serr == .Not_Found {
		return false, .None
	}
	if serr != .None {
		return false, serr
	}
	found, gerr := cursor_rowid(&cursor)
	if gerr != .None {
		return false, gerr
	}
	return found == rowid, .None
}

@(private, require_results)
apply_insert_row :: proc(
	s: ^Prepared_Stmt,
	table: ^Table_Def,
	col_map: []int,
	mems: []Mem,
	conflict: Conflict_Action,
) -> Error {
	db := s.db
	p := &db.reader.pager
	fields, ferr := make([]Value, len(table.columns), s.allocator)
	if ferr != nil {
		return .Out_Of_Memory
	}
	defer delete(fields, s.allocator)
	ipk_idx := int(table.rowid_alias)
	has_explicit_rowid := false
	explicit_rowid: i64 = 0
	for j in 0 ..< len(mems) {
		col_idx := col_map[j]
		if col_idx == ipk_idx {
			if mems[j].kind != .Null {
				has_explicit_rowid = true
				explicit_rowid = mem_to_i64(mems[j])
			}
			fields[col_idx] = nil
			continue
		}
		adj, aerr := apply_column_affinity(&s.vm, mems[j], table.columns[col_idx].affinity)
		if aerr != .None {
			return aerr
		}
		fields[col_idx] = value_from_mem(adj)
	}
	if ipk_idx >= 0 {
		fields[ipk_idx] = nil
	}
	if has_explicit_rowid {
		exists, xerr := rowid_exists(s, table, explicit_rowid)
		if xerr != .None {
			return xerr
		}
		if exists {
			if conflict == .Ignore {
				return .None
			}
			if conflict != .Replace {
				return .Constraint_Violation
			}
			if derr := btree_delete_rowid(
				p, table.root_page, explicit_rowid, s.allocator); derr != .None {
				return derr
			}
		}
	}
	payload, perr := record_encode(fields, s.allocator)
	if perr != .None {
		return perr
	}
	defer delete(payload, s.allocator)
	used_rowid, ierr := btree_insert_cell(
		p, table.root_page, payload, explicit_rowid, has_explicit_rowid, s.allocator)
	if ierr != .None {
		if ierr == .Constraint_Violation && conflict == .Ignore {
			return .None
		}
		return ierr
	}
	db.last_rowid = used_rowid
	db.last_changes += 1
	return .None
}

@(private, require_results)
execute_insert_stmt :: proc(s: ^Prepared_Stmt, ins: Insert_Stmt) -> Error {
	if ins.cte_count > 0 || ins.select_stmt != STMT_NONE ||
		ins.upsert_count > 0 || ins.returning_count > 0 {
		return .Unsupported_Query
	}
	table, ok := catalog_lookup(&s.db.catalog, ins.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	width := len(table.columns)
	if ins.col_count > 0 {
		width = ins.col_count
	}
	if width <= 0 {
		return .Syntax_Error
	}
	col_map, merr := make([]int, width, s.allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	defer delete(col_map, s.allocator)
	if ins.col_count == 0 {
		for i in 0 ..< width {
			col_map[i] = i
		}
	} else {
		for i in 0 ..< ins.col_count {
			name := s.ast.names[ins.col_start + i]
			idx, found := find_table_column(table, name)
			if !found {
				return .No_Such_Column
			}
			col_map[i] = idx
		}
	}
	if ins.default_values {
		empty: [0]Mem
		return apply_insert_row(s, table, col_map[:0], empty[:], ins.conflict)
	}
	rows, rerr := run_select_all(s, s.allocator)
	if rerr != .None {
		return rerr
	}
	defer free_selected_rows(&rows, s.allocator)
	if len(rows) == 0 {
		return .Corrupt_Record
	}
	out := rows[0]
	if len(out) != ins.row_count * width {
		return .Invalid_Argument
	}
	for ri in 0 ..< ins.row_count {
		base := ri * width
		if err := apply_insert_row(
			s, table, col_map[:], out[base:base + width], ins.conflict); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
apply_update_row :: proc(
	s: ^Prepared_Stmt,
	table: ^Table_Def,
	upd: Update_Stmt,
	assign_idx: []int,
	r: []Mem,
	cursor: ^BTree_Cursor,
	old_vals: []Value,
	new_fields: []Value,
) -> (changed: bool, err: Error) {
	p := &s.db.reader.pager
	if len(r) != 1 + upd.assign_count {
		return false, .Invalid_Argument
	}
	old_rowid := mem_to_i64(r[0])
	serr := cursor_seek_rowid(cursor, old_rowid)
	if serr == .Not_Found {
		return false, .None
	}
	if serr != .None {
		return false, serr
	}
	got, gerr := cursor_rowid(cursor)
	if gerr != .None {
		return false, gerr
	}
	if got != old_rowid {
		return false, .None
	}
	payload, perr := cursor_payload(cursor)
	if perr != .None {
		return false, perr
	}
	count, prerr := record_parse(payload, old_vals)
	if prerr != .None {
		return false, prerr
	}
	for c in count ..< len(old_vals) {
		old_vals[c] = nil
	}
	copy(new_fields[:], old_vals[:])
	ipk_idx := int(table.rowid_alias)
	new_rowid := old_rowid
	for ai in 0 ..< upd.assign_count {
		col_idx := assign_idx[ai]
		if col_idx == ipk_idx {
			if r[1 + ai].kind != .Null {
				new_rowid = mem_to_i64(r[1 + ai])
			}
			new_fields[col_idx] = nil
			continue
		}
		adj, aerr := apply_column_affinity(
			&s.vm, r[1 + ai], table.columns[col_idx].affinity)
		if aerr != .None {
			return false, aerr
		}
		new_fields[col_idx] = value_from_mem(adj)
	}
	new_payload, eer := record_encode(new_fields[:], s.allocator)
	if eer != .None {
		return false, eer
	}
	if new_rowid == old_rowid {
		uerr := btree_update_rowid(
			p, table.root_page, old_rowid, new_payload, s.allocator)
		delete(new_payload, s.allocator)
		if uerr != .None {
			return false, uerr
		}
		return true, .None
	}
	exists, xerr := rowid_exists(s, table, new_rowid)
	if xerr != .None {
		delete(new_payload, s.allocator)
		return false, xerr
	}
	if exists {
		delete(new_payload, s.allocator)
		return false, .Constraint_Violation
	}
	derr := btree_delete_rowid(p, table.root_page, old_rowid, s.allocator)
	if derr != .None {
		delete(new_payload, s.allocator)
		return false, derr
	}
	_, ierr := btree_insert_cell(
		p, table.root_page, new_payload, new_rowid, true, s.allocator)
	delete(new_payload, s.allocator)
	if ierr != .None {
		return false, ierr
	}
	return true, .None
}

@(private, require_results)
execute_update_stmt :: proc(s: ^Prepared_Stmt, upd: Update_Stmt) -> Error {
	db := s.db
	p := &db.reader.pager
	table, ok := catalog_lookup(&db.catalog, upd.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	assign_idx, aerr := make([]int, upd.assign_count, s.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(assign_idx, s.allocator)
	for i in 0 ..< upd.assign_count {
		asn := s.ast.assignments[upd.assign_start + i]
		idx, found := find_table_column(table, asn.column)
		if !found {
			return .No_Such_Column
		}
		assign_idx[i] = idx
	}
	rows, rerr := run_select_all(s, s.allocator)
	if rerr != .None {
		return rerr
	}
	defer free_selected_rows(&rows, s.allocator)
	old_vals, oerr := make([]Value, len(table.columns), s.allocator)
	if oerr != nil {
		return .Out_Of_Memory
	}
	defer delete(old_vals, s.allocator)
	new_fields, nferr := make([]Value, len(table.columns), s.allocator)
	if nferr != nil {
		return .Out_Of_Memory
	}
	defer delete(new_fields, s.allocator)
	cursor: BTree_Cursor
	if cerr := cursor_init(&cursor, p, table.root_page, s.allocator); cerr != .None {
		return cerr
	}
	defer cursor_destroy(&cursor)
	for r in rows {
		changed, err := apply_update_row(
			s, table, upd, assign_idx, r, &cursor, old_vals, new_fields)
		if err != .None {
			return err
		}
		if changed {
			db.last_changes += 1
		}
	}
	return .None
}

@(private, require_results)
execute_delete_stmt :: proc(s: ^Prepared_Stmt, del: Delete_Stmt) -> Error {
	db := s.db
	p := &db.reader.pager
	table, ok := catalog_lookup(&db.catalog, del.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	rows, rerr := run_select_all(s, s.allocator)
	if rerr != .None {
		return rerr
	}
	defer free_selected_rows(&rows, s.allocator)
	rowids, rwerr := make([dynamic]i64, 0, len(rows), s.allocator)
	if rwerr != nil {
		return .Out_Of_Memory
	}
	defer delete(rowids)
	for r in rows {
		if len(r) < 1 {
			return .Invalid_Argument
		}
		if _, aerr := append(&rowids, mem_to_i64(r[0])); aerr != nil {
			return .Out_Of_Memory
		}
	}
	for rid in rowids {
		derr := btree_delete_rowid(p, table.root_page, rid, s.allocator)
		if derr == .Not_Found {
			continue
		}
		if derr != .None {
			return derr
		}
		db.last_changes += 1
	}
	return .None
}

@(private, require_results)
execute_dml_statement :: proc(s: ^Prepared_Stmt, stmt: ^Stmt) -> Error {
	switch value in stmt.data {
	case Insert_Stmt:
		return execute_insert_stmt(s, value)
	case Update_Stmt:
		return execute_update_stmt(s, value)
	case Delete_Stmt:
		return execute_delete_stmt(s, value)
	case Select_Stmt, Create_Table_Stmt, Create_Index_Stmt, Create_View_Stmt,
		Drop_Stmt, Begin_Stmt, Commit_Stmt, Rollback_Stmt, Savepoint_Stmt,
		Release_Stmt, Pragma_Stmt, Explain_Stmt:
		return .Unsupported_Query
	}
	return .Unsupported_Query
}
