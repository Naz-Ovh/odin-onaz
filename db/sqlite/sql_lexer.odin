// Zero-allocation SQLite SQL tokenizer. Token text borrows the input SQL.
package sqlite

// Token_Kind classifies one SQLite SQL token.
Token_Kind :: enum u16 {
	EOF,
	Invalid,
	Ident,
	Quoted_Ident,
	String_Lit,
	Blob_Lit,
	Int_Lit,
	Float_Lit,
	Param,
	LParen,
	RParen,
	Comma,
	Semicolon,
	Dot,
	Plus,
	Minus,
	Star,
	Slash,
	Percent,
	Concat,
	Eq,
	Eq_Eq,
	Not_Eq,
	Not_Eq_Alt,
	Lt,
	Lt_Eq,
	Gt,
	Gt_Eq,
	Bit_And,
	Bit_Or,
	Bit_Not,
	Shift_Left,
	Shift_Right,
	Arrow,
	Arrow_Arrow,
	Abort, Action, Add, After,
	All, Alter, Always, Analyze,
	And, As, Asc, Attach,
	Autoincrement, Before, Begin, Between,
	By, Cascade, Case, Cast,
	Check, Collate, Column, Commit,
	Conflict, Constraint, Create, Cross,
	Current, Current_Date, Current_Time, Current_Timestamp,
	Database, Default, Deferrable, Deferred,
	Delete, Desc, Detach, Distinct,
	Do, Drop, Each, Else,
	End, Escape, Except, Exclude,
	Exclusive, Exists, Explain, Fail,
	Filter, First, Following, For,
	Foreign, From, Full, Generated,
	Glob, Group, Groups, Having,
	If, Ignore, Immediate, In,
	Index, Indexed, Initially, Inner,
	Insert, Instead, Intersect, Into,
	Is, Isnull, Join, Key,
	Last, Left, Like, Limit,
	Match, Materialized, Natural, No,
	Not, Nothing, Notnull, Null,
	Nulls, Of, Offset, On,
	Or, Order, Others, Outer,
	Over, Partition, Plan, Pragma,
	Preceding, Primary, Query, Raise,
	Range, Recursive, References, Regexp,
	Reindex, Release, Rename, Replace,
	Restrict, Returning, Right, Rollback,
	Row, Rows, Savepoint, Select,
	Set, Table, Temp, Temporary,
	Then, Ties, To, Transaction,
	Trigger, Unbounded, Union, Unique,
	Update, Using, Vacuum, Values,
	View, Virtual, When, Where,
	Window, With, Without,
}

// Token is one lexed token. text borrows the input SQL string.
Token :: struct {
	kind: Token_Kind,
	text: string,
	pos:  int,
	line: int,
	col:  int,
}

// Lexer scans SQL tokens without allocating. One token may be peeked ahead.
Lexer :: struct {
	sql:      string,
	pos:      int,
	line:     int,
	col:      int,
	has_peek: bool,
	peeked:   Token,
	peek_err: Error,
	last_err: Error,
}

// lexer_init prepares a lexer over sql; line and column start at 1.
lexer_init :: proc(l: ^Lexer, sql: string) {
	if l == nil {
		return
	}
	l^ = {}
	l.sql = sql
	l.line = 1
	l.col = 1
}

// lexer_next returns the next token and advances the lexer.
lexer_next :: proc(l: ^Lexer) -> Token {
	if l == nil {
		return {}
	}
	if l.has_peek {
		tok := l.peeked
		l.last_err = l.peek_err
		l.has_peek = false
		return tok
	}
	tok, err := lexer_scan(l)
	l.last_err = err
	return tok
}

// lexer_peek returns the next token without consuming it.
lexer_peek :: proc(l: ^Lexer) -> Token {
	if l == nil {
		return {}
	}
	if !l.has_peek {
		tok, err := lexer_scan(l)
		l.peeked = tok
		l.peek_err = err
		l.has_peek = true
	}
	return l.peeked
}

@(private)
lexer_bump :: proc(l: ^Lexer) -> u8 {
	c := l.sql[l.pos]
	l.pos += 1
	if c == '\n' {
		l.line += 1
		l.col = 1
	} else {
		l.col += 1
	}
	return c
}

@(private, require_results)
lexer_is_ident_start :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 0x80
}

@(private, require_results)
lexer_is_ident_char :: proc(c: u8) -> bool {
	return lexer_is_ident_start(c) || (c >= '0' && c <= '9') || c == '$'
}

