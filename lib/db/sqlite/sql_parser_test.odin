// Parser tests: expressions, statements, errors, live schema and fuzz input.
package sqlite

import "core:testing"

@(private)
sql_t_parse_one :: proc(t: ^testing.T, sql: string, ast: ^AST) -> ^Stmt {
	if ast.allocator.procedure == nil {
		testing.expect_value(t, ast_init(ast, context.allocator), Error.None)
	}
	stmts, perr := parse_sql(sql, ast)
	if perr.err != .None {
		testing.expectf(t, false, "parse failed (%v) at %d:%d: %s", perr.err, perr.line, perr.col, perr.message)
		return nil
	}
	if len(stmts) != 1 {
		testing.expectf(t, false, "expected one statement, got %d", len(stmts))
		return nil
	}
	return ast_stmt(ast, stmts[0])
}

@(private)
sql_t_select_expr :: proc(t: ^testing.T, sql: string, ast: ^AST) -> ^Expr {
	stmt := sql_t_parse_one(t, sql, ast)
	if stmt == nil {
		return nil
	}
	sel: Select_Stmt
	ok: bool
	#partial switch x in stmt.data {
	case Select_Stmt:
		sel = x
		ok = true
	}
	if !ok || sel.result_count < 1 {
		testing.expect(t, false, "expected SELECT expression")
		return nil
	}
	col := ast.result_cols[sel.result_start]
	return ast_expr(ast, col.expr)
}

@(private)
sql_t_lit :: proc(e: ^Expr) -> (lit: Literal_Expr, ok: bool) {
	if e == nil {
		return
	}
	#partial switch x in e.data {
	case Literal_Expr:
		return x, true
	}
	return
}

@(private)
sql_t_bin :: proc(e: ^Expr) -> (bin: Binary_Expr, ok: bool) {
	if e == nil {
		return
	}
	#partial switch x in e.data {
	case Binary_Expr:
		return x, true
	}
	return
}

@(private)
sql_t_expect_lit_int :: proc(t: ^testing.T, ast: ^AST, id: Expr_Id, want: i64) {
	e := ast_expr(ast, id)
	lit, ok := sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Int && lit.int_val == want, "expected integer literal")
}

@(private)
sql_t_select_of :: proc(t: ^testing.T, stmt: ^Stmt) -> (sel: Select_Stmt, ok: bool) {
	if stmt == nil {
		return
	}
	#partial switch x in stmt.data {
	case Select_Stmt:
		return x, true
	}
	testing.expect(t, false, "expected SELECT statement")
	return
}

