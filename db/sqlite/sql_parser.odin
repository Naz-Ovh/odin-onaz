// Recursive-descent SQL parser core: tokens, errors and statement dispatch.
package sqlite

import "core:strconv"

// Parse_Error describes the first SQL syntax or lexer failure.
Parse_Error :: struct {
	err:     Error,
	pos:     int,
	line:    int,
	col:     int,
	message: string,
}

// MAX_PARSE_DEPTH bounds parser recursion so hostile nesting cannot overflow.
MAX_PARSE_DEPTH :: 128

@(private)
Parser :: struct {
	lexer:       Lexer,
	sql:         string,
	ast:         ^AST,
	current:     Token,
	prev:        Token,
	has_prev:    bool,
	current_err: Error,
	failed:      bool,
	error:       Parse_Error,
	depth:       int,
}

@(private)
parser_fail :: proc(p: ^Parser, fallback: Error, message: string) {
	if p.failed {
		return
	}
	err := fallback
	if p.current.kind == .Invalid && p.current_err != .None {
		err = p.current_err
	}
	p.error = Parse_Error{
		err = err,
		pos = p.current.pos,
		line = p.current.line,
		col = p.current.col,
		message = message,
	}
	p.failed = true
}

@(private)
parser_oom :: proc(p: ^Parser) {
	parser_fail(p, .Out_Of_Memory, "out of memory while parsing SQL")
}

@(private)
parser_advance :: proc(p: ^Parser) {
	p.prev = p.current
	p.has_prev = true
	p.current = lexer_next(&p.lexer)
	p.current_err = p.lexer.last_err
}

@(private, require_results)
parser_match :: proc(p: ^Parser, kind: Token_Kind) -> bool {
	if p.current.kind != kind {
		return false
	}
	parser_advance(p)
	return true
}

@(private, require_results)
parser_expect :: proc(p: ^Parser, kind: Token_Kind, message: string) -> bool {
	if p.current.kind != kind {
		parser_fail(p, .Unexpected_Token, message)
		return false
	}
	parser_advance(p)
	return true
}

@(private, require_results)
parser_peek_next :: proc(p: ^Parser) -> Token {
	return lexer_peek(&p.lexer)
}

@(private, require_results)
parser_peek_second :: proc(p: ^Parser) -> Token {
	tmp := p.lexer
	_ = lexer_next(&tmp)
	return lexer_next(&tmp)
}

@(private, require_results)
parser_enter :: proc(p: ^Parser) -> bool {
	if p.depth >= MAX_PARSE_DEPTH {
		parser_fail(p, .Nesting_Too_Deep, "SQL nesting is too deep")
		return false
	}
	p.depth += 1
	return true
}

@(private)
parser_leave :: proc(p: ^Parser) {
	if p.depth > 0 {
		p.depth -= 1
	}
}

