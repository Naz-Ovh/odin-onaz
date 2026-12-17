// Statement parsing tests: SELECT, DML, DDL, PRAGMA, EXPLAIN and live schema.
package sqlite

import "core:fmt"
import "core:os"
import "core:testing"

@(test)
test_sql_parser_select_full :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	sql := "WITH RECURSIVE cte(a, b) AS MATERIALIZED (SELECT 1, 2), c2 AS NOT MATERIALIZED (SELECT 3) " +
		"SELECT DISTINCT t.id, t.name AS n, t.*, 1 + 1 total " +
		"FROM main.items AS t INNER JOIN other o ON t.id = o.id " +
		"LEFT OUTER JOIN third u USING (id, kind) CROSS JOIN fourth NATURAL JOIN fifth " +
		"WHERE t.x > 0 AND t.y IS NOT NULL GROUP BY t.a, t.b HAVING count(*) > 1 " +
		"ORDER BY t.id DESC NULLS FIRST, n ASC NULLS LAST LIMIT 10 OFFSET 5"
	stmt := sql_t_parse_one(t, sql, &ast)
	sel, ok := sql_t_select_of(t, stmt)
	testing.expect(t, ok && sel.cte_count == 2 && sel.cte_recursive, "cte fields")
	testing.expect_value(t, sel.distinct_mode, Distinct_Mode.Distinct)
	testing.expect_value(t, sel.result_count, 4)
	if sel.cte_count == 2 {
		cte0 := ast.ctes[sel.cte_start]
		testing.expect(t, cte0.name == "cte" && cte0.column_count == 2 && cte0.materialized == .Materialized, "cte0")
		names := ast.names[cte0.column_start:cte0.column_start + cte0.column_count]
		testing.expect(t, names[0] == "a" && names[1] == "b", "cte columns")
		cte1 := ast.ctes[sel.cte_start + 1]
		testing.expect(t, cte1.name == "c2" && cte1.materialized == .Not_Materialized, "cte1")
	}
	if sel.result_count == 4 {
		c0 := ast.result_cols[sel.result_start]
		c1 := ast.result_cols[sel.result_start + 1]
		c2 := ast.result_cols[sel.result_start + 2]
		c3 := ast.result_cols[sel.result_start + 3]
		col0, c0ok := ast_expr(&ast, c0.expr).data.(Column_Expr)
		testing.expect(t, c0ok && col0.table == "t" && col0.name == "id" && c1.alias == "n", "result col 0/1")
		testing.expect(t, c2.star && c2.table_star == "t" && c3.alias == "total", "result star and alias")
	}
	testing.expect_value(t, sel.from_count, 5)
	if sel.from_count == 5 {
		f0 := ast.from_items[sel.from_start]
		f1 := ast.from_items[sel.from_start + 1]
		f2 := ast.from_items[sel.from_start + 2]
		f3 := ast.from_items[sel.from_start + 3]
		f4 := ast.from_items[sel.from_start + 4]
		testing.expect(t, f0.schema == "main" && f0.table == "items" && f0.alias == "t" && f0.join == .First, "from 0")
		testing.expect(t, f1.table == "other" && f1.alias == "o" && f1.join == .Inner && f1.on_expr != EXPR_NONE, "from 1")
		testing.expect(t, f2.table == "third" && f2.alias == "u" && f2.join == .Left && f2.using_count == 2, "from 2")
		testing.expect(t, f3.table == "fourth" && f3.join == .Cross, "from 3")
		testing.expect(t, f4.table == "fifth" && f4.join == .Inner && f4.natural, "from 4 natural")
		using_names := ast.names[f2.using_start:f2.using_start + f2.using_count]
		testing.expect(t, using_names[0] == "id" && using_names[1] == "kind", "using columns")
	}
	testing.expect(t, sel.where_expr != EXPR_NONE && sel.having != EXPR_NONE, "where and having")
	testing.expect_value(t, sel.group_count, 2)
	testing.expect_value(t, sel.order_count, 2)
	if sel.order_count == 2 {
		o0 := ast.order_terms[sel.order_start]
		o1 := ast.order_terms[sel.order_start + 1]
		testing.expect(t, o0.desc && o0.nulls == .First, "order 0")
		testing.expect(t, !o1.desc && o1.nulls == .Last, "order 1")
	}
	testing.expect(t, sel.limit != EXPR_NONE && sel.offset != EXPR_NONE, "limit offset")

	stmt = sql_t_parse_one(t, "SELECT ALL 1", &ast)
	sel, ok = sql_t_select_of(t, stmt)
	testing.expect(t, ok && sel.distinct_mode == .All, "select all")
}

