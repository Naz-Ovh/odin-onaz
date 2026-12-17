// CREATE TABLE, CREATE INDEX, CREATE VIEW and DROP parsing.
package turso

import "core:strings"

@(private, require_results)
is_column_constraint_start :: proc(kind: Token_Kind) -> bool {
	#partial switch kind {
	case .Primary, .Not, .Null, .Unique, .Check, .Default, .Collate,
		.References, .Generated, .As, .Constraint:
		return true
	case:
		return false
	}
}

@(private, require_results)
is_column_type_token :: proc(kind: Token_Kind) -> bool {
	if kind == .Ident || kind == .Quoted_Ident {
		return true
	}
	if !parser_ident_kind_allowed(kind) {
		return false
	}
	return !is_column_constraint_start(kind)
}

@(private, require_results)
parse_column_type :: proc(p: ^Parser) -> (type_name: string, ok: bool) {
	if !is_column_type_token(p.current.kind) {
		return "", true
	}
	type_start := p.current.pos
	last_tok := p.current
	parser_advance(p)
	for is_column_type_token(p.current.kind) {
		last_tok = p.current
		parser_advance(p)
	}
	if p.current.kind == .LParen {
		depth := 0
		closed := false
		for p.current.kind != .EOF {
			if p.current.kind == .LParen {
				depth += 1
			} else if p.current.kind == .RParen {
				depth -= 1
			}
			last_tok = p.current
			parser_advance(p)
			if depth == 0 {
				closed = true
				break
			}
		}
		if !closed {
			parser_fail(p, .Syntax_Error, "unterminated type parameters")
			return "", false
		}
	}
	type_name = strings.trim_space(p.sql[type_start:token_end_pos(last_tok)])
	return type_name, true
}

@(private, require_results)
parse_optional_on_conflict :: proc(p: ^Parser) -> bool {
	if p.current.kind != .On {
		return true
	}
	parser_advance(p)
	if !parser_expect(p, .Conflict, "expected CONFLICT after ON") {
		return false
	}
	_, ok := parse_insert_conflict(p)
	return ok
}

@(private, require_results)
parse_fk_action :: proc(p: ^Parser) -> (action: Conflict_Action, ok: bool) {
	#partial switch p.current.kind {
	case .Set:
		parser_advance(p)
		if parser_match(p, .Null) {
			return .Set_Null, true
		}
		if parser_match(p, .Default) {
			return .Set_Default, true
		}
		parser_fail(p, .Syntax_Error, "expected NULL or DEFAULT after SET")
		return .None, false
	case .Cascade:
		parser_advance(p)
		return .Cascade, true
	case .Restrict:
		parser_advance(p)
		return .Restrict, true
	case .No:
		parser_advance(p)
		if !parser_expect(p, .Action, "expected ACTION after NO") {
			return .None, false
		}
		return .No_Action, true
	case:
		parser_fail(p, .Syntax_Error, "expected foreign key action")
		return .None, false
	}
}

@(private, require_results)
parse_reference_clause :: proc(p: ^Parser) -> (
	ref_table: string,
	ref_col_start: int,
	ref_col_count: int,
	on_delete: Conflict_Action,
	on_update: Conflict_Action,
	ok: bool,
) {
	_, table, name_ok := parse_qualified_name(p)
	if !name_ok {
		return
	}
	ref_table = table
	if parser_match(p, .LParen) {
		cs, cc, col_ok := parse_name_list(p)
		if !col_ok {
			return
		}
		if !parser_expect(p, .RParen, "expected ')' after REFERENCES columns") {
			return
		}
		ref_col_start = cs
		ref_col_count = cc
	}
	for !p.failed {
		if parser_match(p, .On) {
			if parser_match(p, .Delete) {
				action, action_ok := parse_fk_action(p)
				if !action_ok {
					return
				}
				on_delete = action
			} else if parser_match(p, .Update) {
				action, action_ok := parse_fk_action(p)
				if !action_ok {
					return
				}
				on_update = action
			} else {
				parser_fail(p, .Syntax_Error, "expected DELETE or UPDATE after ON")
				return
			}
		} else if parser_match(p, .Match) {
			if _, match_ok := parse_ident(p); !match_ok {
				return
			}
		} else if parser_match(p, .Deferrable) {
			if parser_match(p, .Initially) {
				if !parser_match(p, .Deferred) {
					if !parser_expect(p, .Immediate, "expected DEFERRED or IMMEDIATE") {
						return
					}
				}
			}
		} else if p.current.kind == .Not && parser_peek_next(p).kind == .Deferrable {
			parser_advance(p)
			parser_advance(p)
			if parser_match(p, .Initially) {
				if !parser_match(p, .Deferred) {
					if !parser_expect(p, .Immediate, "expected DEFERRED or IMMEDIATE") {
						return
					}
				}
			}
		} else {
			break
		}
	}
	ok = !p.failed
	return
}

