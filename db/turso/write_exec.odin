// DDL and DML execution over the writable B-tree and catalog.
package turso

import "base:runtime"

@(private = "package", require_results)
_sql_is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'
}

@(private = "package", require_results)
statement_sql_for_schema :: proc(sql: string) -> string {
	start := 0
	end := len(sql)
	for start < end && _sql_is_space(sql[start]) { start += 1 }
	for end > start {
		c := sql[end - 1]
		if _sql_is_space(c) || c == ';' {
			end -= 1
		} else {
			break
		}
	}
	return sql[start:end]
}

@(private = "package", require_results)
refresh_catalog :: proc(c: ^Conn) -> Error {
	catalog_destroy(&c.catalog)
	if cerr := catalog_init(&c.catalog, c.allocator); cerr != .None {
		return cerr
	}
	return catalog_load(&c.catalog, c)
}

@(private = "package", require_results)
_find_schema_rowid :: proc(
	c: ^Conn,
	kind_name, object_name: string,
	allocator: runtime.Allocator,
) -> (rowid: i64, root_page: u32, found: bool, err: Error) {
	cursor: BTree_Cursor
	if cerr := table_cursor(c, &cursor, 1); cerr != .None {
		return 0, 0, false, cerr
	}
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	cols: [5]Value
	step := cursor_first(&cursor)
	for step == .None {
		psize, perr := cursor_payload_size(&cursor)
		if perr != .None { return 0, 0, false, perr }
		if psize > u64(max(int)) { return 0, 0, false, .Corrupt_Record }
		if int(psize) > len(scratch) {
			if rerr := resize(&scratch, int(psize)); rerr != nil {
				return 0, 0, false, .Out_Of_Memory
			}
		}
		payload, plerr := cursor_payload(&cursor, scratch[:])
		if plerr != .None { return 0, 0, false, plerr }
		count, rerr := record_parse(payload, cols[:])
		if rerr != .None || count < 5 { return 0, 0, false, .Corrupt_Record }
		kind_str, k_ok := cols[0].(string)
		name_str, n_ok := cols[1].(string)
		if k_ok && n_ok && catalog_eq_fold(kind_str, kind_name) &&
			catalog_eq_fold(name_str, object_name) {
			rid, gerr := cursor_rowid(&cursor)
			if gerr != .None { return 0, 0, false, gerr }
			rp: u32 = 0
			if rv, iok := cols[3].(i64); iok && rv > 0 {
				rp = u32(rv)
			}
			return rid, rp, true, .None
		}
		step = cursor_next(&cursor)
	}
	if step != .Not_Found && step != .None {
		return 0, 0, false, step
	}
	return 0, 0, false, .None
}

@(private = "package", require_results)
_validate_new_columns :: proc(ast: ^AST, ct: Create_Table_Stmt) -> Error {
	if ct.column_count <= 0 {
		return .Syntax_Error
	}
	for i in 0 ..< ct.column_count {
		col := ast.columns[ct.column_start + i]
		if len(col.name) == 0 {
			return .Syntax_Error
		}
		for j in 0 ..< i {
			other := ast.columns[ct.column_start + j]
			if catalog_eq_fold(col.name, other.name) {
				return .Invalid_Argument
			}
		}
	}
	return .None
}

@(private = "package", require_results)
execute_create_table :: proc(stmt: ^Stmt, ct: Create_Table_Stmt) -> Error {
	if ct.temporary || ct.as_select != STMT_NONE || ct.without_rowid {
		return .Unsupported_Query
	}
	c := stmt.c
	p := &c.pager
	if _, exists := catalog_lookup(&c.catalog, ct.name); exists {
		if ct.if_not_exists {
			return .None
		}
		return .Invalid_Argument
	}
	if verr := _validate_new_columns(&stmt.ast, ct); verr != .None {
		return verr
	}
	root_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		return aerr
	}
	if terr := btree_create_table_root(p, root_pg); terr != .None {
		return terr
	}
	sql_text := statement_sql_for_schema(stmt.sql)
	fields := [5]Value{"table", ct.name, ct.name, i64(root_pg), sql_text}
	payload, perr := record_encode(fields[:], stmt.allocator)
	if perr != .None { return perr }
	defer delete(payload, stmt.allocator)
	if _, ierr := btree_insert_cell(p, 1, payload, 0, false, stmt.allocator); ierr != .None {
		return ierr
	}
	h := p.header
	h.schema_cookie += 1
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		return herr
	}
	return refresh_catalog(c)
}

