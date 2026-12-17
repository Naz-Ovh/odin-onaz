// Synthetic SELECT compilation for INSERT VALUES, UPDATE and DELETE.
package sqlite

@(private)
restore_ast_pools :: proc(ast: ^AST, expr_len, from_len, res_len: int) {
	if len(ast.exprs) > expr_len {
		_ = resize(&ast.exprs, expr_len)
	}
	if len(ast.from_items) > from_len {
		_ = resize(&ast.from_items, from_len)
	}
	if len(ast.result_cols) > res_len {
		_ = resize(&ast.result_cols, res_len)
	}
}

@(private, require_results)
compile_insert_values_program :: proc(s: ^Prepared_Stmt, ins: Insert_Stmt) -> Error {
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
	if width <= 0 || ins.row_count <= 0 {
		return .Syntax_Error
	}
	old_res := len(s.ast.result_cols)
	defer restore_ast_pools(&s.ast, len(s.ast.exprs), len(s.ast.from_items), old_res)
	for ri in 0 ..< ins.row_count {
		row := s.ast.rows[ins.row_start + ri]
		if row.count != width {
			return .Syntax_Error
		}
		ids := ast_expr_ids(&s.ast, row.start, row.count)
		if len(ids) != row.count {
			return .Corrupt_Record
		}
		for id in ids {
			if _, aerr := append(&s.ast.result_cols, Result_Column{expr = id}); aerr != nil {
				return .Out_Of_Memory
			}
		}
	}
	sel := Select_Stmt{
		result_start = old_res,
		result_count = ins.row_count * width,
	}
	return compile_select(&s.program, &s.ast, s.db, &sel)
}

@(private, require_results)
compile_update_program :: proc(s: ^Prepared_Stmt, db: ^DB, upd: Update_Stmt) -> Error {
	if upd.cte_count > 0 || upd.from_count > 0 || upd.returning_count > 0 ||
		upd.order_count > 0 || upd.limit != EXPR_NONE || upd.assign_count <= 0 {
		return .Unsupported_Query
	}
	table, ok := catalog_lookup(&db.catalog, upd.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	for i in 0 ..< upd.assign_count {
		asn := s.ast.assignments[upd.assign_start + i]
		found := false
		for col in table.columns {
			if catalog_eq_fold(col.name, asn.column) {
				found = true
				break
			}
		}
		if !found {
			return .No_Such_Column
		}
	}
	old_expr := len(s.ast.exprs)
	old_from := len(s.ast.from_items)
	old_res := len(s.ast.result_cols)
	defer restore_ast_pools(&s.ast, old_expr, old_from, old_res)
	if _, aerr := append(&s.ast.from_items, From_Item{
		schema = upd.schema,
		table = upd.table,
		alias = upd.alias,
		join = .First,
	}); aerr != nil {
		return .Out_Of_Memory
	}
	rowid_expr := ast_add_expr(&s.ast, Expr{
		kind = .Column,
		data = Column_Expr{name = "rowid"},
	})
	if _, aerr := append(&s.ast.result_cols, Result_Column{expr = rowid_expr}); aerr != nil {
		return .Out_Of_Memory
	}
	for i in 0 ..< upd.assign_count {
		asn := s.ast.assignments[upd.assign_start + i]
		if _, aerr := append(&s.ast.result_cols, Result_Column{expr = asn.expr}); aerr != nil {
			return .Out_Of_Memory
		}
	}
	sel := Select_Stmt{
		result_start = old_res,
		result_count = 1 + upd.assign_count,
		from_start = old_from,
		from_count = 1,
		where_expr = upd.where_expr,
	}
	return compile_select(&s.program, &s.ast, db, &sel)
}

@(private, require_results)
compile_delete_program :: proc(s: ^Prepared_Stmt, db: ^DB, del: Delete_Stmt) -> Error {
	if del.cte_count > 0 || del.returning_count > 0 || del.order_count > 0 ||
		del.limit != EXPR_NONE {
		return .Unsupported_Query
	}
	table, ok := catalog_lookup(&db.catalog, del.table)
	if !ok {
		return .No_Such_Table
	}
	if table.without_rowid {
		return .Unsupported_Query
	}
	old_expr := len(s.ast.exprs)
	old_from := len(s.ast.from_items)
	old_res := len(s.ast.result_cols)
	defer restore_ast_pools(&s.ast, old_expr, old_from, old_res)
	if _, aerr := append(&s.ast.from_items, From_Item{
		schema = del.schema,
		table = del.table,
		alias = del.alias,
		join = .First,
	}); aerr != nil {
		return .Out_Of_Memory
	}
	rowid_expr := ast_add_expr(&s.ast, Expr{
		kind = .Column,
		data = Column_Expr{name = "rowid"},
	})
	if _, aerr := append(&s.ast.result_cols, Result_Column{expr = rowid_expr}); aerr != nil {
		return .Out_Of_Memory
	}
	sel := Select_Stmt{
		result_start = old_res,
		result_count = 1,
		from_start = old_from,
		from_count = 1,
		where_expr = del.where_expr,
	}
	return compile_select(&s.program, &s.ast, db, &sel)
}