@(test)
test_sql_parser_expr_precedence :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	e := sql_t_select_expr(t, "SELECT 1 + 2 * 3", &ast)
	bin, ok := sql_t_bin(e)
	testing.expect(t, ok && bin.op == .Add, "root add")
	sql_t_expect_lit_int(t, &ast, bin.left, 1)
	right := ast_expr(&ast, bin.right)
	rbin, rok := sql_t_bin(right)
	testing.expect(t, rok && rbin.op == .Mul, "right mul")
	sql_t_expect_lit_int(t, &ast, rbin.left, 2)
	sql_t_expect_lit_int(t, &ast, rbin.right, 3)

	e = sql_t_select_expr(t, "SELECT (1 + 2) * 3", &ast)
	bin, ok = sql_t_bin(e)
	testing.expect(t, ok && bin.op == .Mul, "parenthesized root mul")
	left := ast_expr(&ast, bin.left)
	lbin, lok := sql_t_bin(left)
	testing.expect(t, lok && lbin.op == .Add, "left add")

	e = sql_t_select_expr(t, "SELECT NOT a = b AND c OR d", &ast)
	or_bin, ook := sql_t_bin(e)
	testing.expect(t, ook && or_bin.op == .Or, "root or")
	and_bin, aok := sql_t_bin(ast_expr(&ast, or_bin.left))
	testing.expect(t, aok && and_bin.op == .And, "left and")
	not_expr := ast_expr(&ast, and_bin.left)
	un, uok := not_expr.data.(Unary_Expr)
	testing.expect(t, uok && un.op == .Not, "not unary")
	eq_bin, eok := sql_t_bin(ast_expr(&ast, un.operand))
	testing.expect(t, eok && eq_bin.op == .Eq, "not contains comparison")

	e = sql_t_select_expr(t, "SELECT 1 = 2 < 3", &ast)
	root, rok2 := sql_t_bin(e)
	testing.expect(t, rok2 && root.op == .Eq, "comparison precedence root eq")
	rel, relok := sql_t_bin(ast_expr(&ast, root.right))
	testing.expect(t, relok && rel.op == .Lt, "relational binds tighter than eq")

	e = sql_t_select_expr(t, "SELECT a || b COLLATE nocase", &ast)
	cat, cok := sql_t_bin(e)
	testing.expect(t, cok && cat.op == .Concat, "concat root")
	col_expr := ast_expr(&ast, cat.right)
	co, co_ok := col_expr.data.(Collate_Expr)
	testing.expect(t, co_ok && co.collation == "nocase", "collate on right")

	e = sql_t_select_expr(t, "SELECT -a * b", &ast)
	mul, mok := sql_t_bin(e)
	testing.expect(t, mok && mul.op == .Mul, "unary binds before mul")
	u, uok2 := ast_expr(&ast, mul.left).data.(Unary_Expr)
	testing.expect(t, uok2 && u.op == .Neg, "neg unary")

	e = sql_t_select_expr(t, "SELECT ~a & b << c", &ast)
	shl, shl_ok := sql_t_bin(e)
	testing.expect(t, shl_ok && shl.op == .Shift_Left, "bitwise left assoc")
	band, band_ok := sql_t_bin(ast_expr(&ast, shl.left))
	testing.expect(t, band_ok && band.op == .Bit_And, "bit and")
	neg, neg_ok := ast_expr(&ast, band.left).data.(Unary_Expr)
	testing.expect(t, neg_ok && neg.op == .Bit_Not, "bit not unary")
}

@(test)
test_sql_parser_expr_literals_columns :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)

	e := sql_t_select_expr(t, "SELECT NULL", &ast)
	lit, ok := sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Null, "null literal")
	e = sql_t_select_expr(t, "SELECT TRUE", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Bool && lit.bool_val, "true literal")
	e = sql_t_select_expr(t, "SELECT false", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Bool && !lit.bool_val, "false literal")
	e = sql_t_select_expr(t, "SELECT 42", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Int && lit.int_val == 42, "int literal")
	e = sql_t_select_expr(t, "SELECT 0x1f", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Int && lit.int_val == 31, "hex literal")
	e = sql_t_select_expr(t, "SELECT 1.5e2", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Float && lit.float_val == 150.0, "float literal")
	e = sql_t_select_expr(t, "SELECT 'it''s'", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .String && lit.text == "it's", "string literal")
	e = sql_t_select_expr(t, "SELECT X'00ff'", &ast)
	lit, ok = sql_t_lit(e)
	testing.expect(t, ok && lit.kind == .Blob && lit.text == "00ff", "blob literal")
	e = sql_t_select_expr(t, "SELECT ?12", &ast)
	param, pok := e.data.(Param_Expr)
	testing.expect(t, pok && param.text == "?12", "param literal")
	e = sql_t_select_expr(t, "SELECT :name", &ast)
	param, pok = e.data.(Param_Expr)
	testing.expect(t, pok && param.text == ":name", "named param")
	e = sql_t_select_expr(t, "SELECT CURRENT_TIMESTAMP", &ast)
	col, cok := e.data.(Column_Expr)
	testing.expect(t, cok && col.name == "CURRENT_TIMESTAMP", "current timestamp")

	e = sql_t_select_expr(t, "SELECT a", &ast)
	col, cok = e.data.(Column_Expr)
	testing.expect(t, cok && col.name == "a" && col.table == "" && col.schema == "", "bare column")
	e = sql_t_select_expr(t, "SELECT t.a", &ast)
	col, cok = e.data.(Column_Expr)
	testing.expect(t, cok && col.table == "t" && col.name == "a" && col.schema == "", "table column")
	e = sql_t_select_expr(t, "SELECT s.t.a", &ast)
	col, cok = e.data.(Column_Expr)
	testing.expect(t, cok && col.schema == "s" && col.table == "t" && col.name == "a", "schema column")
}

