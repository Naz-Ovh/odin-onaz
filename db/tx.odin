// Tagged-union transaction handle, savepoints and with_transaction across drivers.
package db

import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

// Isolation_Level selects the SQL transaction isolation level.
Isolation_Level :: enum u8 {
	Default,
	Read_Uncommitted,
	Read_Committed,
	Repeatable_Read,
	Serializable,
}

// Tx_Options configures tx_begin and with_transaction.
Tx_Options :: struct {
	isolation: Isolation_Level,
	read_only: bool,
	deferrable: bool,
}

// PG_Tx_State holds the native PostgreSQL transaction handle.
PG_Tx_State :: struct {
	conn: ^postgres.Conn,
	tx:   postgres.Tx,
}

// MySQL_Tx_State holds the native MySQL transaction handle.
MySQL_Tx_State :: struct {
	conn: ^mysql.Conn,
	tx:   mysql.Tx,
}

// SQLite_Tx_State marks an active SQLite transaction bound to a DB.
SQLite_Tx_State :: struct {
	conn: ^sqlite.DB,
}

// Turso_Tx_State marks an active Turso transaction bound to a Conn.
Turso_Tx_State :: struct {
	conn: ^turso.Conn,
}

// Tx_State is the tagged union of the four driver transaction states.
Tx_State :: union {
	PG_Tx_State,
	MySQL_Tx_State,
	SQLite_Tx_State,
	Turso_Tx_State,
}

// Tx is one active transaction over any driver.
Tx :: struct {
	conn:   Conn,
	state:  Tx_State,
	active: bool,
}

// Tx_Callback is the body of with_transaction.
Tx_Callback :: proc(tx: ^Tx, user_data: rawptr) -> Error

@(private)
_map_pg_tx_options :: proc(opts: Tx_Options) -> postgres.Tx_Options {
	iso: postgres.Isolation_Level
	switch opts.isolation {
	case .Default: iso = .Default
	case .Read_Uncommitted: iso = .Read_Uncommitted
	case .Read_Committed: iso = .Read_Committed
	case .Repeatable_Read: iso = .Repeatable_Read
	case .Serializable: iso = .Serializable
	}
	return postgres.Tx_Options{
		isolation = iso,
		read_only = opts.read_only,
		deferrable = opts.deferrable,
	}
}

@(private)
_map_mysql_tx_options :: proc(opts: Tx_Options) -> mysql.Tx_Options {
	iso: mysql.Isolation_Level
	switch opts.isolation {
	case .Default: iso = .Default
	case .Read_Uncommitted: iso = .Read_Uncommitted
	case .Read_Committed: iso = .Read_Committed
	case .Repeatable_Read: iso = .Repeatable_Read
	case .Serializable: iso = .Serializable
	}
	return mysql.Tx_Options{isolation = iso, read_only = opts.read_only}
}

// tx_begin starts an explicit transaction and returns a tagged handle.
@(require_results)
tx_begin :: proc(c: Conn, opts := Tx_Options{}) -> (tx: Tx, err: Error) {
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		pgtx, e := postgres.tx_begin(x, _map_pg_tx_options(opts))
		if e != .None {
			return {}, error_from_postgres(e)
		}
		tx.conn = c
		tx.state = PG_Tx_State{conn = x, tx = pgtx}
		tx.active = true
		return tx, .None
	case ^mysql.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		mtx: mysql.Tx
		if e := mysql.tx_begin(&mtx, x, _map_mysql_tx_options(opts)); e != .None {
			return {}, error_from_mysql(e)
		}
		tx.conn = c
		tx.state = MySQL_Tx_State{conn = x, tx = mtx}
		tx.active = true
		return tx, .None
	case ^sqlite.DB:
		if x == nil {
			return {}, .Invalid_Argument
		}
		if e := sqlite.tx_begin(x); e != .None {
			return {}, error_from_sqlite(e)
		}
		tx.conn = c
		tx.state = SQLite_Tx_State{conn = x}
		tx.active = true
		return tx, .None
	case ^turso.Conn:
		if x == nil {
			return {}, .Invalid_Argument
		}
		if e := turso.tx_begin(x); e != .None {
			return {}, error_from_turso(e)
		}
		tx.conn = c
		tx.state = Turso_Tx_State{conn = x}
		tx.active = true
		return tx, .None
	}
	return {}, .Invalid_Argument
}