@(private, require_results)
parse_generated_body :: proc(p: ^Parser) -> (expr: Expr_Id, stored: bool, ok: bool) {
	if !parser_expect(p, .LParen, "expected '(' in generated column") {
		return
	}
	expr = parse_expr(p)
	if p.failed {
		return
	}
	if !parser_expect(p, .RParen, "expected ')' after generated expression") {
		return
	}
	if p.current.kind == .Ident && parser_text_eq_fold(p.current.text, "stored") {
		parser_advance(p)
		stored = true
	} else if parser_match(p, .Virtual) {
		stored = false
	}
	ok = true
	return
}

@(private, require_results)
parse_generated_column :: proc(p: ^Parser, col: ^Column_Def) -> bool {
	if !parser_expect(p, .As, "expected AS in generated column") {
		return false
	}
	expr, stored, ok := parse_generated_body(p)
	if !ok {
		return false
	}
	col.generated = true
	col.generated_expr = expr
	col.generated_stored = stored
	return true
}

@(private, require_results)
parse_column_constraints :: proc(p: ^Parser, col: ^Column_Def) -> bool {
	for !p.failed {
		if p.current.kind == .Comma || p.current.kind == .RParen || p.current.kind == .EOF {
			return true
		}
		if p.current.kind == .Invalid {
			parser_fail(p, .Syntax_Error, "invalid token in column definition")
			return false
		}
		if parser_match(p, .Constraint) {
			if _, ok := parse_ident(p); !ok {
				return false
			}
		} else if parser_match(p, .Primary) {
			if !parser_expect(p, .Key, "expected KEY after PRIMARY") {
				return false
			}
			col.primary_key = true
			if parser_match(p, .Desc) {
			} else {
				_ = parser_match(p, .Asc)
			}
			if !parse_optional_on_conflict(p) {
				return false
			}
			if parser_match(p, .Autoincrement) {
				col.auto_increment = true
			}
		} else if parser_match(p, .Not) {
			if !parser_expect(p, .Null, "expected NULL after NOT") {
				return false
			}
			col.not_null = true
			if !parse_optional_on_conflict(p) {
				return false
			}
		} else if parser_match(p, .Null) {
		} else if parser_match(p, .Unique) {
			col.unique = true
			if !parse_optional_on_conflict(p) {
				return false
			}
		} else if parser_match(p, .Check) {
			if !parser_expect(p, .LParen, "expected '(' after CHECK") {
				return false
			}
			expr := parse_expr(p)
			if p.failed {
				return false
			}
			if !parser_expect(p, .RParen, "expected ')' after CHECK") {
				return false
			}
			if !col.has_check {
				col.has_check = true
				col.check_expr = expr
			}
		} else if parser_match(p, .Default) {
			expr := parse_expr(p)
			if p.failed {
				return false
			}
			col.has_default = true
			col.default_expr = expr
		} else if parser_match(p, .Collate) {
			name, ok := parse_ident(p)
			if !ok {
				return false
			}
			col.collation = name
		} else if parser_match(p, .References) {
			ref_table, rs, rc, on_del, on_upd, ok := parse_reference_clause(p)
			if !ok {
				return false
			}
			col.ref_table = ref_table
			col.ref_col_start = rs
			col.ref_col_count = rc
			col.on_delete = on_del
			col.on_update = on_upd
		} else if parser_match(p, .Generated) {
			_ = parser_match(p, .Always)
			if !parse_generated_column(p, col) {
				return false
			}
		} else if parser_match(p, .As) {
			if !parse_generated_column(p, col) {
				return false
			}
		} else {
			parser_fail(p, .Syntax_Error, "unexpected token in column definition")
			return false
		}
	}
	return !p.failed
}

@(private, require_results)
parse_column_def :: proc(p: ^Parser) -> (col: Column_Def, ok: bool) {
	col = Column_Def{
		default_expr = EXPR_NONE,
		check_expr = EXPR_NONE,
		generated_expr = EXPR_NONE,
	}
	name, name_ok := parse_ident(p)
	if !name_ok {
		return
	}
	col.name = name
	type_name, type_ok := parse_column_type(p)
	if !type_ok {
		return
	}
	col.type_name = type_name
	if !parse_column_constraints(p, &col) {
		return
	}
	ok = true
	return
}

@(private, require_results)
parse_paren_constraint_names :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	if !parser_expect(p, .LParen, "expected '(' before constraint columns") {
		return 0, 0, false
	}
	names := make([dynamic]string, 0, 4, p.ast.allocator)
	defer delete(names)
	for {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return 0, 0, false
		}
		append(&names, name)
		if parser_match(p, .Collate) {
			if _, coll_ok := parse_ident(p); !coll_ok {
				return 0, 0, false
			}
		}
		if parser_match(p, .Desc) {
		} else {
			_ = parser_match(p, .Asc)
		}
		if !parser_match(p, .Comma) {
			break
		}
	}
	if !parser_expect(p, .RParen, "expected ')' after constraint columns") {
		return 0, 0, false
	}
	start = len(p.ast.names)
	for name in names {
		append(&p.ast.names, name)
	}
	return start, len(names), true
}