@(private, require_results)
lexer_is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private, require_results)
lexer_is_hex :: proc(c: u8) -> bool {
	return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

@(private, require_results)
lexer_token :: proc(kind: Token_Kind, text: string, pos, line, col: int) -> Token {
	return Token{kind = kind, text = text, pos = pos, line = line, col = col}
}

@(private, require_results)
lexer_scan_quoted :: proc(l: ^Lexer, quote: u8, kind: Token_Kind) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	_ = lexer_bump(l)
	inner_start := l.pos
	for l.pos < len(l.sql) {
		c := l.sql[l.pos]
		if c == quote {
			if quote != ']' && l.pos + 1 < len(l.sql) && l.sql[l.pos + 1] == quote {
				_ = lexer_bump(l)
				_ = lexer_bump(l)
				continue
			}
			inner_end := l.pos
			_ = lexer_bump(l)
			return lexer_token(kind, l.sql[inner_start:inner_end], start_pos, start_line, start_col), .None
		}
		_ = lexer_bump(l)
	}
	return lexer_token(.Invalid, l.sql[inner_start:], start_pos, start_line, start_col), .Unterminated_Literal
}

@(private, require_results)
lexer_scan_blob :: proc(l: ^Lexer) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	_ = lexer_bump(l)
	_ = lexer_bump(l)
	inner_start := l.pos
	for l.pos < len(l.sql) && l.sql[l.pos] != '\'' {
		if !lexer_is_hex(l.sql[l.pos]) {
			return lexer_token(.Invalid, l.sql[start_pos:l.pos + 1], start_pos, start_line, start_col), .Syntax_Error
		}
		_ = lexer_bump(l)
	}
	if l.pos >= len(l.sql) {
		return lexer_token(.Invalid, l.sql[inner_start:], start_pos, start_line, start_col), .Unterminated_Literal
	}
	inner_end := l.pos
	_ = lexer_bump(l)
	if (inner_end - inner_start) % 2 != 0 {
		return lexer_token(.Invalid, l.sql[inner_start:inner_end], start_pos, start_line, start_col), .Syntax_Error
	}
	return lexer_token(.Blob_Lit, l.sql[inner_start:inner_end], start_pos, start_line, start_col), .None
}