@(test)
test_sql_parser_select_compound :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	sql := "SELECT a FROM t UNION ALL SELECT b FROM u INTERSECT SELECT c FROM v EXCEPT SELECT d ORDER BY 1 LIMIT 5, 10"
	stmts, perr := parse_sql(sql, &ast)
	testing.expect_value(t, perr.err, Error.None)
	testing.expect_value(t, len(stmts), 1)
	if len(stmts) != 1 {
		return
	}
	first := ast_stmt(&ast, stmts[0])
	sel, ok := sql_t_select_of(t, first)
	testing.expect(t, ok && sel.compound_op == .Union && sel.compound_all && sel.next_compound != STMT_NONE, "chain 0")
	testing.expect_value(t, sel.order_count, 1)
	if sel.limit != EXPR_NONE && sel.offset != EXPR_NONE {
		sql_t_expect_lit_int(t, &ast, sel.limit, 10)
		sql_t_expect_lit_int(t, &ast, sel.offset, 5)
	} else {
		testing.expect(t, false, "compound limit offset")
	}
	second := ast_stmt(&ast, sel.next_compound)
	sel2, ok2 := sql_t_select_of(t, second)
	testing.expect(t, ok2 && sel2.compound_op == .Intersect && !sel2.compound_all, "chain 1")
	third := ast_stmt(&ast, sel2.next_compound)
	sel3, ok3 := sql_t_select_of(t, third)
	testing.expect(t, ok3 && sel3.compound_op == .Except, "chain 2")
	fourth := ast_stmt(&ast, sel3.next_compound)
	sel4, ok4 := sql_t_select_of(t, fourth)
	testing.expect(t, ok4 && sel4.compound_op == .None && sel4.next_compound == STMT_NONE, "chain end")
}

@(test)
test_sql_parser_insert :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	sql := "INSERT OR REPLACE INTO main.t AS tt (a, b) VALUES (1, 'x'), (2, ?) " +
		"ON CONFLICT(a) WHERE a > 0 DO UPDATE SET b = excluded.b, a = a + 1 WHERE b IS NOT NULL " +
		"RETURNING id, b AS val"
	stmt := sql_t_parse_one(t, sql, &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Insert, "insert kind")
	if stmt == nil {
		return
	}
	ins, ok := stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.conflict == .Replace && ins.schema == "main" && ins.table == "t" && ins.alias == "tt", "insert header")
	testing.expect(t, ins.col_count == 2 && ins.has_values && ins.row_count == 2, "insert cols rows")
	if ins.row_count == 2 {
		row0 := ast.rows[ins.row_start]
		row1 := ast.rows[ins.row_start + 1]
		testing.expect_value(t, row0.count, 2)
		r1ids := ast_expr_ids(&ast, row1.start, row1.count)
		testing.expect_value(t, len(r1ids), 2)
		if len(r1ids) == 2 {
			_, param_ok := ast_expr(&ast, r1ids[1]).data.(Param_Expr)
			testing.expect(t, param_ok, "values parameter")
		}
	}
	testing.expect_value(t, ins.upsert_count, 1)
	if ins.upsert_count == 1 {
		up := ast.upserts[ins.upsert_start]
		testing.expect(t, up.has_target && up.target_count == 1 && up.target_where != EXPR_NONE, "upsert target")
		testing.expect(t, up.do_update && up.assign_count == 2 && up.where_expr != EXPR_NONE, "upsert update")
	}
	testing.expect_value(t, ins.returning_count, 2)
	if ins.returning_count == 2 {
		r0 := ast.result_cols[ins.returning_start]
		r1 := ast.result_cols[ins.returning_start + 1]
		testing.expect(t, r0.alias == "" && r1.alias == "val", "returning aliases")
	}

	stmt = sql_t_parse_one(t, "INSERT INTO t DEFAULT VALUES", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.default_values && !ins.has_values, "insert default values")
	stmt = sql_t_parse_one(t, "INSERT OR IGNORE INTO t(a) VALUES (1)", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.conflict == .Ignore, "insert ignore")
	stmt = sql_t_parse_one(t, "REPLACE INTO t(a) VALUES (1)", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.conflict == .Replace, "replace into")
	stmt = sql_t_parse_one(t, "INSERT INTO t SELECT * FROM u", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.select_stmt != STMT_NONE && !ins.has_values, "insert select")
	stmt = sql_t_parse_one(t, "INSERT INTO t VALUES (1) ON CONFLICT DO NOTHING", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.upsert_count == 1 && !ast.upserts[ins.upsert_start].do_update, "upsert do nothing")
	stmt = sql_t_parse_one(t, "WITH c AS (SELECT 1) INSERT INTO t SELECT * FROM c", &ast)
	ins, ok = stmt.data.(Insert_Stmt)
	testing.expect(t, ok && ins.cte_count == 1, "insert with cte")
}

