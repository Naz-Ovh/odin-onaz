// DDL execution for CREATE TABLE and DROP TABLE over writable B-trees.
package sqlite

@(private, require_results)
sql_is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'
}

@(private, require_results)
statement_sql_for_schema :: proc(sql: string) -> string {
	start := 0
	end := len(sql)
	for start < end && sql_is_space(sql[start]) {
		start += 1
	}
	for end > start {
		c := sql[end - 1]
		if sql_is_space(c) || c == ';' {
			end -= 1
		} else {
			break
		}
	}
	return sql[start:end]
}

@(private, require_results)
validate_new_columns :: proc(ast: ^AST, ct: Create_Table_Stmt) -> Error {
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
				return .Constraint_Violation
			}
		}
	}
	return .None
}

@(private, require_results)
execute_create_table :: proc(s: ^Prepared_Stmt, ct: Create_Table_Stmt) -> Error {
	if ct.temporary || ct.as_select != STMT_NONE || ct.without_rowid {
		return .Unsupported_Query
	}
	db := s.db
	p := &db.reader.pager
	if _, exists := catalog_lookup(&db.catalog, ct.name); exists {
		if ct.if_not_exists {
			return .None
		}
		return .Constraint_Violation
	}
	if verr := validate_new_columns(&s.ast, ct); verr != .None {
		return verr
	}
	root_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		return aerr
	}
	if terr := btree_create_table_root(p, root_pg); terr != .None {
		return terr
	}
	sql_text := statement_sql_for_schema(s.sql)
	fields: [5]Value
	fields[0] = "table"
	fields[1] = ct.name
	fields[2] = ct.name
	fields[3] = i64(root_pg)
	fields[4] = sql_text
	payload, perr := record_encode(fields[:], s.allocator)
	if perr != .None {
		return perr
	}
	defer delete(payload, s.allocator)
	schema_rid: i64 = 1
	max_rid, found, merr := btree_max_rowid(p, 1)
	if merr != .None {
		return merr
	}
	if found {
		schema_rid = max_rid + 1
	}
	_, ierr := btree_insert_cell(p, 1, payload, schema_rid, true, s.allocator)
	if ierr != .None {
		return ierr
	}
	h := p.header
	h.schema_cookie += 1
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		return herr
	}
	return db_refresh_catalog(db)
}

@(private, require_results)
find_schema_row :: proc(
	s: ^Prepared_Stmt,
	kind_name: string,
	object_name: string,
) -> (rowid: i64, root_page: u32, found: bool, err: Error) {
	cursor: BTree_Cursor
	if cerr := cursor_init(&cursor, &s.db.reader.pager, 1, s.allocator); cerr != .None {
		return 0, 0, false, cerr
	}
	defer cursor_destroy(&cursor)
	step := cursor_first(&cursor)
	for step == .None {
		payload, perr := cursor_payload(&cursor)
		if perr != .None {
			return 0, 0, false, perr
		}
		cols: [5]Value
		count, rerr := record_parse(payload, cols[:])
		if rerr != .None || count < 5 {
			return 0, 0, false, .Corrupt_Record
		}
		kind_str, k_ok := cols[0].(string)
		name_str, n_ok := cols[1].(string)
		if k_ok && n_ok && catalog_eq_fold(kind_str, kind_name) &&
			catalog_eq_fold(name_str, object_name) {
			rid, gerr := cursor_rowid(&cursor)
			if gerr != .None {
				return 0, 0, false, gerr
			}
			rp: u32 = 0
			if rp_val, i_ok := cols[3].(i64); i_ok && rp_val > 0 {
				rp = u32(rp_val)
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

@(private, require_results)
execute_drop_table :: proc(s: ^Prepared_Stmt, drop: Drop_Stmt) -> Error {
	if drop.kind != .Table {
		return .Unsupported_Query
	}
	db := s.db
	p := &db.reader.pager
	if len(drop.name) == 0 {
		return .Syntax_Error
	}
	if catalog_eq_fold(drop.name, "sqlite_schema") ||
		catalog_eq_fold(drop.name, "sqlite_master") {
		return .Unsupported_Query
	}
	table, exists := catalog_lookup(&db.catalog, drop.name)
	if !exists {
		if drop.if_exists {
			return .None
		}
		return .No_Such_Table
	}
	schema_rid, schema_root, found, ferr := find_schema_row(s, "table", table.name)
	if ferr != .None {
		return ferr
	}
	if !found {
		if drop.if_exists {
			return .None
		}
		return .No_Such_Table
	}
	if derr := btree_delete_rowid(p, 1, schema_rid, s.allocator); derr != .None {
		return derr
	}
	tree_root := table.root_page
	if tree_root == 0 {
		tree_root = schema_root
	}
	if tree_root > 1 {
		if ferr2 := btree_free_tree(p, tree_root, false, s.allocator); ferr2 != .None {
			return ferr2
		}
	}
	h := p.header
	h.schema_cookie += 1
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		return herr
	}
	return db_refresh_catalog(db)
}

@(private, require_results)
execute_ddl_statement :: proc(s: ^Prepared_Stmt, stmt: ^Stmt) -> Error {
	switch value in stmt.data {
	case Create_Table_Stmt:
		return execute_create_table(s, value)
	case Drop_Stmt:
		return execute_drop_table(s, value)
	case Select_Stmt, Insert_Stmt, Update_Stmt, Delete_Stmt, Create_Index_Stmt,
		Create_View_Stmt, Begin_Stmt, Commit_Stmt, Rollback_Stmt, Savepoint_Stmt,
		Release_Stmt, Pragma_Stmt, Explain_Stmt:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