@(test)
test_sql_parser_expr_operators :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	cases := []struct {
		sql: string,
		op:  Binary_Op,
	}{
		{"SELECT a + b", .Add},
		{"SELECT a - b", .Sub},
		{"SELECT a * b", .Mul},
		{"SELECT a / b", .Div},
		{"SELECT a % b", .Mod},
		{"SELECT a || b", .Concat},
		{"SELECT a = b", .Eq},
		{"SELECT a == b", .Eq},
		{"SELECT a != b", .Ne},
		{"SELECT a <> b", .Ne},
		{"SELECT a < b", .Lt},
		{"SELECT a <= b", .Le},
		{"SELECT a > b", .Gt},
		{"SELECT a >= b", .Ge},
		{"SELECT a & b", .Bit_And},
		{"SELECT a | b", .Bit_Or},
		{"SELECT a << b", .Shift_Left},
		{"SELECT a >> b", .Shift_Right},
		{"SELECT a AND b", .And},
		{"SELECT a OR b", .Or},
		{"SELECT a -> b", .Arrow},
		{"SELECT a ->> b", .Arrow_Arrow},
	}
	for tc in cases {
		e := sql_t_select_expr(t, tc.sql, &ast)
		bin, ok := sql_t_bin(e)
		testing.expectf(t, ok && bin.op == tc.op, "operator %s", tc.sql)
	}
	unary_cases := []struct {
		sql: string,
		op:  Unary_Op,
	}{
		{"SELECT -a", .Neg},
		{"SELECT +a", .Pos},
		{"SELECT ~a", .Bit_Not},
		{"SELECT NOT a", .Not},
	}
	for tc in unary_cases {
		e := sql_t_select_expr(t, tc.sql, &ast)
		un, ok := e.data.(Unary_Expr)
		testing.expectf(t, ok && un.op == tc.op, "unary %s", tc.sql)
	}
}