@(private, require_results)
lexer_scan_number :: proc(l: ^Lexer) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	if l.sql[l.pos] == '0' && l.pos + 1 < len(l.sql) && (l.sql[l.pos + 1] == 'x' || l.sql[l.pos + 1] == 'X') {
		_ = lexer_bump(l)
		_ = lexer_bump(l)
		digits := 0
		for l.pos < len(l.sql) && lexer_is_hex(l.sql[l.pos]) {
			_ = lexer_bump(l)
			digits += 1
		}
		if digits == 0 {
			return lexer_token(.Invalid, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .Syntax_Error
		}
		return lexer_token(.Int_Lit, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .None
	}
	is_float := false
	for l.pos < len(l.sql) && lexer_is_digit(l.sql[l.pos]) {
		_ = lexer_bump(l)
	}
	if l.pos < len(l.sql) && l.sql[l.pos] == '.' {
		is_float = true
		_ = lexer_bump(l)
		for l.pos < len(l.sql) && lexer_is_digit(l.sql[l.pos]) {
			_ = lexer_bump(l)
		}
	}
	if l.pos < len(l.sql) && (l.sql[l.pos] == 'e' || l.sql[l.pos] == 'E') {
		is_float = true
		_ = lexer_bump(l)
		if l.pos < len(l.sql) && (l.sql[l.pos] == '+' || l.sql[l.pos] == '-') {
			_ = lexer_bump(l)
		}
		exp_digits := 0
		for l.pos < len(l.sql) && lexer_is_digit(l.sql[l.pos]) {
			_ = lexer_bump(l)
			exp_digits += 1
		}
		if exp_digits == 0 {
			return lexer_token(.Invalid, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .Syntax_Error
		}
	}
	kind := Token_Kind.Float_Lit if is_float else Token_Kind.Int_Lit
	return lexer_token(kind, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .None
}

@(private, require_results)
lexer_scan_param :: proc(l: ^Lexer) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	c := lexer_bump(l)
	if c == '?' {
		for l.pos < len(l.sql) && lexer_is_digit(l.sql[l.pos]) {
			_ = lexer_bump(l)
		}
		return lexer_token(.Param, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .None
	}
	name_start := l.pos
	for l.pos < len(l.sql) && lexer_is_ident_char(l.sql[l.pos]) {
		_ = lexer_bump(l)
	}
	if l.pos == name_start {
		return lexer_token(.Invalid, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .Syntax_Error
	}
	return lexer_token(.Param, l.sql[start_pos:l.pos], start_pos, start_line, start_col), .None
}

@(private, require_results)
lexer_scan_ident :: proc(l: ^Lexer) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	for l.pos < len(l.sql) && lexer_is_ident_char(l.sql[l.pos]) {
		_ = lexer_bump(l)
	}
	text := l.sql[start_pos:l.pos]
	return lexer_token(keyword_lookup(text), text, start_pos, start_line, start_col), .None
}

@(private, require_results)
lexer_scan_operator :: proc(l: ^Lexer) -> (Token, Error) {
	start_pos := l.pos
	start_line := l.line
	start_col := l.col
	c := lexer_bump(l)
	kind := Token_Kind.Invalid
	err: Error = .None
	next := l.sql[l.pos] if l.pos < len(l.sql) else u8(0)
	switch c {
	case '(':
		kind = .LParen
	case ')':
		kind = .RParen
	case ',':
		kind = .Comma
	case ';':
		kind = .Semicolon
	case '.':
		kind = .Dot
	case '+':
		kind = .Plus
	case '-':
		if next == '>' {
			_ = lexer_bump(l)
			if l.pos < len(l.sql) && l.sql[l.pos] == '>' {
				_ = lexer_bump(l)
				kind = .Arrow_Arrow
			} else {
				kind = .Arrow
			}
		} else {
			kind = .Minus
		}
	case '*':
		kind = .Star
	case '/':
		kind = .Slash
	case '%':
		kind = .Percent
	case '~':
		kind = .Bit_Not
	case '&':
		kind = .Bit_And
	case '|':
		if next == '|' {
			_ = lexer_bump(l)
			kind = .Concat
		} else {
			kind = .Bit_Or
		}
	case '=':
		if next == '=' {
			_ = lexer_bump(l)
			kind = .Eq_Eq
		} else {
			kind = .Eq
		}
	case '!':
		if next == '=' {
			_ = lexer_bump(l)
			kind = .Not_Eq
		} else {
			err = .Syntax_Error
		}
	case '<':
		if next == '=' {
			_ = lexer_bump(l)
			kind = .Lt_Eq
		} else if next == '>' {
			_ = lexer_bump(l)
			kind = .Not_Eq_Alt
		} else if next == '<' {
			_ = lexer_bump(l)
			kind = .Shift_Left
		} else {
			kind = .Lt
		}
	case '>':
		if next == '=' {
			_ = lexer_bump(l)
			kind = .Gt_Eq
		} else if next == '>' {
			_ = lexer_bump(l)
			kind = .Shift_Right
		} else {
			kind = .Gt
		}
	case:
		err = .Syntax_Error
	}
	text := l.sql[start_pos:l.pos]
	return lexer_token(kind, text, start_pos, start_line, start_col), err
}

@(private, require_results)
lexer_scan :: proc(l: ^Lexer) -> (Token, Error) {
	for l.pos < len(l.sql) {
		c := l.sql[l.pos]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f' || c == '\v' {
			_ = lexer_bump(l)
			continue
		}
		if c == '-' && l.pos + 1 < len(l.sql) && l.sql[l.pos + 1] == '-' {
			for l.pos < len(l.sql) && l.sql[l.pos] != '\n' {
				_ = lexer_bump(l)
			}
			continue
		}
		if c == '/' && l.pos + 1 < len(l.sql) && l.sql[l.pos + 1] == '*' {
			line_start := l.line
			col_start := l.col
			pos_start := l.pos
			_ = lexer_bump(l)
			_ = lexer_bump(l)
			closed := false
			for l.pos < len(l.sql) {
				if l.sql[l.pos] == '*' && l.pos + 1 < len(l.sql) && l.sql[l.pos + 1] == '/' {
					_ = lexer_bump(l)
					_ = lexer_bump(l)
					closed = true
					break
				}
				_ = lexer_bump(l)
			}
			if !closed {
				return lexer_token(.Invalid, l.sql[pos_start:], pos_start, line_start, col_start), .Unterminated_Literal
			}
			continue
		}
		break
	}
	if l.pos >= len(l.sql) {
		return lexer_token(.EOF, "", l.pos, l.line, l.col), .None
	}
	c := l.sql[l.pos]
	if (c == 'x' || c == 'X') && l.pos + 1 < len(l.sql) && l.sql[l.pos + 1] == '\'' {
		return lexer_scan_blob(l)
	}
	if lexer_is_ident_start(c) {
		return lexer_scan_ident(l)
	}
	if lexer_is_digit(c) || (c == '.' && l.pos + 1 < len(l.sql) && lexer_is_digit(l.sql[l.pos + 1])) {
		return lexer_scan_number(l)
	}
	if c == '\'' {
		return lexer_scan_quoted(l, '\'', .String_Lit)
	}
	if c == '"' || c == '`' {
		return lexer_scan_quoted(l, c, .Quoted_Ident)
	}
	if c == '[' {
		return lexer_scan_quoted(l, ']', .Quoted_Ident)
	}
	if c == '?' || c == ':' || c == '@' || c == '$' {
		return lexer_scan_param(l)
	}
	return lexer_scan_operator(l)
}
