// Pratt expression parser for SQLite SQL.
package sqlite

@(private)
PREC_OR :: 1
@(private)
PREC_AND :: 2
@(private)
PREC_NOT :: 3
@(private)
PREC_COMPARE :: 4
@(private)
PREC_REL :: 5
@(private)
PREC_BIT :: 7
@(private)
PREC_ADD :: 8
@(private)
PREC_MUL :: 9
@(private)
PREC_CONCAT :: 10
@(private)
PREC_COLLATE :: 11
@(private)
PREC_UNARY :: 12

@(private, require_results)
expr_make_pool :: proc(p: ^Parser, expr: Expr) -> Expr_Id {
	return ast_add_expr(p.ast, expr)
}

// parse_expr parses one full SQLite expression.
@(private, require_results)
parse_expr :: proc(p: ^Parser) -> Expr_Id {
	return parse_expr_prec(p, PREC_OR)
}

@(private, require_results)
parse_expr_prec :: proc(p: ^Parser, min_prec: int) -> Expr_Id {
	if !parser_enter(p) {
		return EXPR_NONE
	}
	defer parser_leave(p)
	if p.failed {
		return EXPR_NONE
	}
	left := parse_prefix(p)
	if p.failed || left == EXPR_NONE {
		return left
	}
	for !p.failed {
		prec := parse_infix_precedence(p)
		if prec == 0 || prec < min_prec {
			break
		}
		left = parse_infix(p, left, prec)
	}
	return left
}

@(private, require_results)
parse_infix_precedence :: proc(p: ^Parser) -> int {
	#partial switch p.current.kind {
	case .Or:
		return PREC_OR
	case .And:
		return PREC_AND
	case .Eq, .Eq_Eq, .Not_Eq, .Not_Eq_Alt, .Is, .Isnull, .Notnull,
		.In, .Between, .Like, .Glob, .Match, .Regexp:
		return PREC_COMPARE
	case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
		return PREC_REL
	case .Bit_And, .Bit_Or, .Shift_Left, .Shift_Right:
		return PREC_BIT
	case .Plus, .Minus:
		return PREC_ADD
	case .Star, .Slash, .Percent:
		return PREC_MUL
	case .Concat, .Arrow, .Arrow_Arrow:
		return PREC_CONCAT
	case .Collate:
		return PREC_COLLATE
	case .Not:
		next := parser_peek_next(p)
		#partial switch next.kind {
		case .In, .Between, .Like, .Glob, .Match, .Regexp, .Null:
			return PREC_COMPARE
		case:
			return 0
		}
	case:
		return 0
	}
}

@(private, require_results)
parse_infix_binary_op :: proc(kind: Token_Kind) -> (Binary_Op, bool) {
	#partial switch kind {
	case .Or:
		return .Or, true
	case .And:
		return .And, true
	case .Eq, .Eq_Eq:
		return .Eq, true
	case .Not_Eq, .Not_Eq_Alt:
		return .Ne, true
	case .Lt:
		return .Lt, true
	case .Lt_Eq:
		return .Le, true
	case .Gt:
		return .Gt, true
	case .Gt_Eq:
		return .Ge, true
	case .Bit_And:
		return .Bit_And, true
	case .Bit_Or:
		return .Bit_Or, true
	case .Shift_Left:
		return .Shift_Left, true
	case .Shift_Right:
		return .Shift_Right, true
	case .Plus:
		return .Add, true
	case .Minus:
		return .Sub, true
	case .Star:
		return .Mul, true
	case .Slash:
		return .Div, true
	case .Percent:
		return .Mod, true
	case .Concat:
		return .Concat, true
	case .Arrow:
		return .Arrow, true
	case .Arrow_Arrow:
		return .Arrow_Arrow, true
	case:
		return .Add, false
	}
}

@(private, require_results)
parse_like_op :: proc(kind: Token_Kind) -> Like_Op {
	#partial switch kind {
	case .Glob:
		return .Glob
	case .Match:
		return .Match
	case .Regexp:
		return .Regexp
	case:
		return .Like
	}
}

@(private, require_results)
parse_infix :: proc(p: ^Parser, left: Expr_Id, prec: int) -> Expr_Id {
	kind := p.current.kind
	if kind == .Collate {
		parser_advance(p)
		collation, ok := parse_ident(p)
		if !ok {
			return EXPR_NONE
		}
		return expr_make_pool(p, Expr{
			kind = .Collate,
			data = Collate_Expr{operand = left, collation = collation},
		})
	}
	if kind == .Is {
		return parse_infix_is(p, left, prec)
	}
	if kind == .Isnull || kind == .Notnull {
		parser_advance(p)
		return expr_make_pool(p, Expr{
			kind = .Is,
			data = Is_Expr{operand = left, rhs = EXPR_NONE, negated = kind == .Notnull},
		})
	}
	if kind == .Not {
		return parse_infix_not(p, left, prec)
	}
	if kind == .In || kind == .Between || kind == .Like || kind == .Glob ||
		kind == .Match || kind == .Regexp {
		parser_advance(p)
		if kind == .In {
			return parse_in_body(p, left, false)
		}
		if kind == .Between {
			return parse_between_body(p, left, false)
		}
		return parse_like_body(p, left, false, parse_like_op(kind), prec)
	}
	op, ok := parse_infix_binary_op(kind)
	if !ok {
		parser_fail(p, .Unexpected_Token, "unexpected operator in expression")
		return EXPR_NONE
	}
	parser_advance(p)
	right := parse_expr_prec(p, prec + 1)
	if p.failed {
		return EXPR_NONE
	}
	return expr_make_pool(p, Expr{
		kind = .Binary,
		data = Binary_Expr{op = op, left = left, right = right},
	})
}

