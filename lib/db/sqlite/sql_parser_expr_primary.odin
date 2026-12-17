// Primary expression forms: names, subqueries, CASE, CAST and calls.
package sqlite

import "core:strings"

@(private, require_results)
parse_ident_primary :: proc(p: ^Parser) -> Expr_Id {
	tok := p.current
	if tok.kind == .Ident {
		is_true := parser_text_eq_fold(tok.text, "true")
		is_false := parser_text_eq_fold(tok.text, "false")
		if is_true || is_false {
			next := parser_peek_next(p)
			if next.kind != .Dot && next.kind != .LParen {
				parser_advance(p)
				return expr_make_pool(p, Expr{
					kind = .Literal,
					data = Literal_Expr{kind = .Bool, bool_val = is_true},
				})
			}
		}
	}
	parts: [4]string
	count := 0
	for {
		if !parser_ident_kind_allowed(p.current.kind) {
			parser_fail(p, .Unexpected_Token, "expected identifier in expression")
			return EXPR_NONE
		}
		if count >= len(parts) {
			parser_fail(p, .Syntax_Error, "too many name parts in expression")
			return EXPR_NONE
		}
		name, ok := parse_ident(p)
		if !ok {
			return EXPR_NONE
		}
		parts[count] = name
		count += 1
		if !parser_match(p, .Dot) {
			break
		}
	}
	if p.current.kind == .LParen {
		if count == 1 {
			return parse_call_expr(p, "", parts[0])
		}
		if count == 2 {
			return parse_call_expr(p, parts[0], parts[1])
		}
		parser_fail(p, .Syntax_Error, "too many qualifiers in function call")
		return EXPR_NONE
	}
	switch count {
	case 1:
		return expr_make_pool(p, Expr{
			kind = .Column,
			data = Column_Expr{name = parts[0]},
		})
	case 2:
		return expr_make_pool(p, Expr{
			kind = .Column,
			data = Column_Expr{table = parts[0], name = parts[1]},
		})
	case 3:
		return expr_make_pool(p, Expr{
			kind = .Column,
			data = Column_Expr{schema = parts[0], table = parts[1], name = parts[2]},
		})
	case:
		parser_fail(p, .Syntax_Error, "invalid column reference")
		return EXPR_NONE
	}
}

@(private, require_results)
parse_paren_expr :: proc(p: ^Parser) -> Expr_Id {
	parser_advance(p)
	if p.current.kind == .Select || p.current.kind == .With {
		stmt := parse_select_query(p)
		if p.failed {
			return EXPR_NONE
		}
		if !parser_expect(p, .RParen, "expected ')' after subquery") {
			return EXPR_NONE
		}
		return expr_make_pool(p, Expr{kind = .Subquery, data = Subquery_Expr{stmt = stmt}})
	}
	first := parse_expr(p)
	if p.failed {
		return EXPR_NONE
	}
	if !parser_match(p, .Comma) {
		if !parser_expect(p, .RParen, "expected ')'") {
			return EXPR_NONE
		}
		return first
	}
	ids := make([dynamic]Expr_Id, 0, 4, p.ast.allocator)
	defer delete(ids)
	append(&ids, first)
	for {
		id := parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
		append(&ids, id)
		if !parser_match(p, .Comma) {
			break
		}
	}
	if !parser_expect(p, .RParen, "expected ')' after row value") {
		return EXPR_NONE
	}
	start := len(p.ast.expr_lists)
	for id in ids {
		append(&p.ast.expr_lists, id)
	}
	return expr_make_pool(p, Expr{
		kind = .Row,
		data = Row_Expr{start = start, count = len(ids)},
	})
}

