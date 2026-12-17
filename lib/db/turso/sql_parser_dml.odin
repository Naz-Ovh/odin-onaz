// INSERT, UPDATE, DELETE and transaction/pragma/explain statement parsing.
package turso

import "core:strings"

@(private, require_results)
parse_insert_conflict :: proc(p: ^Parser) -> (action: Conflict_Action, ok: bool) {
	#partial switch p.current.kind {
	case .Rollback:
		parser_advance(p)
		return .Rollback, true
	case .Abort:
		parser_advance(p)
		return .Abort, true
	case .Fail:
		parser_advance(p)
		return .Fail, true
	case .Ignore:
		parser_advance(p)
		return .Ignore, true
	case .Replace:
		parser_advance(p)
		return .Replace, true
	case:
		parser_fail(p, .Syntax_Error, "expected conflict action")
		return .None, false
	}
}

@(private, require_results)
parse_assignment_list :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	items := make([dynamic]Assignment, 0, 4, p.ast.allocator)
	defer delete(items)
	for {
		column, col_ok := parse_ident(p)
		if !col_ok {
			return 0, 0, false
		}
		if !parser_expect(p, .Eq, "expected '=' in assignment") {
			return 0, 0, false
		}
		expr := parse_expr(p)
		if p.failed {
			return 0, 0, false
		}
		append(&items, Assignment{column = column, expr = expr})
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.assignments)
	for item in items {
		append(&p.ast.assignments, item)
	}
	return start, len(items), true
}

@(private, require_results)
parse_optional_alias :: proc(p: ^Parser) -> (alias: string, ok: bool) {
	if parser_match(p, .As) {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return "", false
		}
		return name, true
	}
	if p.current.kind == .Ident || p.current.kind == .Quoted_Ident {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return "", false
		}
		return name, true
	}
	return "", true
}

@(private, require_results)
parse_optional_limit :: proc(p: ^Parser) -> (limit, offset: Expr_Id, ok: bool) {
	limit = EXPR_NONE
	offset = EXPR_NONE
	if !parser_match(p, .Limit) {
		return limit, offset, true
	}
	first := parse_expr(p)
	if p.failed {
		return limit, offset, false
	}
	if parser_match(p, .Comma) {
		second := parse_expr(p)
		if p.failed {
			return limit, offset, false
		}
		offset = first
		limit = second
	} else if parser_match(p, .Offset) {
		second := parse_expr(p)
		if p.failed {
			return limit, offset, false
		}
		limit = first
		offset = second
	} else {
		limit = first
	}
	return limit, offset, true
}

@(private, require_results)
parse_upsert_clause :: proc(p: ^Parser) -> (clause: Upsert_Clause, ok: bool) {
	clause = Upsert_Clause{
		target_where = EXPR_NONE,
		where_expr = EXPR_NONE,
	}
	if !parser_expect(p, .Conflict, "expected CONFLICT after ON") {
		return clause, false
	}
	if parser_match(p, .LParen) {
		start, count, list_ok := parse_name_list(p)
		if !list_ok {
			return clause, false
		}
		if !parser_expect(p, .RParen, "expected ')' after conflict target") {
			return clause, false
		}
		clause.has_target = true
		clause.target_start = start
		clause.target_count = count
		if parser_match(p, .Where) {
			clause.target_where = parse_expr(p)
			if p.failed {
				return clause, false
			}
		}
	}
	if !parser_expect(p, .Do, "expected DO in ON CONFLICT clause") {
		return clause, false
	}
	if parser_match(p, .Nothing) {
		return clause, true
	}
	if !parser_expect(p, .Update, "expected UPDATE or NOTHING after DO") {
		return clause, false
	}
	if !parser_expect(p, .Set, "expected SET after DO UPDATE") {
		return clause, false
	}
	start, count, assign_ok := parse_assignment_list(p)
	if !assign_ok {
		return clause, false
	}
	clause.do_update = true
	clause.assign_start = start
	clause.assign_count = count
	if parser_match(p, .Where) {
		clause.where_expr = parse_expr(p)
		if p.failed {
			return clause, false
		}
	}
	return clause, true
}

