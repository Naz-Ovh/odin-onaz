// Write statement preparation dispatch, transaction statements and high-tier
// exec/with_transaction helpers built only on prepare/step.
package sqlite

import "base:runtime"

@(require_results)
write_kind_supported :: proc(kind: Stmt_Kind) -> bool {
	switch kind {
	case .Insert, .Update, .Delete, .Create_Table, .Create_Index, .Drop,
		.Begin, .Commit, .Rollback, .Savepoint, .Release:
		return true
	case .Select, .Create_View, .Pragma, .Explain:
		return false
	}
	return false
}

@(require_results)
compile_write_prepare :: proc(s: ^Prepared_Stmt, db: ^DB, stmt_id: Stmt_Id) -> Error {
	stmt := ast_stmt(&s.ast, stmt_id)
	if stmt == nil {
		return .Syntax_Error
	}
	switch value in stmt.data {
	case Insert_Stmt:
		if value.cte_count > 0 || value.select_stmt != STMT_NONE ||
			value.upsert_count > 0 || value.returning_count > 0 {
			return .Unsupported_Query
		}
		if value.has_values {
			return compile_insert_values_program(s, value)
		}
		if value.default_values {
			return .None
		}
		return .Unsupported_Query
	case Update_Stmt:
		return compile_update_program(s, db, value)
	case Delete_Stmt:
		return compile_delete_program(s, db, value)
	case Create_Table_Stmt, Create_Index_Stmt, Drop_Stmt, Begin_Stmt,
		Commit_Stmt, Rollback_Stmt, Savepoint_Stmt, Release_Stmt:
		return .None
	case Select_Stmt, Create_View_Stmt, Pragma_Stmt, Explain_Stmt:
		return .Unsupported_Query
	}
	return .Unsupported_Query
}