@(private, require_results)
parse_infix_is :: proc(p: ^Parser, left: Expr_Id, prec: int) -> Expr_Id {
	parser_advance(p)
	negated := false
	if parser_match(p, .Not) {
		negated = true
	}
	if parser_match(p, .Distinct) {
		negated = !negated
		if !parser_expect(p, .From, "expected FROM after DISTINCT") {
			return EXPR_NONE
		}
	}
	rhs := EXPR_NONE
	if !parser_match(p, .Null) {
		rhs = parse_expr_prec(p, prec + 1)
		if p.failed {
			return EXPR_NONE
		}
	}
	return expr_make_pool(p, Expr{
		kind = .Is,
		data = Is_Expr{operand = left, rhs = rhs, negated = negated},
	})
}

@(private, require_results)
parse_infix_not :: proc(p: ^Parser, left: Expr_Id, prec: int) -> Expr_Id {
	parser_advance(p)
	next := p.current.kind
	if next == .Null {
		parser_advance(p)
		return expr_make_pool(p, Expr{
			kind = .Is,
			data = Is_Expr{operand = left, rhs = EXPR_NONE, negated = true},
		})
	}
	#partial switch next {
	case .In:
		parser_advance(p)
		return parse_in_body(p, left, true)
	case .Between:
		parser_advance(p)
		return parse_between_body(p, left, true)
	case .Like, .Glob, .Match, .Regexp:
		parser_advance(p)
		return parse_like_body(p, left, true, parse_like_op(next), prec)
	case:
		parser_fail(p, .Unexpected_Token, "expected IN, BETWEEN, LIKE or NULL after NOT")
		return EXPR_NONE
	}
}

@(private, require_results)
parse_expr_list_commas :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	ids := make([dynamic]Expr_Id, 0, 4, p.ast.allocator)
	defer delete(ids)
	for {
		id := parse_expr(p)
		if p.failed {
			return 0, 0, false
		}
		append(&ids, id)
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.expr_lists)
	for id in ids {
		append(&p.ast.expr_lists, id)
	}
	return start, len(ids), true
}

@(private, require_results)
parse_in_body :: proc(p: ^Parser, left: Expr_Id, negated: bool) -> Expr_Id {
	in_expr := In_Expr{operand = left, negated = negated}
	if !parser_match(p, .LParen) {
		_, name, ok := parse_qualified_name(p)
		if !ok {
			return EXPR_NONE
		}
		in_expr.table_name = name
		return expr_make_pool(p, Expr{kind = .In, data = in_expr})
	}
	if p.current.kind == .Select || p.current.kind == .With {
		stmt := parse_select_query(p)
		if p.failed {
			return EXPR_NONE
		}
		if !parser_expect(p, .RParen, "expected ')' after IN subquery") {
			return EXPR_NONE
		}
		in_expr.subquery = stmt
		return expr_make_pool(p, Expr{kind = .In, data = in_expr})
	}
	in_expr.has_list = true
	if parser_match(p, .RParen) {
		in_expr.list_start = len(p.ast.expr_lists)
		in_expr.list_count = 0
		return expr_make_pool(p, Expr{kind = .In, data = in_expr})
	}
	start, count, ok := parse_expr_list_commas(p)
	if !ok {
		return EXPR_NONE
	}
	if !parser_expect(p, .RParen, "expected ')' after IN list") {
		return EXPR_NONE
	}
	in_expr.list_start = start
	in_expr.list_count = count
	return expr_make_pool(p, Expr{kind = .In, data = in_expr})
}

@(private, require_results)
parse_between_body :: proc(p: ^Parser, left: Expr_Id, negated: bool) -> Expr_Id {
	low := parse_expr_prec(p, PREC_COMPARE + 1)
	if p.failed {
		return EXPR_NONE
	}
	if !parser_expect(p, .And, "expected AND in BETWEEN expression") {
		return EXPR_NONE
	}
	high := parse_expr_prec(p, PREC_COMPARE + 1)
	if p.failed {
		return EXPR_NONE
	}
	return expr_make_pool(p, Expr{
		kind = .Between,
		data = Between_Expr{operand = left, low = low, high = high, negated = negated},
	})
}