@(test)
test_sql_parser_update_delete :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	stmt := sql_t_parse_one(t,
		"WITH c AS (SELECT 1) UPDATE OR IGNORE main.t AS tt SET a = 1, b = b + 1 " +
		"FROM other o WHERE tt.id = o.id ORDER BY a DESC LIMIT 3 OFFSET 1 RETURNING *", &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Update, "update kind")
	if stmt != nil {
		up, ok := stmt.data.(Update_Stmt)
		testing.expect(t, ok && up.cte_count == 1 && up.conflict == .Ignore, "update header")
		testing.expect(t, up.schema == "main" && up.table == "t" && up.alias == "tt", "update table")
		testing.expect(t, up.assign_count == 2 && up.from_count == 1 && up.where_expr != EXPR_NONE, "update clauses")
		testing.expect(t, up.order_count == 1 && up.limit != EXPR_NONE && up.offset != EXPR_NONE, "update limit")
		testing.expect(t, up.returning_count == 1 && ast.result_cols[up.returning_start].star, "update returning")
	}
	stmt = sql_t_parse_one(t,
		"DELETE FROM main.t AS tt WHERE a = 1 ORDER BY a LIMIT 2 OFFSET 1 RETURNING a, b", &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Delete, "delete kind")
	if stmt != nil {
		del, ok := stmt.data.(Delete_Stmt)
		testing.expect(t, ok && del.schema == "main" && del.table == "t" && del.alias == "tt", "delete table")
		testing.expect(t, del.where_expr != EXPR_NONE && del.order_count == 1, "delete clauses")
		testing.expect(t, del.limit != EXPR_NONE && del.offset != EXPR_NONE && del.returning_count == 2, "delete limit/returning")
	}
}