@(test)
test_sql_parser_expr_predicates :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)

	e := sql_t_select_expr(t, "SELECT a IS NULL", &ast)
	is_expr, ok := e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.rhs == EXPR_NONE && !is_expr.negated, "is null")
	e = sql_t_select_expr(t, "SELECT a IS NOT NULL", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.negated && is_expr.rhs == EXPR_NONE, "is not null")
	e = sql_t_select_expr(t, "SELECT a NOTNULL", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.negated && is_expr.rhs == EXPR_NONE, "notnull postfix")
	e = sql_t_select_expr(t, "SELECT a NOT NULL", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.negated && is_expr.rhs == EXPR_NONE, "not null postfix")
	e = sql_t_select_expr(t, "SELECT a IS NOT b", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.negated && is_expr.rhs != EXPR_NONE, "is not")
	e = sql_t_select_expr(t, "SELECT a IS DISTINCT FROM b", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && is_expr.negated && is_expr.rhs != EXPR_NONE, "is distinct from")
	e = sql_t_select_expr(t, "SELECT a IS NOT DISTINCT FROM b", &ast)
	is_expr, ok = e.data.(Is_Expr)
	testing.expect(t, ok && !is_expr.negated && is_expr.rhs != EXPR_NONE, "is not distinct from")

	e = sql_t_select_expr(t, "SELECT a IN (1, 2, 3)", &ast)
	in_expr, iok := e.data.(In_Expr)
	testing.expect(t, iok && in_expr.has_list && in_expr.list_count == 3 && !in_expr.negated, "in list")
	ids := ast_expr_ids(&ast, in_expr.list_start, in_expr.list_count)
	testing.expect_value(t, len(ids), 3)
	sql_t_expect_lit_int(t, &ast, ids[2], 3)
	e = sql_t_select_expr(t, "SELECT a NOT IN ()", &ast)
	in_expr, iok = e.data.(In_Expr)
	testing.expect(t, iok && in_expr.has_list && in_expr.list_count == 0 && in_expr.negated, "empty in list")
	e = sql_t_select_expr(t, "SELECT a IN (SELECT x FROM t)", &ast)
	in_expr, iok = e.data.(In_Expr)
	testing.expect(t, iok && in_expr.subquery != STMT_NONE && !in_expr.has_list, "in subquery")
	e = sql_t_select_expr(t, "SELECT a IN t2", &ast)
	in_expr, iok = e.data.(In_Expr)
	testing.expect(t, iok && in_expr.table_name == "t2", "in table")

	e = sql_t_select_expr(t, "SELECT a BETWEEN 1 AND 2", &ast)
	bet, bok := e.data.(Between_Expr)
	testing.expect(t, bok && !bet.negated && bet.low != EXPR_NONE && bet.high != EXPR_NONE, "between")
	e = sql_t_select_expr(t, "SELECT a NOT BETWEEN 1 AND 2", &ast)
	bet, bok = e.data.(Between_Expr)
	testing.expect(t, bok && bet.negated, "not between")

	e = sql_t_select_expr(t, "SELECT a LIKE 'x%' ESCAPE '\\'", &ast)
	like, lok := e.data.(Like_Expr)
	testing.expect(t, lok && like.op == .Like && like.escape != EXPR_NONE && !like.negated, "like escape")
	e = sql_t_select_expr(t, "SELECT a NOT GLOB 'x'", &ast)
	like, lok = e.data.(Like_Expr)
	testing.expect(t, lok && like.op == .Glob && like.negated, "not glob")
	e = sql_t_select_expr(t, "SELECT a MATCH 'x'", &ast)
	like, lok = e.data.(Like_Expr)
	testing.expect(t, lok && like.op == .Match, "match")
	e = sql_t_select_expr(t, "SELECT a REGEXP 'x'", &ast)
	like, lok = e.data.(Like_Expr)
	testing.expect(t, lok && like.op == .Regexp, "regexp")

	}

