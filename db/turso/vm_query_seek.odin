// Fast O(log N) rowid point-lookup detection and single-row source loading.
package turso

import "base:runtime"

Point_Lookup :: struct {
	active:  bool,
	is_null: bool,
	rowid:   i64,
}

@(private = "package", require_results)
_expr_is_key_column :: proc(
	ast: ^AST,
	table: ^Table_Def,
	alias: string,
	expr_id: Expr_Id,
) -> bool {
	expr := ast_expr(ast, expr_id)
	if expr == nil || expr.kind != .Column {
		return false
	}
	col, ok := expr.data.(Column_Expr)
	if !ok {
		return false
	}
	if len(col.table) > 0 {
		if !catalog_eq_fold(col.table, alias) &&
			!catalog_eq_fold(col.table, table.name) {
			return false
		}
	}
	if catalog_eq_fold(col.name, "rowid") ||
		catalog_eq_fold(col.name, "_rowid_") ||
		catalog_eq_fold(col.name, "oid") {
		return true
	}
	ipk := int(table.rowid_alias)
	if ipk >= 0 && ipk < len(table.columns) &&
		catalog_eq_fold(col.name, table.columns[ipk].name) {
		return true
	}
	return false
}

@(private = "package", require_results)
_find_point_key_expr :: proc(
	ast: ^AST,
	table: ^Table_Def,
	alias: string,
	expr_id: Expr_Id,
) -> (value_expr: Expr_Id, found: bool) {
	expr := ast_expr(ast, expr_id)
	if expr == nil || expr.kind != .Binary {
		return EXPR_NONE, false
	}
	b, ok := expr.data.(Binary_Expr)
	if !ok {
		return EXPR_NONE, false
	}
	if b.op == .And {
		if v, f := _find_point_key_expr(ast, table, alias, b.left); f {
			return v, true
		}
		return _find_point_key_expr(ast, table, alias, b.right)
	}
	if b.op != .Eq {
		return EXPR_NONE, false
	}
	if _expr_is_key_column(ast, table, alias, b.left) {
		return b.right, true
	}
	if _expr_is_key_column(ast, table, alias, b.right) {
		return b.left, true
	}
	return EXPR_NONE, false
}

@(private = "package", require_results)
_const_int_expr :: proc(
	stmt: ^Stmt,
	expr_id: Expr_Id,
) -> (value: i64, is_null: bool, ok: bool) {
	ast := &stmt.ast
	expr := ast_expr(ast, expr_id)
	if expr == nil {
		return 0, false, false
	}
	switch expr.kind {
	case .Literal:
		lit, lok := expr.data.(Literal_Expr)
		if !lok {
			return 0, false, false
		}
		if lit.kind == .Null {
			return 0, true, true
		}
		if lit.kind == .Int {
			return lit.int_val, false, true
		}
		return 0, false, false
	case .Param:
		slot := 0
		if int(expr_id) >= 0 && int(expr_id) < len(stmt.param_slots) {
			slot = stmt.param_slots[int(expr_id)]
		}
		if slot < 1 || slot > len(stmt.bindings) {
			return 0, true, true
		}
		m := stmt.bindings[slot - 1]
		if m.kind == .Null {
			return 0, true, true
		}
		if m.kind == .Int {
			return m.i, false, true
		}
		return 0, false, false
	case .Unary:
		u, uok := expr.data.(Unary_Expr)
		if !uok || (u.op != .Pos && u.op != .Neg) {
			return 0, false, false
		}
		inner, null, inner_ok := _const_int_expr(stmt, u.operand)
		if !inner_ok {
			return 0, false, false
		}
		if null {
			return 0, true, true
		}
		if u.op == .Neg {
			if inner == min(i64) {
				return 0, false, false
			}
			return -inner, false, true
		}
		return inner, false, true
	case .Column, .Binary, .Is, .In, .Between, .Like, .Case, .Cast, .Call,
		.Row, .Collate, .Subquery, .Exists:
		return 0, false, false
	}
	return 0, false, false
}

@(private = "package", require_results)
_select_point_lookup :: proc(
	stmt: ^Stmt,
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
) -> Point_Lookup {
	if stmt == nil || sel.from_count != 1 || sel.from_start < 0 ||
		sel.from_start >= len(ast.from_items) || len(scope.sources) != 1 {
		return {}
	}
	item := ast.from_items[sel.from_start]
	if item.subquery != STMT_NONE || item.join != .First {
		return {}
	}
	table := scope.sources[0].table
	if table == nil || table.without_rowid || sel.where_expr == EXPR_NONE {
		return {}
	}
	value_expr, found := _find_point_key_expr(
		ast, table, scope.sources[0].alias, sel.where_expr)
	if !found {
		return {}
	}
	value, is_null, ok := _const_int_expr(stmt, value_expr)
	if !ok {
		return {}
	}
	return Point_Lookup{active = true, is_null = is_null, rowid = value}
}

@(private = "package", require_results)
_load_point_sources :: proc(
	c: ^Conn,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	lookup: Point_Lookup,
	allocator: runtime.Allocator,
) -> (sources: []Source_Data, err: Error) {
	srcs, serr := make([]Source_Data, sel.from_count, allocator)
	if serr != nil {
		return nil, .Out_Of_Memory
	}
	table := scope.sources[0].table
	srcs[0] = Source_Data{table = table}
	if lookup.is_null {
		return srcs, .None
	}
	rows, aerr := make([]Table_Row, 1, allocator)
	if aerr != nil {
		delete(srcs, allocator)
		return nil, .Out_Of_Memory
	}
	row, found, rerr := table_seek_rowid(c, table, lookup.rowid, allocator)
	if rerr != .None {
		delete(rows, allocator)
		delete(srcs, allocator)
		return nil, rerr
	}
	if !found {
		delete(rows, allocator)
		return srcs, .None
	}
	rows[0] = row
	srcs[0].rows = rows
	return srcs, .None
}