@(private, require_results)
parse_case_expr :: proc(p: ^Parser) -> Expr_Id {
	parser_advance(p)
	base := EXPR_NONE
	if p.current.kind != .When {
		base = parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
	}
	pairs := make([dynamic]Expr_Id, 0, 4, p.ast.allocator)
	defer delete(pairs)
	when_count := 0
	for parser_match(p, .When) {
		when_expr := parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
		if !parser_expect(p, .Then, "expected THEN in CASE expression") {
			return EXPR_NONE
		}
		then_expr := parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
		append(&pairs, when_expr)
		append(&pairs, then_expr)
		when_count += 1
	}
	if when_count == 0 {
		parser_fail(p, .Syntax_Error, "CASE requires at least one WHEN")
		return EXPR_NONE
	}
	else_expr := EXPR_NONE
	if parser_match(p, .Else) {
		else_expr = parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
	}
	if !parser_expect(p, .End, "expected END in CASE expression") {
		return EXPR_NONE
	}
	start := len(p.ast.expr_lists)
	for id in pairs {
		append(&p.ast.expr_lists, id)
	}
	return expr_make_pool(p, Expr{
		kind = .Case,
		data = Case_Expr{
			base = base,
			else_expr = else_expr,
			when_start = start,
			when_count = when_count,
		},
	})
}

@(private, require_results)
parse_cast_expr :: proc(p: ^Parser) -> Expr_Id {
	parser_advance(p)
	if !parser_expect(p, .LParen, "expected '(' after CAST") {
		return EXPR_NONE
	}
	operand := parse_expr(p)
	if p.failed {
		return EXPR_NONE
	}
	if !parser_expect(p, .As, "expected AS in CAST") {
		return EXPR_NONE
	}
	type_start := p.current.pos
	last_tok: Token
	has_type := false
	depth := 0
	for p.current.kind != .EOF {
		if p.current.kind == .RParen && depth == 0 {
			break
		}
		if p.current.kind == .LParen {
			depth += 1
		} else if p.current.kind == .RParen {
			depth -= 1
		}
		last_tok = p.current
		has_type = true
		parser_advance(p)
	}
	if !has_type {
		parser_fail(p, .Syntax_Error, "expected a type name in CAST")
		return EXPR_NONE
	}
	type_end := token_end_pos(last_tok)
	type_name := strings.trim_space(p.sql[type_start:type_end])
	if !parser_expect(p, .RParen, "expected ')' after CAST type") {
		return EXPR_NONE
	}
	return expr_make_pool(p, Expr{
		kind = .Cast,
		data = Cast_Expr{operand = operand, type_name = type_name},
	})
}

@(private, require_results)
parse_exists_expr :: proc(p: ^Parser) -> Expr_Id {
	parser_advance(p)
	if !parser_expect(p, .LParen, "expected '(' after EXISTS") {
		return EXPR_NONE
	}
	stmt := parse_select_query(p)
	if p.failed {
		return EXPR_NONE
	}
	if !parser_expect(p, .RParen, "expected ')' after EXISTS subquery") {
		return EXPR_NONE
	}
	return expr_make_pool(p, Expr{kind = .Exists, data = Exists_Expr{stmt = stmt}})
}

@(private, require_results)
parse_call_expr :: proc(p: ^Parser, schema, name: string) -> Expr_Id {
	parser_advance(p)
	arg_start := len(p.ast.expr_lists)
	arg_count := 0
	distinct_mode := false
	star := false
	if p.current.kind == .Star && parser_peek_next(p).kind == .RParen {
		parser_advance(p)
		parser_advance(p)
		star = true
	} else if parser_match(p, .RParen) {
	} else {
		if parser_match(p, .Distinct) {
			distinct_mode = true
		}
		start, count, ok := parse_expr_list_commas(p)
		if !ok {
			return EXPR_NONE
		}
		arg_start = start
		arg_count = count
		if !parser_expect(p, .RParen, "expected ')' after function arguments") {
			return EXPR_NONE
		}
	}
	filter := EXPR_NONE
	if parser_match(p, .Filter) {
		if !parser_expect(p, .LParen, "expected '(' after FILTER") {
			return EXPR_NONE
		}
		if !parser_expect(p, .Where, "expected WHERE in FILTER") {
			return EXPR_NONE
		}
		filter = parse_expr(p)
		if p.failed {
			return EXPR_NONE
		}
		if !parser_expect(p, .RParen, "expected ')' after FILTER") {
			return EXPR_NONE
		}
	}
	over_index := -1
	if parser_match(p, .Over) {
		spec: Window_Spec
		if parser_match(p, .LParen) {
			ok: bool
			spec, ok = parse_window_spec(p)
			if !ok {
				return EXPR_NONE
			}
			if !parser_expect(p, .RParen, "expected ')' after OVER clause") {
				return EXPR_NONE
			}
		} else {
			window_name, ok := parse_ident(p)
			if !ok {
				return EXPR_NONE
			}
			spec.name = window_name
		}
		over_index = len(p.ast.windows)
		append(&p.ast.windows, spec)
	}
	return expr_make_pool(p, Expr{
		kind = .Call,
		data = Call_Expr{
			schema = schema,
			name = name,
			arg_start = arg_start,
			arg_count = arg_count,
			distinct_mode = distinct_mode,
			star = star,
			filter = filter,
			over_index = over_index,
		},
	})
}

