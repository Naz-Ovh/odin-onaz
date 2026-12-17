// Tokenizer unit tests: tokens, positions, keywords, comments and errors.
package sqlite

import "core:testing"

@(test)
test_sql_lexer_token_kinds :: proc(t: ^testing.T) {
	cases := []struct {
		sql:  string,
		kind: Token_Kind,
		text: string,
	}{
		{"SELECT", .Select, "SELECT"},
		{"SeLeCt", .Select, "SeLeCt"},
		{"from", .From, "from"},
		{"selectx", .Ident, "selectx"},
		{"_col$1", .Ident, "_col$1"},
		{"\"a\"\"b\"", .Quoted_Ident, "a\"\"b"},
		{"[odd name]", .Quoted_Ident, "odd name"},
		{"`bt``id`", .Quoted_Ident, "bt``id"},
		{"'it''s'", .String_Lit, "it''s"},
		{"'line1\nline2'", .String_Lit, "line1\nline2"},
		{"X'0aFf'", .Blob_Lit, "0aFf"},
		{"x''", .Blob_Lit, ""},
		{"0x1f", .Int_Lit, "0x1f"},
		{"42", .Int_Lit, "42"},
		{"1.5", .Float_Lit, "1.5"},
		{".5", .Float_Lit, ".5"},
		{"1.", .Float_Lit, "1."},
		{"2e-3", .Float_Lit, "2e-3"},
		{"?", .Param, "?"},
		{"?12", .Param, "?12"},
		{":name", .Param, ":name"},
		{"@user", .Param, "@user"},
		{"$var$1", .Param, "$var$1"},
	}
	for tc in cases {
		l: Lexer
		lexer_init(&l, tc.sql)
		tok := lexer_next(&l)
		testing.expect_value(t, tok.kind, tc.kind)
		testing.expect_value(t, tok.text, tc.text)
		testing.expect_value(t, lexer_next(&l).kind, Token_Kind.EOF)
		testing.expect_value(t, l.last_err, Error.None)
	}
}

@(test)
test_sql_lexer_operators :: proc(t: ^testing.T) {
	sql := "() , ; . + - * / % || = == != <> < <= > >= & | ~ << >> -> ->>"
	want := []Token_Kind{
		.LParen, .RParen, .Comma, .Semicolon, .Dot, .Plus, .Minus,
		.Star, .Slash, .Percent, .Concat, .Eq, .Eq_Eq, .Not_Eq, .Not_Eq_Alt,
		.Lt, .Lt_Eq, .Gt, .Gt_Eq, .Bit_And, .Bit_Or, .Bit_Not,
		.Shift_Left, .Shift_Right, .Arrow, .Arrow_Arrow, .EOF,
	}
	l: Lexer
	lexer_init(&l, sql)
	for expected in want {
		tok := lexer_next(&l)
		testing.expect_value(t, tok.kind, expected)
	}
	texts := []struct {sql: string, text: string}{
		{"||", "||"}, {"==", "=="}, {"!=", "!="}, {"<>", "<>"},
		{"<=", "<="}, {">=", ">="}, {"<<", "<<"}, {">>", ">>"},
		{"->", "->"}, {"->>", "->>"},
	}
	for tc in texts {
		lexer_init(&l, tc.sql)
		tok := lexer_next(&l)
		testing.expect_value(t, tok.text, tc.text)
	}
}

@(test)
test_sql_lexer_comments_positions_peek :: proc(t: ^testing.T) {
	sql := "-- head\n  /* block\ncomment */ SELECT\n\t\"x\""
	l: Lexer
	lexer_init(&l, sql)
	first := lexer_peek(&l)
	testing.expect_value(t, first.kind, Token_Kind.Select)
	testing.expect_value(t, first.text, "SELECT")
	testing.expect_value(t, first.line, 3)
	testing.expect_value(t, first.col, 12)
	testing.expect_value(t, lexer_peek(&l).kind, Token_Kind.Select)
	next := lexer_next(&l)
	testing.expect_value(t, next.kind, Token_Kind.Select)
	second := lexer_next(&l)
	testing.expect_value(t, second.kind, Token_Kind.Quoted_Ident)
	testing.expect_value(t, second.text, "x")
	testing.expect_value(t, second.line, 4)
	testing.expect_value(t, second.col, 2)
	testing.expect_value(t, lexer_next(&l).kind, Token_Kind.EOF)
	testing.expect_value(t, l.last_err, Error.None)
}

@(test)
test_sql_lexer_all_keywords :: proc(t: ^testing.T) {
	upper := make([]u8, len(KEYWORDS) * 8, context.allocator)
	defer delete(upper)
	for entry, index in KEYWORDS {
		l: Lexer
		lexer_init(&l, entry.text)
		lower_tok := lexer_next(&l)
		testing.expect_value(t, lower_tok.kind, entry.kind)
		testing.expect_value(t, lower_tok.text, entry.text)
		n := 0
		for i in 0 ..< len(entry.text) {
			c := entry.text[i]
			if c >= 'a' && c <= 'z' {
				c -= 32
			}
			upper[index * 8 + i] = c
			n += 1
		}
		lexer_init(&l, string(upper[index * 8:index * 8 + n]))
		upper_tok := lexer_next(&l)
		testing.expect_value(t, upper_tok.kind, entry.kind)
		testing.expect_value(t, upper_tok.text, string(upper[index * 8:index * 8 + n]))
	}
}

@(test)
test_sql_lexer_errors :: proc(t: ^testing.T) {
	cases := []struct {
		sql: string,
		err: Error,
	}{
		{"'abc", .Unterminated_Literal},
		{"\"abc", .Unterminated_Literal},
		{"`abc", .Unterminated_Literal},
		{"[abc", .Unterminated_Literal},
		{"/* open", .Unterminated_Literal},
		{"X'0g'", .Syntax_Error},
		{"X'0'", .Syntax_Error},
		{"0x", .Syntax_Error},
		{"1e+", .Syntax_Error},
		{":", .Syntax_Error},
		{"@", .Syntax_Error},
		{"$", .Syntax_Error},
		{"!", .Syntax_Error},
		{"#", .Syntax_Error},
	}
	for tc in cases {
		l: Lexer
		lexer_init(&l, tc.sql)
		tok := lexer_next(&l)
		testing.expect_value(t, tok.kind, Token_Kind.Invalid)
		testing.expect_value(t, l.last_err, tc.err)
	}
}

@(test)
test_sql_lexer_borrows_input :: proc(t: ^testing.T) {
	sql := "SELECT alpha FROM beta"
	l: Lexer
	lexer_init(&l, sql)
	tok := lexer_next(&l)
	testing.expect_value(t, tok.kind, Token_Kind.Select)
	testing.expect(t, raw_data(tok.text) == raw_data(sql), "keyword borrows SQL bytes")
	tok = lexer_next(&l)
	testing.expect(t, uintptr(raw_data(tok.text)) == uintptr(raw_data(sql)) + 7, "identifier borrows SQL bytes")
}
