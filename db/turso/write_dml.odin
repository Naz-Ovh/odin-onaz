// UPDATE and DELETE execution over materialized table rows.
package turso

@(private = "package", require_results)
_dml_where_matches :: proc(
	stmt: ^Stmt,
	scope: ^Query_Scope,
	row: []Mem,
	where_expr: Expr_Id,
) -> (bool, Error) {
	if where_expr == EXPR_NONE {
		return true, .None
	}
	ctx := Eval_Ctx{
		stmt = stmt, allocator = stmt.allocator, scope = scope, row = row,
	}
	m, err := eval_expr(&ctx, where_expr)
	if err != .None {
		return false, err
	}
	return mem_truth(m) == 1, .None
}

@(private = "package", require_results)
execute_update :: proc(stmt: ^Stmt, upd: Update_Stmt) -> Error {
	if upd.cte_count > 0 || upd.from_count > 0 || upd.returning_count > 0 {
		return .Unsupported_Query
	}
	c := stmt.c
	p := &c.pager
	table, ok := catalog_lookup(&c.catalog, upd.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	assign_idx, aerr := make([]int, upd.assign_count, stmt.allocator)
	if aerr != nil { return .Out_Of_Memory }
	defer delete(assign_idx, stmt.allocator)
	if upd.assign_start < 0 || upd.assign_start + upd.assign_count > len(stmt.ast.assignments) {
		return .Syntax_Error
	}
	for i in 0 ..< upd.assign_count {
		asn := stmt.ast.assignments[upd.assign_start + i]
		idx, found := _find_table_column(table, asn.column)
		if !found {
			return .No_Such_Column
		}
		assign_idx[i] = idx
	}
	scope, serr := build_table_scope(table, upd.alias, stmt.allocator)
	if serr != .None { return serr }
	defer query_scope_destroy(&scope)
	rows, rerr := load_table_rows(c, table, stmt.allocator)
	if rerr != .None { return rerr }
	defer table_rows_destroy(rows, stmt.allocator)
	new_fields, nferr := make([]Value, len(table.columns), stmt.allocator)
	if nferr != nil { return .Out_Of_Memory }
	defer delete(new_fields, stmt.allocator)
	ipk_idx := int(table.rowid_alias)
	for row in rows {
		match, merr := _dml_where_matches(stmt, &scope, row.mems, upd.where_expr)
		if merr != .None { return merr }
		if !match { continue }
		for ci in 0 ..< len(table.columns) {
			new_fields[ci] = value_from_mem(row.mems[ci])
		}
		if ipk_idx >= 0 && ipk_idx < len(new_fields) {
			new_fields[ipk_idx] = nil
		}
		new_rowid := row.rowid
		ctx := Eval_Ctx{
			stmt = stmt, allocator = stmt.allocator, scope = &scope, row = row.mems,
		}
		for ai in 0 ..< upd.assign_count {
			asn := stmt.ast.assignments[upd.assign_start + ai]
			col_idx := assign_idx[ai]
			val, verr := eval_expr(&ctx, asn.expr)
			if verr != .None { return verr }
			if col_idx == ipk_idx {
				if val.kind != .Null {
					new_rowid = mem_to_i64(val)
				}
				new_fields[col_idx] = nil
				continue
			}
			adj := mem_apply_affinity(val, table.columns[col_idx].affinity)
			new_fields[col_idx] = value_from_mem(adj)
		}
		new_payload, perr := record_encode(new_fields[:], stmt.allocator)
		if perr != .None { return perr }
		if new_rowid == row.rowid {
			uerr := btree_update_rowid(p, table.root_page, row.rowid, new_payload, stmt.allocator)
			delete(new_payload, stmt.allocator)
			if uerr != .None { return uerr }
		} else {
			exists, xerr := _rowid_exists(c, table, new_rowid)
			if xerr != .None {
				delete(new_payload, stmt.allocator)
				return xerr
			}
			if exists {
				delete(new_payload, stmt.allocator)
				return .Invalid_Argument
			}
			derr := btree_delete_rowid(p, table.root_page, row.rowid, stmt.allocator)
			if derr != .None {
				delete(new_payload, stmt.allocator)
				return derr
			}
			_, ierr := btree_insert_cell(
				p, table.root_page, new_payload, new_rowid, true, stmt.allocator)
			delete(new_payload, stmt.allocator)
			if ierr != .None { return ierr }
		}
		c.last_changes += 1
	}
	return .None
}

@(private = "package", require_results)
execute_delete :: proc(stmt: ^Stmt, del: Delete_Stmt) -> Error {
	if del.cte_count > 0 || del.returning_count > 0 {
		return .Unsupported_Query
	}
	c := stmt.c
	p := &c.pager
	table, ok := catalog_lookup(&c.catalog, del.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	scope, serr := build_table_scope(table, del.alias, stmt.allocator)
	if serr != .None { return serr }
	defer query_scope_destroy(&scope)
	rows, rerr := load_table_rows(c, table, stmt.allocator)
	if rerr != .None { return rerr }
	defer table_rows_destroy(rows, stmt.allocator)
	rowids: [dynamic]i64
	rowids.allocator = stmt.allocator
	defer delete(rowids)
	for row in rows {
		match, merr := _dml_where_matches(stmt, &scope, row.mems, del.where_expr)
		if merr != .None { return merr }
		if match {
			if _, aerr := append(&rowids, row.rowid); aerr != nil {
				return .Out_Of_Memory
			}
		}
	}
	for rid in rowids {
		derr := btree_delete_rowid(p, table.root_page, rid, stmt.allocator)
		if derr == .Not_Found {
			continue
		}
		if derr != .None {
			return derr
		}
		c.last_changes += 1
	}
	return .None
}
