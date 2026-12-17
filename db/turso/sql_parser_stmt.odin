// SELECT, WITH, result-column, FROM/join and ORDER BY parsing.
package turso

@(private, require_results)
stmt_select_mut :: proc(ast: ^AST, id: Stmt_Id) -> ^Select_Stmt {
	stmt := ast_stmt(ast, id)
	if stmt == nil || stmt.kind != .Select {
		return nil
	}
	#partial switch &sel in stmt.data {
	case Select_Stmt:
		return &sel
	}
	return nil
}

@(private, require_results)
parse_with_clause :: proc(p: ^Parser) -> (start, count: int, recursive, ok: bool) {
	if !parser_expect(p, .With, "expected WITH") {
		return 0, 0, false, false
	}
	recursive = parser_match(p, .Recursive)
	ctes := make([dynamic]CTE, 0, 4, p.ast.allocator)
	defer delete(ctes)
	for {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return 0, 0, false, false
		}
		cte := CTE{name = name}
		if parser_match(p, .LParen) {
			cs, cc, cok := parse_name_list(p)
			if !cok {
				return 0, 0, false, false
			}
			if !parser_expect(p, .RParen, "expected ')' after CTE column list") {
				return 0, 0, false, false
			}
			cte.column_start = cs
			cte.column_count = cc
		}
		if !parser_expect(p, .As, "expected AS in WITH clause") {
			return 0, 0, false, false
		}
		if parser_match(p, .Not) {
			if !parser_expect(p, .Materialized, "expected MATERIALIZED after NOT") {
				return 0, 0, false, false
			}
			cte.materialized = .Not_Materialized
		} else if parser_match(p, .Materialized) {
			cte.materialized = .Materialized
		}
		if !parser_expect(p, .LParen, "expected '(' before CTE query") {
			return 0, 0, false, false
		}
		body := parse_select_query(p)
		if p.failed {
			return 0, 0, false, false
		}
		if !parser_expect(p, .RParen, "expected ')' after CTE query") {
			return 0, 0, false, false
		}
		cte.select_stmt = body
		append(&ctes, cte)
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.ctes)
	for cte in ctes {
		append(&p.ast.ctes, cte)
	}
	return start, len(ctes), recursive, true
}

@(private, require_results)
parse_select_query :: proc(p: ^Parser) -> Stmt_Id {
	if p.current.kind == .With {
		cte_start, cte_count, recursive, ok := parse_with_clause(p)
		if !ok {
			return STMT_NONE
		}
		if p.current.kind != .Select {
			parser_fail(p, .Syntax_Error, "expected SELECT after WITH clause")
			return STMT_NONE
		}
		return parse_select_stmt(p, cte_start, cte_count, recursive)
	}
	if p.current.kind != .Select {
		parser_fail(p, .Syntax_Error, "expected SELECT")
		return STMT_NONE
	}
	return parse_select_stmt(p, 0, 0, false)
}

@(private, require_results)
parse_select_stmt :: proc(
	p: ^Parser,
	cte_start, cte_count: int,
	cte_recursive: bool,
) -> Stmt_Id {
	if !parser_enter(p) {
		return STMT_NONE
	}
	defer parser_leave(p)
	first := parse_select_core(p, cte_start, cte_count, cte_recursive)
	if p.failed {
		return STMT_NONE
	}
	last := first
	for !p.failed {
		op := Compound_Op.None
		#partial switch p.current.kind {
		case .Union:
			op = .Union
		case .Intersect:
			op = .Intersect
		case .Except:
			op = .Except
		case:
			op = .None
		}
		if op == .None {
			break
		}
		parser_advance(p)
		all := false
		if op == .Union {
			if parser_match(p, .All) {
				all = true
			} else {
				_ = parser_match(p, .Distinct)
			}
		}
		next_id := parse_select_core(p, 0, 0, false)
		if p.failed {
			return STMT_NONE
		}
		prev := stmt_select_mut(p.ast, last)
		if prev == nil {
			parser_fail(p, .Syntax_Error, "internal select chain error")
			return STMT_NONE
		}
		prev.compound_op = op
		prev.compound_all = all
		prev.next_compound = next_id
		last = next_id
	}
	top := stmt_select_mut(p.ast, first)
	if top == nil {
		parser_fail(p, .Syntax_Error, "internal select error")
		return STMT_NONE
	}
	if p.current.kind == .Order {
		os, oc, o_ok := parse_order_by(p)
		if !o_ok {
			return STMT_NONE
		}
		top.order_start = os
		top.order_count = oc
	}
	if parser_match(p, .Limit) {
		limit_expr := parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
		if parser_match(p, .Comma) {
			second := parse_expr(p)
			if p.failed {
				return STMT_NONE
			}
			top.offset = limit_expr
			top.limit = second
		} else if parser_match(p, .Offset) {
			second := parse_expr(p)
			if p.failed {
				return STMT_NONE
			}
			top.limit = limit_expr
			top.offset = second
		} else {
			top.limit = limit_expr
		}
	}
	return first
}