@(test)
test_sql_parser_ddl_create :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	sql := "CREATE TEMP TABLE IF NOT EXISTS main.tx (" +
		"id INTEGER PRIMARY KEY AUTOINCREMENT, " +
		"name TEXT NOT NULL UNIQUE COLLATE NOCASE DEFAULT 'x', " +
		"score REAL DEFAULT (1.5 + 2) CHECK(score >= 0), " +
		"ref_id INT REFERENCES parent(id) ON DELETE CASCADE ON UPDATE SET NULL DEFERRABLE INITIALLY DEFERRED, " +
		"total INT GENERATED ALWAYS AS (id + 1) STORED, " +
		"CONSTRAINT pk PRIMARY KEY (id, name), UNIQUE (name DESC), CHECK (ref_id > 0), " +
		"FOREIGN KEY (ref_id) REFERENCES parent(id) ON DELETE SET DEFAULT ON UPDATE NO ACTION" +
		") WITHOUT ROWID, STRICT"
	stmt := sql_t_parse_one(t, sql, &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Create_Table, "create table kind")
	if stmt == nil {
		return
	}
	ct, ok := stmt.data.(Create_Table_Stmt)
	testing.expect(t, ok && ct.temporary && ct.if_not_exists && ct.schema == "main" && ct.name == "tx", "create header")
	testing.expect(t, ct.without_rowid && ct.strict && ct.as_select == STMT_NONE, "table options")
	testing.expect_value(t, ct.column_count, 5)
	testing.expect_value(t, ct.constraint_count, 4)
	if ct.column_count == 5 {
		c0 := ast.columns[ct.column_start]
		c1 := ast.columns[ct.column_start + 1]
		c2 := ast.columns[ct.column_start + 2]
		c3 := ast.columns[ct.column_start + 3]
		c4 := ast.columns[ct.column_start + 4]
		testing.expect(t, c0.name == "id" && c0.type_name == "INTEGER" && c0.primary_key && c0.auto_increment, "col id")
		testing.expect(t, c1.name == "name" && c1.type_name == "TEXT" && c1.not_null && c1.unique && c1.collation == "NOCASE" && c1.has_default, "col name")
		testing.expect(t, c2.name == "score" && c2.type_name == "REAL" && c2.has_check && c2.has_default, "col score")
		testing.expect(t, c3.name == "ref_id" && c3.ref_table == "parent" && c3.ref_col_count == 1, "col ref")
		testing.expect(t, c3.on_delete == .Cascade && c3.on_update == .Set_Null, "col fk actions")
		testing.expect(t, c4.name == "total" && c4.generated && c4.generated_stored && c4.generated_expr != EXPR_NONE, "col generated")
	}
	if ct.constraint_count == 4 {
		t0 := ast.table_constraints[ct.constraint_start]
		t1 := ast.table_constraints[ct.constraint_start + 1]
		t2 := ast.table_constraints[ct.constraint_start + 2]
		t3 := ast.table_constraints[ct.constraint_start + 3]
		testing.expect(t, t0.kind == .Primary_Key && t0.name == "pk" && t0.col_count == 2, "pk constraint")
		testing.expect(t, t1.kind == .Unique && t1.col_count == 1, "unique constraint")
		testing.expect(t, t2.kind == .Check && t2.check_expr != EXPR_NONE, "check constraint")
		testing.expect(t, t3.kind == .Foreign_Key && t3.col_count == 1 && t3.ref_table == "parent", "fk constraint")
		testing.expect(t, t3.on_delete == .Set_Default && t3.on_update == .No_Action, "fk actions")
	}
	stmt = sql_t_parse_one(t, "CREATE TABLE sqlite_sequence(name,seq)", &ast)
	ct, ok = stmt.data.(Create_Table_Stmt)
	testing.expect(t, ok && ct.column_count == 2 && ast.columns[ct.column_start].type_name == "", "typeless columns")
	stmt = sql_t_parse_one(t, "CREATE TABLE t AS SELECT 1", &ast)
	ct, ok = stmt.data.(Create_Table_Stmt)
	testing.expect(t, ok && ct.as_select != STMT_NONE, "create table as select")
}

@(test)
test_sql_parser_ddl_index_view_drop :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	stmt := sql_t_parse_one(t,
		"CREATE TEMP UNIQUE INDEX IF NOT EXISTS main.idx ON t1(lower(name) COLLATE NOCASE DESC, age + 1) WHERE name IS NOT NULL", &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Create_Index, "index kind")
	if stmt != nil {
		ci, ok := stmt.data.(Create_Index_Stmt)
		testing.expect(t, ok && ci.temporary && ci.unique && ci.if_not_exists, "index flags")
		testing.expect(t, ci.schema == "main" && ci.name == "idx" && ci.table == "t1", "index names")
		testing.expect(t, ci.col_count == 2 && ci.where_expr != EXPR_NONE, "index cols where")
		if ci.col_count == 2 {
			col0 := ast.index_cols[ci.col_start]
			col1 := ast.index_cols[ci.col_start + 1]
			testing.expect(t, col0.desc && col1.desc == false, "index desc")
			_, call_ok := ast_expr(&ast, col0.expr).data.(Call_Expr)
			testing.expect(t, call_ok && col0.collation == "NOCASE", "index function expression")
			bin, bin_ok := sql_t_bin(ast_expr(&ast, col1.expr))
			testing.expect(t, bin_ok && bin.op == .Add, "index arithmetic expression")
		}
	}
	stmt = sql_t_parse_one(t,
		"CREATE VIEW IF NOT EXISTS main.v(a, b) AS WITH cte AS (SELECT 1, 2) SELECT * FROM cte UNION SELECT 3, 4 ORDER BY 1", &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Create_View, "view kind")
	if stmt != nil {
		cv, ok := stmt.data.(Create_View_Stmt)
		testing.expect(t, ok && cv.if_not_exists && cv.schema == "main" && cv.name == "v", "view header")
		testing.expect(t, cv.column_count == 2 && cv.select_stmt != STMT_NONE, "view body")
		inner := ast_stmt(&ast, cv.select_stmt)
		sel, sel_ok := sql_t_select_of(t, inner)
		testing.expect(t, sel_ok && sel.cte_count == 1 && sel.compound_op == .Union, "view select")
	}
	drop_sqls := []string{
		"DROP TABLE IF EXISTS main.a",
		"DROP INDEX b",
		"DROP VIEW main.c",
		"DROP TRIGGER d",
	}
	want_kinds := []Drop_Object_Kind{.Table, .Index, .View, .Trigger}
	for sql, i in drop_sqls {
		stmt = sql_t_parse_one(t, sql, &ast)
		testing.expect(t, stmt != nil && stmt.kind == .Drop, "drop kind")
		if stmt == nil {
			continue
		}
		dr, ok := stmt.data.(Drop_Stmt)
		testing.expect(t, ok && dr.kind == want_kinds[i], "drop object kind")
		if i == 0 {
			testing.expect(t, dr.if_exists && dr.schema == "main" && dr.name == "a", "drop if exists schema")
		}
	}
}