@(private, require_results)
parse_upsert_list :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	upserts := make([dynamic]Upsert_Clause, 0, 2, p.ast.allocator)
	defer delete(upserts)
	for parser_match(p, .On) {
		clause, clause_ok := parse_upsert_clause(p)
		if !clause_ok {
			return 0, 0, false
		}
		append(&upserts, clause)
	}
	start = len(p.ast.upserts)
	for clause in upserts {
		append(&p.ast.upserts, clause)
	}
	return start, len(upserts), true
}

@(private, require_results)
parse_insert_rows :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	rows := make([dynamic]Row_Values, 0, 4, p.ast.allocator)
	defer delete(rows)
	for {
		if !parser_expect(p, .LParen, "expected '(' before VALUES row") {
			return 0, 0, false
		}
		es, ec, expr_ok := parse_expr_list_commas(p)
		if !expr_ok {
			return 0, 0, false
		}
		if !parser_expect(p, .RParen, "expected ')' after VALUES row") {
			return 0, 0, false
		}
		append(&rows, Row_Values{start = es, count = ec})
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.rows)
	for row in rows {
		append(&p.ast.rows, row)
	}
	return start, len(rows), true
}

@(private, require_results)
parse_insert_stmt :: proc(
	p: ^Parser,
	cte_start, cte_count: int,
	cte_recursive: bool,
) -> Stmt_Id {
	conflict := Conflict_Action.None
	if p.current.kind == .Replace {
		parser_advance(p)
		conflict = .Replace
	} else {
		if !parser_expect(p, .Insert, "expected INSERT") {
			return STMT_NONE
		}
		if parser_match(p, .Or) {
			var_ok: bool
			conflict, var_ok = parse_insert_conflict(p)
			if !var_ok {
				return STMT_NONE
			}
		}
	}
	if !parser_expect(p, .Into, "expected INTO after INSERT") {
		return STMT_NONE
	}
	schema, table, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	ins := Insert_Stmt{
		cte_start = cte_start,
		cte_count = cte_count,
		cte_recursive = cte_recursive,
		conflict = conflict,
		schema = schema,
		table = table,
		select_stmt = STMT_NONE,
	}
	alias, alias_ok := parse_optional_alias(p)
	if !alias_ok {
		return STMT_NONE
	}
	ins.alias = alias
	if parser_match(p, .LParen) {
		cs, cc, col_ok := parse_name_list(p)
		if !col_ok {
			return STMT_NONE
		}
		if !parser_expect(p, .RParen, "expected ')' after column list") {
			return STMT_NONE
		}
		ins.col_start = cs
		ins.col_count = cc
	}
	if parser_match(p, .Default) {
		if !parser_expect(p, .Values, "expected VALUES after DEFAULT") {
			return STMT_NONE
		}
		ins.default_values = true
	} else if parser_match(p, .Values) {
		ins.has_values = true
		rs, rc, row_ok := parse_insert_rows(p)
		if !row_ok {
			return STMT_NONE
		}
		ins.row_start = rs
		ins.row_count = rc
	} else {
		body := parse_select_query(p)
		if p.failed {
			return STMT_NONE
		}
		ins.select_stmt = body
	}
	us, uc, upsert_ok := parse_upsert_list(p)
	if !upsert_ok {
		return STMT_NONE
	}
	ins.upsert_start = us
	ins.upsert_count = uc
	if parser_match(p, .Returning) {
		rs, rc, ret_ok := parse_result_columns(p)
		if !ret_ok {
			return STMT_NONE
		}
		ins.returning_start = rs
		ins.returning_count = rc
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Insert, data = ins})
}