@(private = "package", require_results)
execute_drop_table :: proc(stmt: ^Stmt, drop: Drop_Stmt) -> Error {
	if drop.kind != .Table {
		return .Unsupported_Query
	}
	c := stmt.c
	p := &c.pager
	if len(drop.name) == 0 {
		return .Syntax_Error
	}
	if catalog_eq_fold(drop.name, "sqlite_schema") ||
		catalog_eq_fold(drop.name, "sqlite_master") {
		return .Unsupported_Query
	}
	table, exists := catalog_lookup(&c.catalog, drop.name)
	if !exists {
		if drop.if_exists { return .None }
		return .No_Such_Table
	}
	schema_rid, schema_root, found, ferr := _find_schema_rowid(
		c, "table", table.name, stmt.allocator)
	if ferr != .None { return ferr }
	if !found {
		if drop.if_exists { return .None }
		return .No_Such_Table
	}
	if derr := btree_delete_rowid(p, 1, schema_rid, stmt.allocator); derr != .None {
		return derr
	}
	tree_root := table.root_page
	if tree_root == 0 {
		tree_root = schema_root
	}
	if tree_root > 1 {
		if ferr2 := btree_free_tree(p, tree_root, false, stmt.allocator); ferr2 != .None {
			return ferr2
		}
	}
	h := p.header
	h.schema_cookie += 1
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		return herr
	}
	return refresh_catalog(c)
}

@(private = "package", require_results)
_find_table_column :: proc(table: ^Table_Def, name: string) -> (int, bool) {
	for i in 0 ..< len(table.columns) {
		if catalog_eq_fold(table.columns[i].name, name) {
			return i, true
		}
	}
	return -1, false
}

@(private = "package", require_results)
_rowid_exists :: proc(c: ^Conn, table: ^Table_Def, rowid: i64) -> (bool, Error) {
	cursor: BTree_Cursor
	if cerr := table_cursor(c, &cursor, table.root_page); cerr != .None {
		return false, cerr
	}
	serr := cursor_seek_rowid(&cursor, rowid)
	if serr == .Not_Found { return false, .None }
	if serr != .None { return false, serr }
	got, gerr := cursor_rowid(&cursor)
	if gerr != .None { return false, gerr }
	return got == rowid, .None
}

@(private = "package", require_results)
_lookup_insert_table :: proc(
	stmt: ^Stmt,
	ins: Insert_Stmt,
	scratch: []int,
) -> (^Table_Def, []int, bool, Error) {
	table, ok := catalog_lookup(&stmt.c.catalog, ins.table)
	if !ok {
		return nil, nil, false, .No_Such_Table
	}
	if table.without_rowid {
		return nil, nil, false, .Unsupported_Query
	}
	width := len(table.columns)
	col_map: []int
	owned := false
	if ins.col_count > 0 {
		width = ins.col_count
	}
	if width <= 0 {
		return nil, nil, false, .Syntax_Error
	}
	if width <= len(scratch) {
		col_map = scratch[:width]
	} else {
		fresh, cm_err := make([]int, width, stmt.allocator)
		if cm_err != nil {
			return nil, nil, false, .Out_Of_Memory
		}
		col_map = fresh
		owned = true
	}
	if ins.col_count == 0 {
		for i in 0 ..< width { col_map[i] = i }
	} else {
		for i in 0 ..< ins.col_count {
			name := stmt.ast.names[ins.col_start + i]
			idx, found := _find_table_column(table, name)
			if !found {
				if owned {
					delete(col_map, stmt.allocator)
				}
				return nil, nil, false, .No_Such_Column
			}
			col_map[i] = idx
		}
	}
	return table, col_map, owned, .None
}

