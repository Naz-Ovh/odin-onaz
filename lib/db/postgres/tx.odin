// Blocking transactions, savepoints and with_transaction over Conn.
package postgres

// Isolation_Level selects the SQL transaction isolation level.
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
	deferrable: bool,
}

// Tx is one active transaction handle bound to a Conn.
Tx :: struct {
	conn:   ^Conn,
	active: bool,
}

// tx_begin starts a transaction, rejecting a connection already in one.
@(require_results)
tx_begin :: proc(c: ^Conn, opts := Tx_Options{}) -> (tx: Tx, err: Error) {
	if c == nil {
		return {}, .Invalid_Argument
	}
	if c.core.state != .Ready {
		return {}, .Invalid_State
	}
	if c.core.transaction_status != 'I' {
		return {}, .Tx_Already_Active
	}
	cmd_buf: [128]u8
	pos := 0
	pos = _tx_append(cmd_buf[:], pos, "BEGIN")
	switch opts.isolation {
	case .Default:
	case .Read_Uncommitted:
		pos = _tx_append(cmd_buf[:], pos, " ISOLATION LEVEL READ UNCOMMITTED")
	case .Read_Committed:
		pos = _tx_append(cmd_buf[:], pos, " ISOLATION LEVEL READ COMMITTED")
	case .Repeatable_Read:
		pos = _tx_append(cmd_buf[:], pos, " ISOLATION LEVEL REPEATABLE READ")
	case .Serializable:
		pos = _tx_append(cmd_buf[:], pos, " ISOLATION LEVEL SERIALIZABLE")
	}
	if opts.read_only {
		pos = _tx_append(cmd_buf[:], pos, " READ ONLY")
	}
	if opts.deferrable {
		pos = _tx_append(cmd_buf[:], pos, " DEFERRABLE")
	}
	if berr := exec(c, string(cmd_buf[:pos])); berr != .None {
		return {}, berr
	}
	tx.conn = c
	tx.active = true
	return tx, .None
}

// tx_commit commits an active transaction and marks it inactive.
@(require_results)
tx_commit :: proc(tx: ^Tx) -> Error {
	if !_tx_active(tx) {
		return .Tx_Not_Active
	}
	err := exec(tx.conn, "COMMIT")
	tx.active = false
	return err
}

// tx_rollback rolls back an active transaction and marks it inactive.
@(require_results)
tx_rollback :: proc(tx: ^Tx) -> Error {
	if !_tx_active(tx) {
		return .Tx_Not_Active
	}
	err := exec(tx.conn, "ROLLBACK")
	tx.active = false
	return err
}

// tx_savepoint creates a savepoint with an identifier-quoted name.
@(require_results)
tx_savepoint :: proc(tx: ^Tx, name: string) -> Error {
	return _tx_ident_command(tx, "SAVEPOINT ", name)
}

// tx_release releases a savepoint with an identifier-quoted name.
@(require_results)
tx_release :: proc(tx: ^Tx, name: string) -> Error {
	return _tx_ident_command(tx, "RELEASE SAVEPOINT ", name)
}

// tx_rollback_to rolls back to a savepoint with an identifier-quoted name.
@(require_results)
tx_rollback_to :: proc(tx: ^Tx, name: string) -> Error {
	return _tx_ident_command(tx, "ROLLBACK TO SAVEPOINT ", name)
}

// with_transaction begins a transaction, runs fn, commits on success or rolls back on error.
@(require_results)
with_transaction :: proc(
	c: ^Conn,
	opts: Tx_Options,
	user_data: rawptr,
	fn: proc(tx: ^Tx, user_data: rawptr) -> Error,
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
		if rerr := tx_rollback(&tx); rerr != .None {
			return rerr
		}
		return ferr
	}
	return tx_commit(&tx)
}

@(private)
_tx_active :: proc(tx: ^Tx) -> bool {
	return tx != nil && tx.conn != nil && tx.active
}

@(private)
_tx_append :: proc(buf: []u8, pos: int, s: string) -> int {
	if pos < 0 || pos + len(s) > len(buf) {
		return pos
	}
	copy(buf[pos:], transmute([]byte)s)
	return pos + len(s)
}

@(private)
_tx_ident_command :: proc(tx: ^Tx, prefix, name: string) -> Error {
	if !_tx_active(tx) {
		return .Tx_Not_Active
	}
	alloc := _conn_alloc(tx.conn)
	qbuf: [256]u8
	qn, qerr := quote_ident_into(qbuf[:], name)
	if qerr == .Output_Too_Small {
		quoted, aerr := quote_ident(name, alloc)
		if aerr != .None {
			return aerr
		}
		defer delete(quoted, alloc)
		cmd, merr := make([]u8, len(prefix) + len(quoted), alloc)
		if merr != nil {
			return .Out_Of_Memory
		}
		defer delete(cmd, alloc)
		copy(cmd, transmute([]byte)prefix)
		copy(cmd[len(prefix):], transmute([]byte)quoted)
		return exec(tx.conn, string(cmd))
	}
	if qerr != .None {
		return qerr
	}
	cmd_buf: [320]u8
	if len(prefix) + qn > len(cmd_buf) {
		return .Output_Too_Small
	}
	copy(cmd_buf[:], transmute([]byte)prefix)
	copy(cmd_buf[len(prefix):], qbuf[:qn])
	return exec(tx.conn, string(cmd_buf[:len(prefix) + qn]))
}