@(test)
test_sql_parser_expr_case_cast_calls :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	e := sql_t_select_expr(t, "SELECT CASE WHEN a THEN 1 WHEN b THEN 2 ELSE 3 END", &ast)
	case_expr, case_ok := e.data.(Case_Expr)
	testing.expect(t, case_ok && case_expr.base == EXPR_NONE && case_expr.when_count == 2 && case_expr.else_expr != EXPR_NONE, "searched case")
	testing.expect_value(t, len(ast_expr_ids(&ast, case_expr.when_start, case_expr.when_count * 2)), 4)
	e = sql_t_select_expr(t, "SELECT CASE x WHEN 1 THEN 'a' END", &ast)
	case_expr, case_ok = e.data.(Case_Expr)
	testing.expect(t, case_ok && case_expr.base != EXPR_NONE && case_expr.when_count == 1 && case_expr.else_expr == EXPR_NONE, "simple case")

	e = sql_t_select_expr(t, "SELECT CAST(x AS VARCHAR(10))", &ast)
	cast_expr, cast_ok := e.data.(Cast_Expr)
	testing.expect(t, cast_ok && cast_expr.type_name == "VARCHAR(10)", "cast varchar")
	e = sql_t_select_expr(t, "SELECT CAST(x AS DOUBLE PRECISION)", &ast)
	cast_expr, cast_ok = e.data.(Cast_Expr)
	testing.expect(t, cast_ok && cast_expr.type_name == "DOUBLE PRECISION", "cast multiword")

	e = sql_t_select_expr(t, "SELECT COUNT(*)", &ast)
	call, call_ok := e.data.(Call_Expr)
	testing.expect(t, call_ok && call.name == "COUNT" && call.star && call.arg_count == 0 && call.over_index == -1, "count star")
	e = sql_t_select_expr(t, "SELECT SUM(DISTINCT x)", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.name == "SUM" && call.distinct_mode && call.arg_count == 1, "sum distinct")
	e = sql_t_select_expr(t, "SELECT max(a, b)", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.arg_count == 2, "two args")
	e = sql_t_select_expr(t, "SELECT COUNT(*) FILTER (WHERE x > 0)", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.filter != EXPR_NONE, "filter clause")
	e = sql_t_select_expr(t, "SELECT row_number() OVER (PARTITION BY a, b ORDER BY c DESC ROWS BETWEEN 1 PRECEDING AND CURRENT ROW)", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.over_index >= 0 && call.over_index < len(ast.windows), "window call")
	if call_ok && call.over_index >= 0 && call.over_index < len(ast.windows) {
		win := ast.windows[call.over_index]
		testing.expect_value(t, win.partition_count, 2)
		testing.expect_value(t, win.order_count, 1)
		testing.expect_value(t, win.frame_kind, Window_Frame_Kind.Rows)
		testing.expect_value(t, win.frame_start.kind, Window_Bound_Kind.Preceding)
		testing.expect_value(t, win.frame_end.kind, Window_Bound_Kind.Current_Row)
	}
	e = sql_t_select_expr(t, "SELECT sum(x) OVER w", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.over_index >= 0 && ast.windows[call.over_index].name == "w", "named window")

	e = sql_t_select_expr(t, "SELECT (SELECT max(x) FROM t)", &ast)
	sub, sub_ok := e.data.(Subquery_Expr)
	testing.expect(t, sub_ok && sub.stmt != STMT_NONE, "scalar subquery")
	e = sql_t_select_expr(t, "SELECT EXISTS (SELECT 1)", &ast)
	ex, ex_ok := e.data.(Exists_Expr)
	testing.expect(t, ex_ok && ex.stmt != STMT_NONE, "exists")
	e = sql_t_select_expr(t, "SELECT NOT EXISTS (SELECT 1)", &ast)
	un, un_ok := e.data.(Unary_Expr)
	testing.expect(t, un_ok && un.op == .Not, "not exists")
	e = sql_t_select_expr(t, "SELECT (a, b) = (1, 2)", &ast)
	eq, eq_ok := sql_t_bin(e)
	testing.expect(t, eq_ok && eq.op == .Eq, "row equality")
	rl, rl_ok := ast_expr(&ast, eq.left).data.(Row_Expr)
	rr, rr_ok := ast_expr(&ast, eq.right).data.(Row_Expr)
	testing.expect(t, rl_ok && rr_ok && rl.count == 2 && rr.count == 2, "row values")
	e = sql_t_select_expr(t, "SELECT f(a, (SELECT 1), b)", &ast)
	call, call_ok = e.data.(Call_Expr)
	testing.expect(t, call_ok && call.arg_count == 3, "nested call args")
	arg_ids := ast_expr_ids(&ast, call.arg_start, call.arg_count)
	if len(arg_ids) == 3 {
		_, arg_sub_ok := ast_expr(&ast, arg_ids[1]).data.(Subquery_Expr)
		testing.expect(t, arg_sub_ok, "subquery call arg")
	}
}

@(private)
sql_t_next_rand :: proc(state: ^u64) -> u64 {
	s := state^
	s ~= s << 13
	s ~= s >> 7
	s ~= s << 17
	state^ = s
	return s
}

