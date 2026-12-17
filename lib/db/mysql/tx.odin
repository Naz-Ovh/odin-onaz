package mysql

// Isolation_Level selects the transaction isolation level for tx_begin.
Isolation_Level :: enum u8 {
	Default,
	Read_Uncommitted,
	Read_Committed,
	Repeatable_Read,
	Serializable,
}

// Tx_Options configures tx_begin.
Tx_Options :: struct {
	isolation: Isolation_Level,
	read_only: bool,
}

// Tx tracks one active transaction on a Conn.
Tx :: struct {
	conn:   ^Conn,
	active: bool,
}

@(private)
isolation_sql :: proc(level: Isolation_Level) -> string {
	switch level {
	case .Default:          return ""
	case .Read_Uncommitted: return "READ UNCOMMITTED"
	case .Read_Committed:   return "READ COMMITTED"
	case .Repeatable_Read:  return "REPEATABLE READ"
	case .Serializable:     return "SERIALIZABLE"
	}
	return ""
}

// tx_begin starts a transaction with optional isolation level and read-only mode.
@(require_results)
tx_begin :: proc(tx: ^Tx, conn: ^Conn, opts := Tx_Options{}) -> Error {
	if tx == nil || conn == nil {
		return .Invalid_Argument
	}
	if tx.active {
		return .Tx_Already_Active
	}
	if !conn.connected || conn.core.state != .Ready {
		return .Invalid_State
	}
	if opts.isolation != .Default {
		iso := isolation_sql(opts.isolation)
		buf: [96]u8 = {}
		prefix := "SET TRANSACTION ISOLATION LEVEL "
		copy(buf[:len(prefix)], prefix)
		copy(buf[len(prefix):], iso)
		if err := exec(conn, string(buf[:len(prefix) + len(iso)])); err != .None {
			return err
		}
	}
	start := "START TRANSACTION"
	if opts.read_only {
		start = "START TRANSACTION READ ONLY"
	}
	if err := exec(conn, start); err != .None {
		return err
	}
	tx.conn = conn
	tx.active = true
	return .None
}

// tx_commit commits the active transaction and clears tx.
@(require_results)
tx_commit :: proc(tx: ^Tx) -> Error {
	if tx == nil {
		return .Invalid_Argument
	}
	if !tx.active || tx.conn == nil {
		return .Tx_Not_Active
	}
	if err := exec(tx.conn, "COMMIT"); err != .None {
		return err
	}
	tx^ = {}
	return .None
}

// tx_rollback rolls back the active transaction and clears tx.
@(require_results)
tx_rollback :: proc(tx: ^Tx) -> Error {
	if tx == nil {
		return .Invalid_Argument
	}
	if !tx.active || tx.conn == nil {
		return .Tx_Not_Active
	}
	if err := exec(tx.conn, "ROLLBACK"); err != .None {
		return err
	}
	tx^ = {}
	return .None
}

@(private)
tx_savepoint_command :: proc(tx: ^Tx, prefix: string, name: string) -> Error {
	if tx == nil {
		return .Invalid_Argument
	}
	if !tx.active || tx.conn == nil {
		return .Tx_Not_Active
	}
	buf: [192]u8 = {}
	if len(prefix) + 2 > len(buf) {
		return .Output_Too_Small
	}
	copy(buf[:len(prefix)], prefix)
	n, qerr := quote_ident_into(buf[len(prefix):], name)
	if qerr != .None {
		return qerr
	}
	return exec(tx.conn, string(buf[:len(prefix) + n]))
}

// tx_savepoint creates a named savepoint in the active transaction.
@(require_results)
tx_savepoint :: proc(tx: ^Tx, name: string) -> Error {
	return tx_savepoint_command(tx, "SAVEPOINT ", name)
}

// tx_release releases a named savepoint in the active transaction.
@(require_results)
tx_release :: proc(tx: ^Tx, name: string) -> Error {
	return tx_savepoint_command(tx, "RELEASE SAVEPOINT ", name)
}

// tx_rollback_to rolls back to a named savepoint in the active transaction.
@(require_results)
tx_rollback_to :: proc(tx: ^Tx, name: string) -> Error {
	return tx_savepoint_command(tx, "ROLLBACK TO SAVEPOINT ", name)
}

// Tx_Callback is the body of with_transaction.
Tx_Callback :: proc(tx: ^Tx, user_data: rawptr) -> Error

// with_transaction runs fn inside a transaction, committing on success and rolling back on error.
@(require_results)
with_transaction :: proc(
	conn: ^Conn,
	user_data: rawptr,
	fn: Tx_Callback,
	opts := Tx_Options{},
) -> Error {
	if conn == nil || fn == nil {
		return .Invalid_Argument
	}
	tx: Tx
	if err := tx_begin(&tx, conn, opts); err != .None {
		return err
	}
	if ferr := fn(&tx, user_data); ferr != .None {
		if rerr := tx_rollback(&tx); rerr != .None {
			return rerr
		}
		return ferr
	}
	if cerr := tx_commit(&tx); cerr != .None {
		if rerr := tx_rollback(&tx); rerr != .None {
			return rerr
		}
		return cerr
	}
	return .None
}