@(private, require_results)
parse_select_core :: proc(
	p: ^Parser,
	cte_start, cte_count: int,
	cte_recursive: bool,
) -> Stmt_Id {
	if !parser_expect(p, .Select, "expected SELECT") {
		return STMT_NONE
	}
	sel := Select_Stmt{
		cte_start = cte_start,
		cte_count = cte_count,
		cte_recursive = cte_recursive,
		where_expr = EXPR_NONE,
		having = EXPR_NONE,
		next_compound = STMT_NONE,
		limit = EXPR_NONE,
		offset = EXPR_NONE,
	}
	if parser_match(p, .Distinct) {
		sel.distinct_mode = .Distinct
	} else if parser_match(p, .All) {
		sel.distinct_mode = .All
	}
	rs, rc, rok := parse_result_columns(p)
	if !rok {
		return STMT_NONE
	}
	sel.result_start = rs
	sel.result_count = rc
	if parser_match(p, .From) {
		fs, fc, fok := parse_from_clause(p)
		if !fok {
			return STMT_NONE
		}
		sel.from_start = fs
		sel.from_count = fc
	}
	if parser_match(p, .Where) {
		sel.where_expr = parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
	}
	if parser_match(p, .Group) {
		if !parser_expect(p, .By, "expected BY after GROUP") {
			return STMT_NONE
		}
		gs, gc, gok := parse_expr_list_commas(p)
		if !gok {
			return STMT_NONE
		}
		sel.group_start = gs
		sel.group_count = gc
	}
	if parser_match(p, .Having) {
		sel.having = parse_expr(p)
		if p.failed {
			return STMT_NONE
		}
	}
	return ast_add_stmt(p.ast, Ast_Stmt{kind = .Select, data = sel})
}

@(private, require_results)
parse_result_columns :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	cols := make([dynamic]Result_Column, 0, 8, p.ast.allocator)
	defer delete(cols)
	for {
		col := Result_Column{expr = EXPR_NONE}
		if parser_match(p, .Star) {
			col.star = true
		} else if parser_ident_kind_allowed(p.current.kind) &&
			parser_peek_next(p).kind == .Dot && parser_peek_second(p).kind == .Star {
			name, name_ok := parse_ident(p)
			if !name_ok {
				return 0, 0, false
			}
			parser_advance(p)
			parser_advance(p)
			col.star = true
			col.table_star = name
		} else {
			expr := parse_expr(p)
			if p.failed {
				return 0, 0, false
			}
			col.expr = expr
			if parser_match(p, .As) {
				alias, alias_ok := parse_ident(p)
				if !alias_ok {
					return 0, 0, false
				}
				col.alias = alias
			} else if p.current.kind == .Ident || p.current.kind == .Quoted_Ident {
				alias, alias_ok := parse_ident(p)
				if !alias_ok {
					return 0, 0, false
				}
				col.alias = alias
			}
		}
		append(&cols, col)
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.result_cols)
	for col in cols {
		append(&p.ast.result_cols, col)
	}
	return start, len(cols), true
}

@(private, require_results)
parse_order_by :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	if !parser_expect(p, .Order, "expected ORDER") {
		return 0, 0, false
	}
	if !parser_expect(p, .By, "expected BY after ORDER") {
		return 0, 0, false
	}
	terms := make([dynamic]Order_Term, 0, 4, p.ast.allocator)
	defer delete(terms)
	for {
		expr := parse_expr(p)
		if p.failed {
			return 0, 0, false
		}
		term := Order_Term{expr = expr}
		if parser_match(p, .Desc) {
			term.desc = true
		} else {
			_ = parser_match(p, .Asc)
		}
		if parser_match(p, .Nulls) {
			if parser_match(p, .First) {
				term.nulls = .First
			} else if parser_match(p, .Last) {
				term.nulls = .Last
			} else {
				parser_fail(p, .Syntax_Error, "expected FIRST or LAST after NULLS")
				return 0, 0, false
			}
		}
		append(&terms, term)
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.order_terms)
	for term in terms {
		append(&p.ast.order_terms, term)
	}
	return start, len(terms), true
}