@(private, require_results)
parse_window_bound :: proc(p: ^Parser) -> (bound: Window_Bound, ok: bool) {
	if parser_match(p, .Unbounded) {
		if parser_match(p, .Preceding) {
			bound.kind = .Unbounded_Preceding
			return bound, true
		}
		if parser_match(p, .Following) {
			bound.kind = .Unbounded_Following
			return bound, true
		}
		parser_fail(p, .Syntax_Error, "expected PRECEDING or FOLLOWING after UNBOUNDED")
		return bound, false
	}
	if parser_match(p, .Current) {
		if !parser_expect(p, .Row, "expected ROW after CURRENT") {
			return bound, false
		}
		bound.kind = .Current_Row
		return bound, true
	}
	expr := parse_expr(p)
	if p.failed {
		return bound, false
	}
	if parser_match(p, .Preceding) {
		bound.kind = .Preceding
	} else if parser_match(p, .Following) {
		bound.kind = .Following
	} else {
		parser_fail(p, .Syntax_Error, "expected PRECEDING or FOLLOWING in frame bound")
		return bound, false
	}
	bound.expr = expr
	return bound, true
}

@(private, require_results)
parse_window_spec :: proc(p: ^Parser) -> (spec: Window_Spec, ok: bool) {
	if parser_ident_kind_allowed(p.current.kind) {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return spec, false
		}
		spec.name = name
	}
	if parser_match(p, .Partition) {
		if !parser_expect(p, .By, "expected BY after PARTITION") {
			return spec, false
		}
		start, count, list_ok := parse_expr_list_commas(p)
		if !list_ok {
			return spec, false
		}
		spec.partition_start = start
		spec.partition_count = count
	}
	if p.current.kind == .Order {
		order_start, order_count, order_ok := parse_order_by(p)
		if !order_ok {
			return spec, false
		}
		spec.order_start = order_start
		spec.order_count = order_count
	}
	if p.current.kind == .Rows || p.current.kind == .Range || p.current.kind == .Groups {
		#partial switch p.current.kind {
		case .Rows:
			spec.frame_kind = .Rows
		case .Range:
			spec.frame_kind = .Range
		case .Groups:
			spec.frame_kind = .Groups
		case:
		}
		parser_advance(p)
		spec.has_frame = true
		if parser_match(p, .Between) {
			start_bound, start_ok := parse_window_bound(p)
			if !start_ok {
				return spec, false
			}
			if !parser_expect(p, .And, "expected AND in window frame") {
				return spec, false
			}
			end_bound, end_ok := parse_window_bound(p)
			if !end_ok {
				return spec, false
			}
			spec.frame_start = start_bound
			spec.frame_end = end_bound
		} else {
			start_bound, start_ok := parse_window_bound(p)
			if !start_ok {
				return spec, false
			}
			spec.frame_start = start_bound
			spec.frame_end = Window_Bound{kind = .Current_Row, expr = EXPR_NONE}
		}
	}
	return spec, true
}