@(private, require_results)
parse_table_constraint :: proc(p: ^Parser) -> (tc: Table_Constraint, ok: bool) {
	tc = Table_Constraint{check_expr = EXPR_NONE}
	if parser_match(p, .Constraint) {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return
		}
		tc.name = name
	}
	if parser_match(p, .Primary) {
		if !parser_expect(p, .Key, "expected KEY after PRIMARY") {
			return
		}
		cs, cc, col_ok := parse_paren_constraint_names(p)
		if !col_ok {
			return
		}
		tc.kind = .Primary_Key
		tc.col_start = cs
		tc.col_count = cc
		if !parse_optional_on_conflict(p) {
			return
		}
	} else if parser_match(p, .Unique) {
		cs, cc, col_ok := parse_paren_constraint_names(p)
		if !col_ok {
			return
		}
		tc.kind = .Unique
		tc.col_start = cs
		tc.col_count = cc
		if !parse_optional_on_conflict(p) {
			return
		}
	} else if parser_match(p, .Check) {
		if !parser_expect(p, .LParen, "expected '(' after CHECK") {
			return
		}
		expr := parse_expr(p)
		if p.failed {
			return
		}
		if !parser_expect(p, .RParen, "expected ')' after CHECK") {
			return
		}
		tc.kind = .Check
		tc.check_expr = expr
	} else if parser_match(p, .Foreign) {
		if !parser_expect(p, .Key, "expected KEY after FOREIGN") {
			return
		}
		cs, cc, col_ok := parse_paren_constraint_names(p)
		if !col_ok {
			return
		}
		if !parser_expect(p, .References, "expected REFERENCES in foreign key") {
			return
		}
		ref_table, rs, rc, on_del, on_upd, ref_ok := parse_reference_clause(p)
		if !ref_ok {
			return
		}
		tc.kind = .Foreign_Key
		tc.col_start = cs
		tc.col_count = cc
		tc.ref_table = ref_table
		tc.ref_col_start = rs
		tc.ref_col_count = rc
		tc.on_delete = on_del
		tc.on_update = on_upd
	} else {
		parser_fail(p, .Syntax_Error, "expected table constraint")
		return
	}
	ok = true
	return
}

@(private, require_results)
parse_if_not_exists :: proc(p: ^Parser) -> (flag: bool, ok: bool) {
	if !parser_match(p, .If) {
		return false, true
	}
	if !parser_expect(p, .Not, "expected NOT after IF") {
		return false, false
	}
	if !parser_expect(p, .Exists, "expected EXISTS after IF NOT") {
		return false, false
	}
	return true, true
}

@(private, require_results)
parse_create_table_after :: proc(p: ^Parser, temporary: bool) -> Stmt_Id {
	stmt := Create_Table_Stmt{temporary = temporary, as_select = STMT_NONE}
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
	if parser_match(p, .As) {
		body := parse_select_query(p)
		if p.failed {
			return STMT_NONE
		}
		stmt.as_select = body
		return ast_add_stmt(p.ast, Ast_Stmt{kind = .Create_Table, data = stmt})
	}
	if !parser_expect(p, .LParen, "expected '(' after CREATE TABLE name") {
		return STMT_NONE
	}
	cols := make([dynamic]Column_Def, 0, 8, p.ast.allocator)
	defer delete(cols)
	constraints := make([dynamic]Table_Constraint, 0, 4, p.ast.allocator)
	defer delete(constraints)
	for !p.failed {
		#partial switch p.current.kind {
		case .Constraint, .Primary, .Unique, .Check, .Foreign:
			tc, tc_ok := parse_table_constraint(p)
			if !tc_ok {
				return STMT_NONE
			}
			append(&constraints, tc)
		case:
			col, col_ok := parse_column_def(p)
			if !col_ok {
				return STMT_NONE
			}
			append(&cols, col)
		}
		if !parser_match(p, .Comma) {
			break
		}
	}
	if !parser_expect(p, .RParen, "expected ')' after CREATE TABLE columns") {
		return STMT_NONE
	}
	for {
		if parser_match(p, .Without) {
			if p.current.kind != .Ident || !parser_text_eq_fold(p.current.text, "rowid") {
				parser_fail(p, .Syntax_Error, "expected ROWID after WITHOUT")
				return STMT_NONE
			}
			parser_advance(p)
			stmt.without_rowid = true
		} else if p.current.kind == .Ident && parser_text_eq_fold(p.current.text, "strict") {
			parser_advance(p)
			stmt.strict = true
		} else {
			break
		}
		if !parser_match(p, .Comma) {
			break
		}
	}
	stmt.column_start = len(p.ast.columns)
	for col in cols {
		append(&p.ast.columns, col)
	}
	stmt.column_count = len(cols)
	stmt.constraint_start = len(p.ast.table_constraints)
	for tc in constraints {
		append(&p.ast.table_constraints, tc)
	}
	stmt.constraint_count = len(constraints)
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Create_Table, data = stmt})
}