@(test)
test_sql_parser_transactions_pragma_explain :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	stmt := sql_t_parse_one(t, "BEGIN IMMEDIATE TRANSACTION", &ast)
	begin, ok := stmt.data.(Begin_Stmt)
	testing.expect(t, ok && begin.mode == .Immediate, "begin immediate")
	stmt = sql_t_parse_one(t, "BEGIN EXCLUSIVE", &ast)
	begin, ok = stmt.data.(Begin_Stmt)
	testing.expect(t, ok && begin.mode == .Exclusive, "begin exclusive")
	stmt = sql_t_parse_one(t, "BEGIN DEFERRED", &ast)
	begin, ok = stmt.data.(Begin_Stmt)
	testing.expect(t, ok && begin.mode == .Deferred, "begin deferred")
	stmt = sql_t_parse_one(t, "COMMIT TRANSACTION", &ast)
	commit, cok := stmt.data.(Commit_Stmt)
	testing.expect(t, cok && commit.has_transaction, "commit transaction")
	stmt = sql_t_parse_one(t, "END", &ast)
	testing.expect(t, stmt != nil && stmt.kind == .Commit, "end commit")
	stmt = sql_t_parse_one(t, "ROLLBACK TO SAVEPOINT sp", &ast)
	rb, rok := stmt.data.(Rollback_Stmt)
	testing.expect(t, rok && rb.savepoint == "sp", "rollback to savepoint")
	stmt = sql_t_parse_one(t, "SAVEPOINT sp", &ast)
	sp, sok := stmt.data.(Savepoint_Stmt)
	testing.expect(t, sok && sp.name == "sp", "savepoint")
	stmt = sql_t_parse_one(t, "RELEASE SAVEPOINT sp", &ast)
	rel, relok := stmt.data.(Release_Stmt)
	testing.expect(t, relok && rel.has_savepoint && rel.name == "sp", "release savepoint")

	stmt = sql_t_parse_one(t, "PRAGMA foreign_keys = ON", &ast)
	pr, prok := stmt.data.(Pragma_Stmt)
	testing.expect(t, prok && pr.schema == "" && pr.name == "foreign_keys" && pr.value_kind == .Name && pr.value == "ON", "pragma eq on")
	stmt = sql_t_parse_one(t, "PRAGMA main.cache_size = -2000", &ast)
	pr, prok = stmt.data.(Pragma_Stmt)
	testing.expect(t, prok && pr.schema == "main" && pr.name == "cache_size" && pr.value_kind == .Number && pr.value == "-2000", "pragma signed number")
	stmt = sql_t_parse_one(t, "PRAGMA table_info('t')", &ast)
	pr, prok = stmt.data.(Pragma_Stmt)
	testing.expect(t, prok && pr.parenthesized && pr.value_kind == .String && pr.value == "t", "pragma call string")
	stmt = sql_t_parse_one(t, "PRAGMA journal_mode", &ast)
	pr, prok = stmt.data.(Pragma_Stmt)
	testing.expect(t, prok && !pr.has_value && pr.name == "journal_mode", "pragma no value")

	stmt = sql_t_parse_one(t, "EXPLAIN SELECT 1", &ast)
	ex, ex_ok := stmt.data.(Explain_Stmt)
	testing.expect(t, ex_ok && !ex.query_plan && ex.stmt != STMT_NONE, "explain")
	stmt = sql_t_parse_one(t, "EXPLAIN QUERY PLAN INSERT INTO t VALUES (1)", &ast)
	ex, ex_ok = stmt.data.(Explain_Stmt)
	testing.expect(t, ex_ok && ex.query_plan, "explain query plan")
	if ex_ok {
		inner := ast_stmt(&ast, ex.stmt)
		testing.expect(t, inner != nil && inner.kind == .Insert, "explain inner stmt")
	}

	stmts, perr := parse_sql(";;SELECT 1; INSERT INTO t VALUES (1); ; ", &ast)
	testing.expect_value(t, perr.err, Error.None)
	testing.expect_value(t, len(stmts), 2)
	if len(stmts) == 2 {
		testing.expect_value(t, ast_stmt(&ast, stmts[0]).kind, Stmt_Kind.Select)
		testing.expect_value(t, ast_stmt(&ast, stmts[1]).kind, Stmt_Kind.Insert)
	}
}