@(private, require_results)
parse_update_stmt :: proc(
	p: ^Parser,
	cte_start, cte_count: int,
	cte_recursive: bool,
) -> Stmt_Id {
	if !parser_expect(p, .Update, "expected UPDATE") {
		return STMT_NONE
	}
	up := Update_Stmt{
		cte_start = cte_start,
		cte_count = cte_count,
		cte_recursive = cte_recursive,
		where_expr = EXPR_NONE,
		limit = EXPR_NONE,
		offset = EXPR_NONE,
	}
	if parser_match(p, .Or) {
		conflict, cok := parse_insert_conflict(p)
		if !cok {
			return STMT_NONE
		}
		up.conflict = conflict
	}
	schema, table, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	up.schema = schema
	up.table = table
	alias, alias_ok := parse_optional_alias(p)
	if !alias_ok {
		return STMT_NONE
	}
	up.alias = alias
	if !parser_expect(p, .Set, "expected SET in UPDATE") {
		return STMT_NONE
	}
	as, ac, assign_ok := parse_assignment_list(p)
	if !assign_ok {
		return STMT_NONE
	}
	up.assign_start = as
	up.assign_count = ac
	if parser_match(p, .From) {
		fs, fc, from_ok := parse_from_clause(p)
		if !from_ok {
			return STMT_NONE
		}
		up.from_start = fs
		up.from_count = fc
	}
	if parser_match(p, .Where) {
		up.where_expr = parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
	}
	if p.current.kind == .Order {
		os, oc, order_ok := parse_order_by(p)
		if !order_ok {
			return STMT_NONE
		}
		up.order_start = os
		up.order_count = oc
	}
	limit, offset, limit_ok := parse_optional_limit(p)
	if !limit_ok {
		return STMT_NONE
	}
	up.limit = limit
	up.offset = offset
	if parser_match(p, .Returning) {
		rs, rc, ret_ok := parse_result_columns(p)
		if !ret_ok {
			return STMT_NONE
		}
		up.returning_start = rs
		up.returning_count = rc
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Update, data = up})
}

@(private, require_results)
parse_delete_stmt :: proc(
	p: ^Parser,
	cte_start, cte_count: int,
	cte_recursive: bool,
) -> Stmt_Id {
	if !parser_expect(p, .Delete, "expected DELETE") {
		return STMT_NONE
	}
	if !parser_expect(p, .From, "expected FROM after DELETE") {
		return STMT_NONE
	}
	schema, table, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	del := Delete_Stmt{
		cte_start = cte_start,
		cte_count = cte_count,
		cte_recursive = cte_recursive,
		schema = schema,
		table = table,
		where_expr = EXPR_NONE,
		limit = EXPR_NONE,
		offset = EXPR_NONE,
	}
	alias, alias_ok := parse_optional_alias(p)
	if !alias_ok {
		return STMT_NONE
	}
	del.alias = alias
	if parser_match(p, .Where) {
		del.where_expr = parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
	}
	if p.current.kind == .Order {
		os, oc, order_ok := parse_order_by(p)
		if !order_ok {
			return STMT_NONE
		}
		del.order_start = os
		del.order_count = oc
	}
	limit, offset, limit_ok := parse_optional_limit(p)
	if !limit_ok {
		return STMT_NONE
	}
	del.limit = limit
	del.offset = offset
	if parser_match(p, .Returning) {
		rs, rc, ret_ok := parse_result_columns(p)
		if !ret_ok {
			return STMT_NONE
		}
		del.returning_start = rs
		del.returning_count = rc
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Delete, data = del})
}

@(private, require_results)
parse_begin_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Begin, "expected BEGIN") {
		return STMT_NONE
	}
	stmt := Begin_Stmt{mode = .Default}
	#partial switch p.current.kind {
	case .Deferred:
		stmt.mode = .Deferred
		parser_advance(p)
	case .Immediate:
		stmt.mode = .Immediate
		parser_advance(p)
	case .Exclusive:
		stmt.mode = .Exclusive
		parser_advance(p)
	case:
	}
	_ = parser_match(p, .Transaction)
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Begin, data = stmt})
}

@(private, require_results)
parse_commit_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if p.current.kind != .Commit && p.current.kind != .End {
		parser_fail(p, .Syntax_Error, "expected COMMIT or END")
		return STMT_NONE
	}
	parser_advance(p)
	stmt := Commit_Stmt{has_transaction = parser_match(p, .Transaction)}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Commit, data = stmt})
}