@(private, require_results)
parse_like_body :: proc(
	p: ^Parser,
	left: Expr_Id,
	negated: bool,
	op: Like_Op,
	prec: int,
) -> Expr_Id {
	pattern := parse_expr_prec(p, prec + 1)
	if p.failed {
		return EXPR_NONE
	}
	escape := EXPR_NONE
	if parser_match(p, .Escape) {
		escape = parse_expr_prec(p, PREC_BIT)
		if p.failed {
			return EXPR_NONE
		}
	}
	return expr_make_pool(p, Expr{
		kind = .Like,
		data = Like_Expr{
			operand = left,
			pattern = pattern,
			escape = escape,
			negated = negated,
			op = op,
		},
	})
}

@(private, require_results)
parse_prefix :: proc(p: ^Parser) -> Expr_Id {
	kind := p.current.kind
	if kind == .Minus || kind == .Plus || kind == .Bit_Not || kind == .Not {
		parser_advance(p)
		op := Unary_Op.Pos
		min_prec := PREC_UNARY
		#partial switch kind {
		case .Minus:
			op = .Neg
		case .Plus:
			op = .Pos
		case .Bit_Not:
			op = .Bit_Not
		case .Not:
			op = .Not
			min_prec = PREC_NOT
		case:
		}
		operand := parse_expr_prec(p, min_prec)
		if p.failed {
			return EXPR_NONE
		}
		return expr_make_pool(p, Expr{
			kind = .Unary,
			data = Unary_Expr{op = op, operand = operand},
		})
	}
	return parse_primary(p)
}

@(private, require_results)
parse_int_or_float_literal :: proc(p: ^Parser) -> Expr_Id {
	tok := p.current
	parser_advance(p)
	if tok.kind == .Float_Lit {
		value, ok := parse_literal_float(tok.text)
		if !ok {
			parser_fail(p, .Syntax_Error, "invalid floating literal")
			return EXPR_NONE
		}
		return expr_make_pool(p, Expr{
			kind = .Literal,
			data = Literal_Expr{kind = .Float, float_val = value},
		})
	}
	value, ok := parse_literal_int(tok.text)
	if ok {
		return expr_make_pool(p, Expr{
			kind = .Literal,
			data = Literal_Expr{kind = .Int, int_val = value},
		})
	}
	is_hex := len(tok.text) > 2 && tok.text[0] == '0' && (tok.text[1] == 'x' || tok.text[1] == 'X')
	if !is_hex {
		float_value, fok := parse_literal_float(tok.text)
		if fok {
			return expr_make_pool(p, Expr{
				kind = .Literal,
				data = Literal_Expr{kind = .Float, float_val = float_value},
			})
		}
	}
	parser_fail(p, .Syntax_Error, "integer literal out of range")
	return EXPR_NONE
}

@(private, require_results)
parse_primary_literal :: proc(p: ^Parser) -> Expr_Id {
	kind := p.current.kind
	if kind == .Int_Lit || kind == .Float_Lit {
		return parse_int_or_float_literal(p)
	}
	tok := p.current
	parser_advance(p)
	#partial switch kind {
	case .Null:
		return expr_make_pool(p, Expr{
			kind = .Literal,
			data = Literal_Expr{kind = .Null},
		})
	case .String_Lit:
		text, ok := parser_decode_delimited(p, tok, '\'')
		if !ok {
			parser_oom(p)
			return EXPR_NONE
		}
		return expr_make_pool(p, Expr{
			kind = .Literal,
			data = Literal_Expr{kind = .String, text = text},
		})
	case .Blob_Lit:
		return expr_make_pool(p, Expr{
			kind = .Literal,
			data = Literal_Expr{kind = .Blob, text = tok.text},
		})
	case .Param:
		return expr_make_pool(p, Expr{kind = .Param, data = Param_Expr{text = tok.text}})
	case .Current_Date, .Current_Time, .Current_Timestamp:
		return expr_make_pool(p, Expr{
			kind = .Column,
			data = Column_Expr{name = tok.text},
		})
	case:
		return EXPR_NONE
	}
}

@(private, require_results)
parse_primary :: proc(p: ^Parser) -> Expr_Id {
	#partial switch p.current.kind {
	case .Null, .Int_Lit, .Float_Lit, .String_Lit, .Blob_Lit, .Param,
		.Current_Date, .Current_Time, .Current_Timestamp:
		if p.current.kind == .Null || p.current.kind == .String_Lit ||
			p.current.kind == .Blob_Lit || p.current.kind == .Param ||
			p.current.kind == .Current_Date || p.current.kind == .Current_Time ||
			p.current.kind == .Current_Timestamp {
			return parse_primary_literal(p)
		}
		return parse_int_or_float_literal(p)
	case .Case:
		return parse_case_expr(p)
	case .Cast:
		return parse_cast_expr(p)
	case .Exists:
		return parse_exists_expr(p)
	case .LParen:
		return parse_paren_expr(p)
	case .Ident, .Quoted_Ident:
		return parse_ident_primary(p)
	case .Invalid:
		parser_fail(p, .Unexpected_Token, "invalid token in expression")
		return EXPR_NONE
	case:
		if parser_ident_kind_allowed(p.current.kind) {
			return parse_ident_primary(p)
		}
		parser_fail(p, .Unexpected_Token, "expected expression")
		return EXPR_NONE
	}
}