@(private, require_results)
execute_txn_stmt :: proc(db: ^DB, stmt: ^Stmt) -> Error {
	switch value in stmt.data {
	case Begin_Stmt:
		if db.explicit_txn {
			return .Tx_Already_Active
		}
		if err := pager_begin(&db.reader.pager); err != .None {
			return err
		}
		db.explicit_txn = true
		db.txn_from_begin = true
		return .None
	case Commit_Stmt:
		if !db.explicit_txn {
			return .Tx_Not_Active
		}
		err := pager_commit(&db.reader.pager)
		db.explicit_txn = false
		db.txn_from_begin = false
		db.reader.header = pager_header(&db.reader.pager)
		return err
	case Rollback_Stmt:
		if value.savepoint != "" {
			return sql_rollback_to(db, value.savepoint)
		}
		if !db.explicit_txn {
			return .Tx_Not_Active
		}
		err := pager_rollback(&db.reader.pager)
		db.explicit_txn = false
		db.txn_from_begin = false
		db.reader.header = pager_header(&db.reader.pager)
		if err != .None {
			return err
		}
		return db_refresh_catalog(db)
	case Savepoint_Stmt:
		return sql_savepoint(db, value.name)
	case Release_Stmt:
		return sql_release(db, value.name)
	case Insert_Stmt, Update_Stmt, Delete_Stmt, Create_Table_Stmt,
		Drop_Stmt, Select_Stmt, Create_Index_Stmt, Create_View_Stmt,
		Pragma_Stmt, Explain_Stmt:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

@(private, require_results)
write_finish_error :: proc(s: ^Prepared_Stmt, err: Error) -> (Step_Result, Error) {
	vm := &s.vm
	vm.started = true
	vm.done = true
	if err != .None {
		vm.failed = true
		vm.fail_err = err
		return .Done, err
	}
	vm.failed = false
	vm.fail_err = .None
	return .Done, .None
}

// stmt_write_step executes one write/DDL/transaction prepared statement.
@(require_results)
stmt_write_step :: proc(s: ^Prepared_Stmt) -> (Step_Result, Error) {
	if s == nil || s.db == nil {
		return .Done, .Invalid_Argument
	}
	db := s.db
	if !db.writable {
		return .Done, .Read_Only
	}
	if s.vm.done {
		if s.vm.failed {
			return .Done, s.vm.fail_err
		}
		return .Done, .None
	}
	stmt := ast_stmt(&s.ast, s.write_stmt_id)
	if stmt == nil {
		return write_finish_error(s, .Invalid_Argument)
	}
	kind := stmt.kind
	if kind == .Begin || kind == .Commit || kind == .Rollback ||
		kind == .Savepoint || kind == .Release {
		err := execute_txn_stmt(db, stmt)
		return write_finish_error(s, err)
	}
	if !db.explicit_txn {
		if berr := pager_begin(&db.reader.pager); berr != .None {
			return write_finish_error(s, berr)
		}
	}
	db.last_changes = 0
	s.write_alloc = s.allocator
	switch kind {
	case .Insert, .Update, .Delete, .Create_Table, .Create_Index, .Drop:
		if aerr := arena_ensure(&s.write_scratch, s.allocator); aerr != .None {
			return write_finish_error(s, aerr)
		}
		arena_free_all(&s.write_scratch)
		s.write_alloc = s.write_scratch.alloc
	case .Select, .Create_View, .Begin, .Commit, .Rollback,
		.Savepoint, .Release, .Pragma, .Explain:
	}
	err: Error = .None
	switch kind {
	case .Insert, .Update, .Delete:
		err = execute_dml_statement(s, stmt)
	case .Create_Table, .Create_Index, .Drop:
		err = execute_ddl_statement(s, stmt)
	case .Select, .Create_View, .Begin, .Commit, .Rollback,
		.Savepoint, .Release, .Pragma, .Explain:
		err = .Unsupported_Query
	}
	if !db.explicit_txn {
		if err == .None {
			cerr := pager_commit(&db.reader.pager)
			if cerr != .None {
				err = cerr
				_ = pager_rollback(&db.reader.pager)
				_ = db_refresh_catalog(db)
			}
		} else {
			_ = pager_rollback(&db.reader.pager)
			_ = db_refresh_catalog(db)
		}
	}
	db.reader.header = pager_header(&db.reader.pager)
	return write_finish_error(s, err)
}

@(private, require_results)
exec_one_statement :: proc(db: ^DB, sql: string, allocator: runtime.Allocator) -> Error {
	st, perr := prepare(db, sql, allocator)
	if perr != .None {
		return perr
	}
	defer stmt_finalize(&st)
	for {
		res, serr := step(&st)
		if serr != .None {
			return serr
		}
		if res == .Done {
			return .None
		}
	}
}

// exec runs every semicolon-separated statement in sql.
@(require_results)
exec :: proc(db: ^DB, sql: string, allocator := context.allocator) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if len(sql) == 0 {
		return .None
	}
	lex: Lexer
	lexer_init(&lex, sql)
	start := -1
	for {
		tok := lexer_next(&lex)
		if tok.kind == .Invalid {
			if lex.last_err != .None {
				return lex.last_err
			}
			return .Syntax_Error
		}
		if tok.kind == .EOF {
			break
		}
		if start < 0 {
			if tok.kind == .Semicolon {
				continue
			}
			start = tok.pos
		}
		if tok.kind == .Semicolon {
			if err := exec_one_statement(db, sql[start:tok.pos], allocator); err != .None {
				return err
			}
			start = -1
		}
	}
	if start >= 0 {
		if err := exec_one_statement(db, sql[start:], allocator); err != .None {
			return err
		}
	}
	return .None
}

// last_insert_rowid returns the rowid of the last successful INSERT.
@(require_results)
last_insert_rowid :: proc(db: ^DB) -> i64 {
	if db == nil {
		return 0
	}
	return db.last_rowid
}

// changes returns the number of rows changed by the most recent DML statement.
@(require_results)
changes :: proc(db: ^DB) -> i64 {
	if db == nil {
		return 0
	}
	return db.last_changes
}

// with_transaction runs fn inside BEGIN/COMMIT, rolling back on error.
@(require_results)
with_transaction :: proc(
	db: ^DB,
	user_data: rawptr,
	fn: proc(db: ^DB, user_data: rawptr) -> Error,
) -> Error {
	if db == nil || fn == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if db.explicit_txn {
		return .Tx_Already_Active
	}
	if berr := exec(db, "BEGIN", db.allocator); berr != .None {
		return berr
	}
	ferr := fn(db, user_data)
	if ferr != .None {
		_ = exec(db, "ROLLBACK", db.allocator)
		return ferr
	}
	if cerr := exec(db, "COMMIT", db.allocator); cerr != .None {
		_ = exec(db, "ROLLBACK", db.allocator)
		return cerr
	}
	return .None
}