@(private, require_results)
parse_join_modifier :: proc(p: ^Parser, natural: bool) -> (kind: Join_Kind, ok: bool) {
	#partial switch p.current.kind {
	case .Join:
		parser_advance(p)
		return .Inner, true
	case .Left:
		parser_advance(p)
		_ = parser_match(p, .Outer)
		if !parser_expect(p, .Join, "expected JOIN after LEFT") {
			return .First, false
		}
		return .Left, true
	case .Right:
		parser_advance(p)
		_ = parser_match(p, .Outer)
		if !parser_expect(p, .Join, "expected JOIN after RIGHT") {
			return .First, false
		}
		return .Right, true
	case .Full:
		parser_advance(p)
		_ = parser_match(p, .Outer)
		if !parser_expect(p, .Join, "expected JOIN after FULL") {
			return .First, false
		}
		return .Full, true
	case .Inner:
		parser_advance(p)
		if !parser_expect(p, .Join, "expected JOIN after INNER") {
			return .First, false
		}
		return .Inner, true
	case .Cross:
		parser_advance(p)
		if !parser_expect(p, .Join, "expected JOIN after CROSS") {
			return .First, false
		}
		return .Cross, true
	case:
		_ = natural
		return .First, false
	}
}

@(private, require_results)
parse_join_operator :: proc(p: ^Parser) -> (kind: Join_Kind, natural: bool, ok: bool) {
	if parser_match(p, .Comma) {
		return .Comma, false, true
	}
	natural = parser_match(p, .Natural)
	if natural {
		var_kind: Join_Kind
		var_ok: bool
		var_kind, var_ok = parse_join_modifier(p, true)
		return var_kind, true, var_ok
	}
	#partial switch p.current.kind {
	case .Join, .Left, .Right, .Full, .Inner, .Cross:
		var_kind: Join_Kind
		var_ok: bool
		var_kind, var_ok = parse_join_modifier(p, false)
		return var_kind, false, var_ok
	case:
		return .First, false, false
	}
}

@(private, require_results)
parse_table_source :: proc(p: ^Parser) -> (item: From_Item, ok: bool) {
	item = From_Item{join = .First, subquery = STMT_NONE, on_expr = EXPR_NONE}
	if parser_match(p, .LParen) {
		if p.current.kind != .Select && p.current.kind != .With {
			parser_fail(p, .Syntax_Error, "expected subquery in FROM parentheses")
			return item, false
		}
		stmt := parse_select_query(p)
		if p.failed {
			return item, false
		}
		if !parser_expect(p, .RParen, "expected ')' after FROM subquery") {
			return item, false
		}
		item.subquery = stmt
	} else {
		schema, table, name_ok := parse_qualified_name(p)
		if !name_ok {
			return item, false
		}
		item.schema = schema
		item.table = table
	}
	if parser_match(p, .As) {
		alias, alias_ok := parse_ident(p)
		if !alias_ok {
			return item, false
		}
		item.alias = alias
	} else if p.current.kind == .Ident || p.current.kind == .Quoted_Ident {
		alias, alias_ok := parse_ident(p)
		if !alias_ok {
			return item, false
		}
		item.alias = alias
	}
	return item, true
}

@(private, require_results)
parse_from_clause :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	items := make([dynamic]From_Item, 0, 4, p.ast.allocator)
	defer delete(items)
	first, first_ok := parse_table_source(p)
	if !first_ok {
		return 0, 0, false
	}
	append(&items, first)
	for !p.failed {
		join_kind, natural, is_join := parse_join_operator(p)
		if !is_join {
			break
		}
		item, item_ok := parse_table_source(p)
		if !item_ok {
			return 0, 0, false
		}
		item.join = join_kind
		item.natural = natural
		if parser_match(p, .On) {
			item.on_expr = parse_expr(p)
			if p.failed {
				return 0, 0, false
			}
		} else if parser_match(p, .Using) {
			if !parser_expect(p, .LParen, "expected '(' after USING") {
				return 0, 0, false
			}
			us, uc, uok := parse_name_list(p)
			if !uok {
				return 0, 0, false
			}
			if !parser_expect(p, .RParen, "expected ')' after USING columns") {
				return 0, 0, false
			}
			item.using_start = us
			item.using_count = uc
		}
		append(&items, item)
	}
	if p.failed {
		return 0, 0, false
	}
	start = len(p.ast.from_items)
	for item in items {
		append(&p.ast.from_items, item)
	}
	return start, len(items), true
}