// tx_commit commits the active transaction.
@(require_results)
tx_commit :: proc(tx: ^Tx) -> Error {
	if tx == nil || !tx.active {
		return .Tx_Not_Active
	}
	switch st in tx.state {
	case PG_Tx_State:
		pgtx := st.tx
		e := postgres.tx_commit(&pgtx)
		tx.active = false
		return error_from_postgres(e)
	case MySQL_Tx_State:
		mtx := st.tx
		e := mysql.tx_commit(&mtx)
		if e == .None {
			tx.active = false
		}
		return error_from_mysql(e)
	case SQLite_Tx_State:
		e := sqlite.tx_commit(st.conn)
		if e == .None {
			tx.active = false
		}
		return error_from_sqlite(e)
	case Turso_Tx_State:
		e := turso.tx_commit(st.conn)
		if e == .None {
			tx.active = false
		}
		return error_from_turso(e)
	}
	return .Invalid_Argument
}

// tx_rollback rolls back the active transaction.
@(require_results)
tx_rollback :: proc(tx: ^Tx) -> Error {
	if tx == nil || !tx.active {
		return .Tx_Not_Active
	}
	switch st in tx.state {
	case PG_Tx_State:
		pgtx := st.tx
		e := postgres.tx_rollback(&pgtx)
		tx.active = false
		return error_from_postgres(e)
	case MySQL_Tx_State:
		mtx := st.tx
		e := mysql.tx_rollback(&mtx)
		if e == .None {
			tx.active = false
		}
		return error_from_mysql(e)
	case SQLite_Tx_State:
		e := sqlite.tx_rollback(st.conn)
		if e == .None {
			tx.active = false
		}
		return error_from_sqlite(e)
	case Turso_Tx_State:
		e := turso.tx_rollback(st.conn)
		if e == .None {
			tx.active = false
		}
		return error_from_turso(e)
	}
	return .Invalid_Argument
}

// tx_savepoint creates a named savepoint inside the active transaction.
@(require_results)
tx_savepoint :: proc(tx: ^Tx, name: string) -> Error {
	if tx == nil || !tx.active {
		return .Tx_Not_Active
	}
	switch st in tx.state {
	case PG_Tx_State:
		pgtx := st.tx
		return error_from_postgres(postgres.tx_savepoint(&pgtx, name))
	case MySQL_Tx_State:
		mtx := st.tx
		return error_from_mysql(mysql.tx_savepoint(&mtx, name))
	case SQLite_Tx_State:
		return error_from_sqlite(sqlite.tx_savepoint(st.conn, name))
	case Turso_Tx_State:
		return error_from_turso(turso.tx_savepoint(st.conn, name))
	}
	return .Invalid_Argument
}

// tx_release releases a named savepoint and all newer savepoints.
@(require_results)
tx_release :: proc(tx: ^Tx, name: string) -> Error {
	if tx == nil || !tx.active {
		return .Tx_Not_Active
	}
	switch st in tx.state {
	case PG_Tx_State:
		pgtx := st.tx
		return error_from_postgres(postgres.tx_release(&pgtx, name))
	case MySQL_Tx_State:
		mtx := st.tx
		return error_from_mysql(mysql.tx_release(&mtx, name))
	case SQLite_Tx_State:
		return error_from_sqlite(sqlite.tx_release(st.conn, name))
	case Turso_Tx_State:
		return error_from_turso(turso.tx_release(st.conn, name))
	}
	return .Invalid_Argument
}

// tx_rollback_to rolls back changes to a named savepoint, keeping it active.
@(require_results)
tx_rollback_to :: proc(tx: ^Tx, name: string) -> Error {
	if tx == nil || !tx.active {
		return .Tx_Not_Active
	}
	switch st in tx.state {
	case PG_Tx_State:
		pgtx := st.tx
		return error_from_postgres(postgres.tx_rollback_to(&pgtx, name))
	case MySQL_Tx_State:
		mtx := st.tx
		return error_from_mysql(mysql.tx_rollback_to(&mtx, name))
	case SQLite_Tx_State:
		return error_from_sqlite(sqlite.tx_rollback_to(st.conn, name))
	case Turso_Tx_State:
		return error_from_turso(turso.tx_rollback_to(st.conn, name))
	}
	return .Invalid_Argument
}

// with_transaction runs fn inside a transaction, committing or rolling back.
@(require_results)
with_transaction :: proc(
	c: Conn,
	user_data: rawptr,
	fn: Tx_Callback,
	opts := Tx_Options{},
) -> Error {
	if fn == nil {
		return .Invalid_Argument
	}
	tx, berr := tx_begin(c, opts)
	if berr != .None {
		return berr
	}
	ferr := fn(&tx, user_data)
	if ferr != .None {
		rerr := tx_rollback(&tx)
		if rerr != .None {
			return rerr
		}
		return ferr
	}
	cerr := tx_commit(&tx)
	if cerr != .None {
		_ = tx_rollback(&tx)
		return cerr
	}
	return .None
}