@(private, require_results)
parse_rollback_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Rollback, "expected ROLLBACK") {
		return STMT_NONE
	}
	stmt := Rollback_Stmt{has_transaction = parser_match(p, .Transaction)}
	if parser_match(p, .To) {
		_ = parser_match(p, .Savepoint)
		name, ok := parse_ident(p)
		if !ok {
			return STMT_NONE
		}
		stmt.savepoint = name
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Rollback, data = stmt})
}

@(private, require_results)
parse_savepoint_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Savepoint, "expected SAVEPOINT") {
		return STMT_NONE
	}
	name, ok := parse_ident(p)
	if !ok {
		return STMT_NONE
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Savepoint, data = Savepoint_Stmt{name = name}})
}

@(private, require_results)
parse_release_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Release, "expected RELEASE") {
		return STMT_NONE
	}
	stmt := Release_Stmt{has_savepoint = parser_match(p, .Savepoint)}
	name, ok := parse_ident(p)
	if !ok {
		return STMT_NONE
	}
	stmt.name = name
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Release, data = stmt})
}

@(private, require_results)
parse_pragma_value :: proc(p: ^Parser) -> (kind: Pragma_Value_Kind, value: string, ok: bool) {
	if p.current.kind == .Minus || p.current.kind == .Plus {
		sign := p.current
		parser_advance(p)
		if p.current.kind != .Int_Lit && p.current.kind != .Float_Lit {
			parser_fail(p, .Syntax_Error, "expected number after PRAGMA sign")
			return .None, "", false
		}
		last := p.current
		parser_advance(p)
		raw := p.sql[sign.pos:token_end_pos(last)]
		return .Number, strings.trim_space(raw), true
	}
	#partial switch p.current.kind {
	case .String_Lit:
		tok := p.current
		parser_advance(p)
		decoded, decode_ok := parser_decode_delimited(p, tok, '\'')
		if !decode_ok {
			parser_oom(p)
			return .None, "", false
		}
		return .String, decoded, true
	case .Int_Lit, .Float_Lit:
		tok := p.current
		parser_advance(p)
		return .Number, tok.text, true
	case .Ident, .Quoted_Ident:
		name, name_ok := parse_ident(p)
		if !name_ok {
			return .None, "", false
		}
		return .Name, name, true
	case .EOF, .Semicolon, .RParen, .Invalid:
		parser_fail(p, .Syntax_Error, "expected PRAGMA value")
		return .None, "", false
	case:
		tok := p.current
		parser_advance(p)
		return .Name, tok.text, true
	}
}

@(private, require_results)
parse_pragma_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Pragma, "expected PRAGMA") {
		return STMT_NONE
	}
	schema, name, name_ok := parse_qualified_name(p)
	if !name_ok {
		return STMT_NONE
	}
	stmt := Pragma_Stmt{
		schema = schema,
		name = name,
		value_kind = .None,
	}
	if parser_match(p, .Eq) {
		stmt.has_value = true
		kind, value, value_ok := parse_pragma_value(p)
		if !value_ok {
			return STMT_NONE
		}
		stmt.value_kind = kind
		stmt.value = value
	} else if parser_match(p, .LParen) {
		stmt.has_value = true
		stmt.parenthesized = true
		kind, value, value_ok := parse_pragma_value(p)
		if !value_ok {
			return STMT_NONE
		}
		stmt.value_kind = kind
		stmt.value = value
		if !parser_expect(p, .RParen, "expected ')' after PRAGMA value") {
			return STMT_NONE
		}
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Pragma, data = stmt})
}

@(private, require_results)
parse_explain_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_expect(p, .Explain, "expected EXPLAIN") {
		return STMT_NONE
	}
	query_plan := false
	if parser_match(p, .Query) {
		if !parser_expect(p, .Plan, "expected PLAN after EXPLAIN QUERY") {
			return STMT_NONE
		}
		query_plan = true
	}
	inner := parse_stmt(p)
	if p.failed {
		return STMT_NONE
	}
	return ast_add_stmt(p.ast, Ast_Stmt{
		kind = .Explain,
		data = Explain_Stmt{query_plan = query_plan, stmt = inner},
	})
}
