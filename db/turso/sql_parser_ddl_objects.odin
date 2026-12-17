// CREATE INDEX, CREATE VIEW and DROP parsing.
package turso

@(private, require_results)
parse_create_index_after :: proc(p: ^Parser, temporary, unique: bool) -> Stmt_Id {
	stmt := Create_Index_Stmt{temporary = temporary, unique = unique, where_expr = EXPR_NONE}
	ine, ine_ok := parse_if_not_exists(p)
	if !ine_ok {
		return STMT_NONE
	}
	stmt.if_not_exists = ine
	schema, name, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	stmt.schema = schema
	stmt.name = name
	if !parser_expect(p, .On, "expected ON in CREATE INDEX") {
		return STMT_NONE
	}
	_, table, table_ok := parse_qualified_name(p)
	if !table_ok {
		return STMT_NONE
	}
	stmt.table = table
	if !parser_expect(p, .LParen, "expected '(' before index columns") {
		return STMT_NONE
	}
	cols := make([dynamic]Index_Col, 0, 4, p.ast.allocator)
	defer delete(cols)
	for !p.failed {
		expr := parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
		col := Index_Col{expr = expr}
		if inner, is_collate := ast_expr(p.ast, expr).data.(Collate_Expr); is_collate {
			col.expr = inner.operand
			col.collation = inner.collation
		}
		if parser_match(p, .Desc) {
			col.desc = true
		} else {
			_ = parser_match(p, .Asc)
		}
		append(&cols, col)
		if !parser_match(p, .Comma) {
			break
		}
	}
	if !parser_expect(p, .RParen, "expected ')' after index columns") {
		return STMT_NONE
	}
	if parser_match(p, .Where) {
		stmt.where_expr = parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
	}
	stmt.col_start = len(p.ast.index_cols)
	for col in cols {
		append(&p.ast.index_cols, col)
	}
	stmt.col_count = len(cols)
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Create_Index, data = stmt})
}

@(private, require_results)
parse_create_view_after :: proc(p: ^Parser, temporary: bool) -> Stmt_Id {
	stmt := Create_View_Stmt{temporary = temporary, select_stmt = STMT_NONE}
	ine, ine_ok := parse_if_not_exists(p)
	if !ine_ok {
		return STMT_NONE
	}
	stmt.if_not_exists = ine
	schema, name, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	stmt.schema = schema
	stmt.name = name
	if parser_match(p, .LParen) {
		cs, cc, col_ok := parse_name_list(p)
		if !col_ok {
			return STMT_NONE
		}
		if !parser_expect(p, .RParen, "expected ')' after view columns") {
			return STMT_NONE
		}
		stmt.column_start = cs
		stmt.column_count = cc
	}
	if !parser_expect(p, .As, "expected AS in CREATE VIEW") {
		return STMT_NONE
	}
	body := parse_select_query(p)
	if p.failed {
		return STMT_NONE
	}
	stmt.select_stmt = body
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Create_View, data = stmt})
}

@(private, require_results)
parse_create_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Create, "expected CREATE") {
		return STMT_NONE
	}
	temporary := false
	if parser_match(p, .Temp) {
		temporary = true
	} else if parser_match(p, .Temporary) {
		temporary = true
	}
	if parser_match(p, .Table) {
		return parse_create_table_after(p, temporary)
	}
	if parser_match(p, .Unique) {
		if !parser_expect(p, .Index, "expected INDEX after UNIQUE") {
			return STMT_NONE
		}
		return parse_create_index_after(p, temporary, true)
	}
	if parser_match(p, .Index) {
		return parse_create_index_after(p, temporary, false)
	}
	if parser_match(p, .View) {
		return parse_create_view_after(p, temporary)
	}
	parser_fail(p, .Syntax_Error, "expected TABLE, INDEX or VIEW after CREATE")
	return STMT_NONE
}

@(private, require_results)
parse_drop_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Drop, "expected DROP") {
		return STMT_NONE
	}
	kind := Drop_Object_Kind.Table
	#partial switch p.current.kind {
	case .Table:
		kind = .Table
		parser_advance(p)
	case .Index:
		kind = .Index
		parser_advance(p)
	case .View:
		kind = .View
		parser_advance(p)
	case .Trigger:
		kind = .Trigger
		parser_advance(p)
	case:
		parser_fail(p, .Syntax_Error, "expected TABLE, INDEX, VIEW or TRIGGER after DROP")
		return STMT_NONE
	}
	stmt := Drop_Stmt{kind = kind}
	if parser_match(p, .If) {
		if !parser_expect(p, .Exists, "expected EXISTS after IF") {
			return STMT_NONE
		}
		stmt.if_exists = true
	}
	schema, name, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	stmt.schema = schema
	stmt.name = name
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Drop, data = stmt})
}