@(test)
test_sql_parser_errors_and_reset :: proc(t: ^testing.T) {
	ast := AST{}
	defer ast_destroy(&ast)
	bad_sqls := []string{
		"",
		"SELECT",
		"SELECT FROM t",
		"SELECT * FROM t WHERE",
		"SELECT 1 +",
		"CREATE TABLE",
		"CREATE TABLE t (",
		"CREATE TABLE t (a INT",
		"INSERT INTO",
		"UPDATE t SET",
		"DELETE FROM",
		"DROP TABLE",
		"WITH c AS (SELECT 1)",
		"EXPLAIN",
		"SELECT CAST(x AS)",
		"SELECT 'unterminated",
		"SELECT /* open",
		"SELECT 0x",
		"SELECT 1e",
		"SELECT #",
		"SELECT ()",
		"SELECT CASE END",
		"SELECT f(",
		"SELECT * FROM t JOIN u ON",
		"SELECT 1 UNION",
		"PRAGMA x =",
		"SELECT `unterminated",
	}
	for sql in bad_sqls {
		stmts, perr := parse_sql(sql, &ast)
		if sql == "" {
			testing.expect_value(t, perr.err, Error.None)
			testing.expect_value(t, len(stmts), 0)
			continue
		}
		testing.expectf(t, perr.err != .None, "expected error for %q", sql)
		testing.expect_value(t, len(stmts), 0)
		testing.expect(t, perr.message != "" && perr.line >= 1 && perr.col >= 1, "error fields")
		stmt := ast_stmt(&ast, Stmt_Id(1))
		testing.expect(t, stmt == nil, "AST cleared after error")
	}
	stmts, perr := parse_sql("SELECT 'unterminated", &ast)
	testing.expect(t, perr.err == .Unterminated_Literal && len(stmts) == 0, "unterminated literal error")

	nested_prefix := "SELECT "
	nested := make([]u8, len(nested_prefix) + 200 * 2 + 1, context.allocator)
	defer delete(nested)
	for i in 0 ..< len(nested_prefix) {
		nested[i] = nested_prefix[i]
	}
	nested[200 + len(nested_prefix)] = '1'
	for i in 0 ..< 200 {
		nested[len(nested_prefix) + i] = '('
		nested[len(nested_prefix) + 200 + 1 + i] = ')'
	}
	stmts, perr = parse_sql(string(nested[:]), &ast)
	testing.expect(t, perr.err == .Nesting_Too_Deep && len(stmts) == 0, "deep nesting guard")

	// Reuse the same AST after errors and a fresh zero-init AST.
	stmts, perr = parse_sql("SELECT 1", &ast)
	testing.expect(t, perr.err == .None && len(stmts) == 1, "reuse after errors")
	zero: AST
	stmts, perr = parse_sql("SELECT 2", &zero)
	testing.expect(t, perr.err == .None && len(stmts) == 1, "zero-init AST")
	ast_destroy(&zero)
	ast_destroy(&zero)
}