@(private, require_results)
parser_text_eq_fold :: proc(a: string, lower_literal: string) -> bool {
	if len(a) != len(lower_literal) {
		return false
	}
	for i in 0 ..< len(a) {
		c := a[i]
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		if c != lower_literal[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
parser_ident_kind_allowed :: proc(kind: Token_Kind) -> bool {
	#partial switch kind {
	case .Ident, .Quoted_Ident:
		return true
	case .Abort, .Action, .After, .Analyze, .Asc, .Attach, .Before, .Begin,
		.By, .Cascade, .Cast, .Conflict, .Database, .Deferred, .Desc, .Detach,
		.Each, .End, .Exclusive, .Explain, .Fail, .For, .Ignore, .Immediate,
		.Initially, .Instead, .Like, .Match, .No, .Plan, .Query, .Key, .Of,
		.Offset, .Pragma, .Raise, .Recursive, .Release, .Replace, .Restrict,
		.Row, .Rollback, .Savepoint, .Temp, .Trigger, .Vacuum, .View, .Virtual,
		.With, .Without:
		return true
	case:
		return false
	}
}

@(private, require_results)
parser_decode_delimited :: proc(p: ^Parser, tok: Token, quote: u8) -> (string, bool) {
	if quote == '[' {
		return tok.text, true
	}
	has_escape := false
	for i := 0; i + 1 < len(tok.text); i += 1 {
		if tok.text[i] == quote && tok.text[i + 1] == quote {
			has_escape = true
			break
		}
	}
	if !has_escape {
		return tok.text, true
	}
	out_len := 0
	i := 0
	for i < len(tok.text) {
		if tok.text[i] == quote && i + 1 < len(tok.text) && tok.text[i + 1] == quote {
			out_len += 1
			i += 2
		} else {
			out_len += 1
			i += 1
		}
	}
	buf, err := make([]u8, out_len, p.ast.allocator)
	if err != nil {
		return "", false
	}
	o := 0
	i = 0
	for i < len(tok.text) {
		if tok.text[i] == quote && i + 1 < len(tok.text) && tok.text[i + 1] == quote {
			buf[o] = quote
			o += 1
			i += 2
		} else {
			buf[o] = tok.text[i]
			o += 1
			i += 1
		}
	}
	result := string(buf)
	append(&p.ast.owned_strings, result)
	return result, true
}

// parse_ident reads a SQLite identifier or fallback keyword into a slice.
@(private, require_results)
parse_ident :: proc(p: ^Parser) -> (name: string, ok: bool) {
	if !parser_ident_kind_allowed(p.current.kind) {
		parser_fail(p, .Unexpected_Token, "expected identifier")
		return "", false
	}
	tok := p.current
	parser_advance(p)
	if tok.kind == .Quoted_Ident {
		quote := u8('"')
		if tok.pos >= 0 && tok.pos < len(p.sql) {
			quote = p.sql[tok.pos]
		}
		decoded, decode_ok := parser_decode_delimited(p, tok, quote)
		if !decode_ok {
			parser_oom(p)
			return "", false
		}
		return decoded, true
	}
	return tok.text, true
}

@(private, require_results)
parse_qualified_name :: proc(p: ^Parser) -> (schema, name: string, ok: bool) {
	first, first_ok := parse_ident(p)
	if !first_ok {
		return "", "", false
	}
	if !parser_match(p, .Dot) {
		return "", first, true
	}
	second, second_ok := parse_ident(p)
	if !second_ok {
		return "", "", false
	}
	return first, second, true
}

@(private, require_results)
parse_name_list :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	names := make([dynamic]string, 0, 4, p.ast.allocator)
	defer delete(names)
	for {
		name, name_ok := parse_ident(p)
		if !name_ok {
			return 0, 0, false
		}
		append(&names, name)
		if !parser_match(p, .Comma) {
			break
		}
	}
	start = len(p.ast.names)
	for name in names {
		append(&p.ast.names, name)
	}
	return start, len(names), true
}

@(private, require_results)
parse_paren_name_list :: proc(p: ^Parser) -> (start, count: int, ok: bool) {
	if !parser_expect(p, .LParen, "expected '(' before name list") {
		return 0, 0, false
	}
	start, count, ok = parse_name_list(p)
	if !ok {
		return 0, 0, false
	}
	if !parser_expect(p, .RParen, "expected ')' after name list") {
		return 0, 0, false
	}
	return start, count, true
}

@(private, require_results)
token_end_pos :: proc(tok: Token) -> int {
	#partial switch tok.kind {
	case .String_Lit, .Quoted_Ident:
		return tok.pos + len(tok.text) + 2
	case .Blob_Lit:
		return tok.pos + len(tok.text) + 3
	case:
		return tok.pos + len(tok.text)
	}
}