@(private = "package", require_results)
_apply_insert_row :: proc(
	stmt: ^Stmt,
	table: ^Table_Def,
	col_map: []int,
	mems: []Mem,
	conflict: Conflict_Action,
) -> Error {
	c := stmt.c
	p := &c.pager
	fields_buf: [32]Value
	fields_heap := false
	fields: []Value
	if len(table.columns) <= len(fields_buf) {
		fields = fields_buf[:len(table.columns)]
	} else {
		fresh, ferr := make([]Value, len(table.columns), stmt.allocator)
		if ferr != nil { return .Out_Of_Memory }
		fields = fresh
		fields_heap = true
	}
	defer if fields_heap {
		delete(fields, stmt.allocator)
	}
	ipk_idx := int(table.rowid_alias)
	has_explicit := false
	explicit_rowid: i64 = 0
	for j in 0 ..< len(mems) {
		col_idx := col_map[j]
		if col_idx == ipk_idx {
			if mems[j].kind != .Null {
				has_explicit = true
				explicit_rowid = mem_to_i64(mems[j])
			}
			fields[col_idx] = nil
			continue
		}
		adj := mem_apply_affinity(mems[j], table.columns[col_idx].affinity)
		fields[col_idx] = value_from_mem(adj)
	}
	if ipk_idx >= 0 {
		fields[ipk_idx] = nil
	}
	if has_explicit {
		exists, xerr := _rowid_exists(c, table, explicit_rowid)
		if xerr != .None { return xerr }
		if exists {
			if conflict == .Ignore { return .None }
			if conflict != .Replace { return .Invalid_Argument }
			if derr := btree_delete_rowid(p, table.root_page, explicit_rowid, stmt.allocator); derr != .None {
				return derr
			}
		}
	}
	payload, perr := record_encode(fields, stmt.allocator)
	if perr != .None { return perr }
	defer delete(payload, stmt.allocator)
	used_rowid, ierr := btree_insert_cell(
		p, table.root_page, payload, explicit_rowid, has_explicit, stmt.allocator)
	if ierr != .None {
		if ierr == .Invalid_Argument && conflict == .Ignore { return .None }
		return ierr
	}
	c.last_rowid = used_rowid
	c.last_changes += 1
	return .None
}

@(private = "package", require_results)
execute_insert :: proc(stmt: ^Stmt, ins: Insert_Stmt) -> Error {
	if ins.cte_count > 0 || ins.select_stmt != STMT_NONE ||
		ins.upsert_count > 0 || ins.returning_count > 0 {
		return .Unsupported_Query
	}
	col_map_buf: [32]int
	table, col_map, col_map_heap, terr := _lookup_insert_table(stmt, ins, col_map_buf[:])
	if terr != .None { return terr }
	defer if col_map_heap {
		delete(col_map, stmt.allocator)
	}
	if ins.default_values {
		empty: [0]Mem
		return _apply_insert_row(stmt, table, col_map[:0], empty[:], ins.conflict)
	}
	if !ins.has_values || ins.row_start < 0 || ins.row_start + ins.row_count > len(stmt.ast.rows) {
		return .Syntax_Error
	}
	ctx := Eval_Ctx{stmt = stmt, allocator = stmt.allocator}
	for ri in 0 ..< ins.row_count {
		rv := stmt.ast.rows[ins.row_start + ri]
		if rv.start < 0 || rv.start + rv.count > len(stmt.ast.expr_lists) {
			return .Syntax_Error
		}
		if rv.count != len(col_map) {
			return .Type_Mismatch
		}
		ids := ast_expr_ids(&stmt.ast, rv.start, rv.count)
		mems_buf: [32]Mem
		mems: []Mem
		mems_heap := false
		if rv.count <= len(mems_buf) {
			mems = mems_buf[:rv.count]
		} else {
			fresh, merr := make([]Mem, rv.count, stmt.allocator)
			if merr != nil { return .Out_Of_Memory }
			mems = fresh
			mems_heap = true
		}
		for j in 0 ..< rv.count {
			m, merr := eval_expr(&ctx, ids[j])
			if merr != .None {
				if mems_heap { delete(mems, stmt.allocator) }
				return merr
			}
			mems[j] = m
		}
		aerr := _apply_insert_row(stmt, table, col_map, mems, ins.conflict)
		if mems_heap { delete(mems, stmt.allocator) }
		if aerr != .None {
			return aerr
		}
	}
	return .None
}