@(private)
sql_t_run_python :: proc(t: ^testing.T, path, script: string) {
	_ = os.remove(path)
	st, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{command = []string{"python3", "-c", script, path}},
		context.allocator,
	)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	if perr != nil || st.exit_code != 0 {
		fmt.eprintln("python sqlite3 script failed:", perr, st.exit_code, string(stderr))
	}
	testing.expect(t, perr == nil && st.exit_code == 0, "python sqlite3 script")
}

@(test)
test_sql_parser_live_schema :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sql_parser_schema.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE users(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL DEFAULT '', age INT CHECK(age IS NULL OR age >= 0));
CREATE TABLE orders(id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, total DECIMAL(10, 2) DEFAULT 0, note TEXT COLLATE NOCASE);
CREATE UNIQUE INDEX idx_users_name ON users(name COLLATE NOCASE DESC) WHERE name <> '';
CREATE INDEX idx_orders_user ON orders(user_id, (total + 1));
CREATE VIEW v_user_totals AS SELECT u.id, u.name, sum(o.total) AS total FROM users u LEFT JOIN orders o ON o.user_id = u.id GROUP BY u.id HAVING sum(o.total) > 0 ORDER BY total DESC NULLS LAST;
CREATE VIEW v_compound AS WITH x(a) AS (SELECT 1 UNION ALL SELECT 2) SELECT a FROM x UNION SELECT 3 ORDER BY 1 LIMIT 5;
""")
con.commit()
con.close()
`
	sql_t_run_python(t, path, script)
	r: Reader
	testing.expect_value(t, reader_open_file(&r, path), Error.None)
	defer _ = reader_close(&r)
	entries, serr := read_schema(&r, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_entries_destroy(entries, context.allocator)
	testing.expect(t, len(entries) >= 7, "schema entries")
	ast := AST{}
	defer ast_destroy(&ast)
	for entry in entries {
		if len(entry.sql) == 0 {
			continue
		}
		stmts, perr := parse_sql(entry.sql, &ast)
		if perr.err != .None {
			testing.expectf(t, false, "schema parse %s failed: %s", entry.name, perr.message)
			continue
		}
		testing.expect_value(t, len(stmts), 1)
		if len(stmts) != 1 {
			continue
		}
		stmt := ast_stmt(&ast, stmts[0])
		switch entry.kind {
		case "table":
			testing.expect(t, stmt.kind == .Create_Table, "table DDL kind")
			ct, ok := stmt.data.(Create_Table_Stmt)
			if !ok {
				continue
			}
			if entry.name == "users" {
				testing.expect(t, ct.column_count == 3, "users columns")
				testing.expect(t, ast.columns[ct.column_start].name == "id" && ast.columns[ct.column_start].auto_increment, "users id")
			} else if entry.name == "sqlite_sequence" {
				testing.expect(t, ct.column_count == 2, "sqlite_sequence columns")
				testing.expect(t, ast.columns[ct.column_start].type_name == "", "sqlite_sequence typeless")
			}
		case "index":
			testing.expect(t, stmt.kind == .Create_Index, "index DDL kind")
			ci, ok := stmt.data.(Create_Index_Stmt)
			if !ok {
				continue
			}
			if entry.name == "idx_users_name" {
				testing.expect(t, ci.unique && ci.col_count == 1 && ci.where_expr != EXPR_NONE, "idx_users_name")
			} else if entry.name == "idx_orders_user" {
				testing.expect(t, ci.col_count == 2, "idx_orders_user")
			}
		case "view":
			testing.expect(t, stmt.kind == .Create_View, "view DDL kind")
			cv, ok := stmt.data.(Create_View_Stmt)
			if !ok {
				continue
			}
			inner := ast_stmt(&ast, cv.select_stmt)
			sel, sel_ok := sql_t_select_of(t, inner)
			if entry.name == "v_user_totals" {
				testing.expect(t, sel_ok && sel.from_count == 2 && ast.from_items[sel.from_start + 1].join == .Left, "v_user_totals join")
				testing.expect(t, sel_ok && sel.order_count == 1 && ast.order_terms[sel.order_start].desc, "v_user_totals order")
			} else if entry.name == "v_compound" {
				testing.expect(t, sel_ok && sel.cte_count == 1 && sel.compound_op == .Union, "v_compound")
			}
		}
	}
}