@(test)
test_sql_parser_fuzz_robustness :: proc(t: ^testing.T) {
	seeds := []string{
		"SELECT a, b FROM t LEFT JOIN u ON t.id = u.id WHERE t.x BETWEEN 1 AND 2 GROUP BY a HAVING count(*) > 1 ORDER BY b DESC LIMIT 10 OFFSET 2",
		"CREATE TABLE IF NOT EXISTS main.t(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL DEFAULT 'x', CHECK(id > 0)) WITHOUT ROWID, STRICT",
		"INSERT OR REPLACE INTO t(a, b) VALUES (1, 'x'), (2, NULL) ON CONFLICT(a) DO UPDATE SET b = excluded.b RETURNING *",
		"WITH cte(a) AS (SELECT 1 UNION ALL SELECT 2) SELECT CASE WHEN a > 1 THEN CAST(a AS TEXT) ELSE 'z' END FROM cte WHERE a IN (1, 2)",
		"UPDATE t SET a = a + 1 WHERE b LIKE 'x%' ESCAPE '\\' ORDER BY a LIMIT 5",
		"DELETE FROM t WHERE NOT EXISTS (SELECT 1 FROM u WHERE u.id = t.id) RETURNING id",
		"CREATE UNIQUE INDEX idx ON t(lower(name) COLLATE NOCASE DESC, (a + b)) WHERE a IS NOT NULL",
		"SELECT count(*) FILTER (WHERE x > 0) OVER (PARTITION BY a ORDER BY b ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) FROM t",
	}
	charset := "SELECT FROM WHERE CREATE TABLE INDEX('\"[];--/*+*/0123456789abcXYZ? :@$.,()=<>!|&~\n\t"
	ast := AST{}
	defer ast_destroy(&ast)
	state: u64 = 0x9e3779b97f4a7c15
	buf: [320]u8
	for i in 0 ..< 4000 {
		mode := int(sql_t_next_rand(&state) % 4)
		n := 0
		switch mode {
		case 0:
			length := int(sql_t_next_rand(&state) % 180)
			for j in 0 ..< length {
				buf[j] = charset[int(sql_t_next_rand(&state) % u64(len(charset)))]
			}
			n = length
		case 1:
			seed := seeds[int(sql_t_next_rand(&state) % u64(len(seeds)))]
			cut := int(sql_t_next_rand(&state) % u64(len(seed) + 1))
			for j in 0 ..< cut {
				buf[j] = seed[j]
			}
			n = cut
		case 2:
			depth := int(sql_t_next_rand(&state) % 220)
			for _ in 0 ..< depth {
				if n >= len(buf) {
					break
				}
				buf[n] = '('
				n += 1
			}
			if n < len(buf) {
				buf[n] = '1'
				n += 1
			}
			for _ in 0 ..< depth {
				if n >= len(buf) {
					break
				}
				buf[n] = ')'
				n += 1
			}
		case 3:
			seed := seeds[int(sql_t_next_rand(&state) % u64(len(seeds)))]
			copy_len := min(len(seed), len(buf))
			for j in 0 ..< copy_len {
				buf[j] = seed[j]
			}
			n = copy_len
			changes := int(sql_t_next_rand(&state) % 4) + 1
			for _ in 0 ..< changes {
				idx := int(sql_t_next_rand(&state) % u64(n))
				buf[idx] = charset[int(sql_t_next_rand(&state) % u64(len(charset)))]
			}
		}
		sql := string(buf[:n])
		l: Lexer
		lexer_init(&l, sql)
		token_guard := 0
		for token_guard <= n + 2 {
			tok := lexer_next(&l)
			if tok.kind == .EOF {
				break
			}
			token_guard += 1
		}
		testing.expect(t, lexer_next(&l).kind == .EOF || n == 0, "lexer terminates")
		stmts, perr := parse_sql(sql, &ast)
		if perr.err != .None {
			testing.expect_value(t, len(stmts), 0)
		} else {
			for id in stmts {
				testing.expect(t, ast_stmt(&ast, id) != nil, "valid stmt id")
			}
		}
		if i % 500 == 0 {
			ast_destroy(&ast)
			testing.expect_value(t, ast_init(&ast, context.allocator), Error.None)
		}
	}
}