@(private, require_results)
parse_literal_int :: proc(text: string) -> (i64, bool) {
	if len(text) == 0 {
		return 0, false
	}
	if len(text) > 2 && text[0] == '0' && (text[1] == 'x' || text[1] == 'X') {
		acc: u64 = 0
		for i in 2 ..< len(text) {
			c := text[i]
			d: u64
			switch {
			case c >= '0' && c <= '9':
				d = u64(c - '0')
			case c >= 'a' && c <= 'f':
				d = u64(c - 'a' + 10)
			case c >= 'A' && c <= 'F':
				d = u64(c - 'A' + 10)
			case:
				return 0, false
			}
			if acc > (max(u64) - d) / 16 {
				return 0, false
			}
			acc = acc * 16 + d
		}
		return i64(acc), true
	}
	acc: u64 = 0
	for i in 0 ..< len(text) {
		c := text[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if acc > (max(u64) - d) / 10 {
			return 0, false
		}
		acc = acc * 10 + d
		if acc > u64(max(i64)) {
			return 0, false
		}
	}
	return i64(acc), true
}

@(private, require_results)
parse_literal_float :: proc(text: string) -> (f64, bool) {
	value, ok := strconv.parse_f64(text)
	if !ok {
		return 0, false
	}
	return value, true
}

@(private, require_results)
parse_stmt :: proc(p: ^Parser) -> Stmt_Id {
	if !parser_enter(p) {
		return STMT_NONE
	}
	defer parser_leave(p)
	cte_start := 0
	cte_count := 0
	cte_recursive := false
	if p.current.kind == .With {
		ok: bool
		cte_start, cte_count, cte_recursive, ok = parse_with_clause(p)
		if !ok {
			return STMT_NONE
		}
			#partial switch p.current.kind {
		case .Select:
			return parse_select_stmt(p, cte_start, cte_count, cte_recursive)
		case .Insert, .Replace:
			return parse_insert_stmt(p, cte_start, cte_count, cte_recursive)
		case .Update:
			return parse_update_stmt(p, cte_start, cte_count, cte_recursive)
		case .Delete:
			return parse_delete_stmt(p, cte_start, cte_count, cte_recursive)
		case:
			parser_fail(p, .Syntax_Error, "expected SELECT, INSERT, UPDATE or DELETE after WITH")
			return STMT_NONE
		}
	}
	#partial switch p.current.kind {
	case .Select:
		return parse_select_stmt(p, 0, 0, false)
	case .Insert, .Replace:
		return parse_insert_stmt(p, 0, 0, false)
	case .Update:
		return parse_update_stmt(p, 0, 0, false)
	case .Delete:
		return parse_delete_stmt(p, 0, 0, false)
	case .Create:
		return parse_create_stmt(p)
	case .Drop:
		return parse_drop_stmt(p)
	case .Begin:
		return parse_begin_stmt(p)
	case .Commit, .End:
		return parse_commit_stmt(p)
	case .Rollback:
		return parse_rollback_stmt(p)
	case .Savepoint:
		return parse_savepoint_stmt(p)
	case .Release:
		return parse_release_stmt(p)
	case .Pragma:
		return parse_pragma_stmt(p)
	case .Explain:
		return parse_explain_stmt(p)
	case .Invalid:
		parser_fail(p, .Unexpected_Token, "invalid token")
		return STMT_NONE
	case:
		parser_fail(p, .Syntax_Error, "expected SQL statement")
		return STMT_NONE
	}
}

// parse_sql parses semicolon-separated SQL into ast. The returned stmt ids
// borrow ast.top_stmts and stay valid until the next parse, reset or destroy.
@(require_results)
parse_sql :: proc(sql: string, ast: ^AST) -> (stmts: []Stmt_Id, perr: Parse_Error) {
	if ast == nil {
		perr = Parse_Error{err = .Invalid_Argument, message = "null AST"}
		return nil, perr
	}
	if ast.allocator.procedure == nil {
		if err := ast_init(ast); err != .None {
			perr = Parse_Error{err = err, message = "cannot initialize AST"}
			return nil, perr
		}
	}
	ast_reset(ast)
	p := Parser{sql = sql, ast = ast}
	lexer_init(&p.lexer, sql)
	p.current = lexer_next(&p.lexer)
	p.current_err = p.lexer.last_err
	for {
		for p.current.kind == .Semicolon {
			parser_advance(&p)
		}
		if p.current.kind == .EOF {
			break
		}
		if p.current.kind == .Invalid {
			parser_fail(&p, .Unexpected_Token, "invalid token")
			break
		}
		id := parse_stmt(&p)
		if p.failed {
			break
		}
		if id != STMT_NONE {
			append(&ast.top_stmts, id)
		}
		if p.current.kind == .Semicolon {
			parser_advance(&p)
			continue
		}
		if p.current.kind == .EOF {
			break
		}
		parser_fail(&p, .Unexpected_Token, "expected ';' or end of SQL")
		break
	}
	if p.failed {
		perr = p.error
		ast_reset(ast)
		return nil, perr
	}
	return ast.top_stmts[:], Parse_Error{}
}
