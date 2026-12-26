package mysql

import "base:runtime"
import "core:net"
import tls "onaz:crypto/tls"

// Row_Callback receives low-tier events during a streaming query.
Row_Callback :: proc(user: rawptr, ev: Event) -> Error

// Conn is a thin blocking MySQL/MariaDB client connection.
Conn :: struct {
	sock:      net.TCP_Socket,
	has_sock:  bool,
	connected: bool,
	core:      Core,
	tls_hybrid: ^tls.X25519MLKEM768_State,
	allocator: runtime.Allocator,
	rx:        [dynamic]u8,
	rx_len:    int,
	tx:        [dynamic]u8,
	tx_len:    int,
	last_err:  ERR_Packet,
	last_err_msg_buf: [256]u8,
	last_err_state_buf: [8]u8,
}

// conn_init initializes an empty Conn with the caller's allocator.
@(require_results)
conn_init :: proc(c: ^Conn, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	c^ = {}
	c.allocator = a
	c.rx = make([dynamic]u8, 0, 0, a)
	c.tx = make([dynamic]u8, 0, 0, a)
	return .None
}

@(private)
conn_release_hybrid :: proc(c: ^Conn) {
	if c == nil || c.tls_hybrid == nil {
		return
	}
	tls.client_hybrid_state_free(&c.core.tls_client, c.tls_hybrid, c.allocator)
	c.core.cfg.tls_config.hybrid = nil
	c.tls_hybrid = nil
}

// conn_destroy frees Conn buffers and core state; it closes the socket if open.
conn_destroy :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	conn_release_hybrid(c)
	if c.has_sock {
		net.close(c.sock)
		c.has_sock = false
	}
	core_destroy(&c.core)
	delete(c.rx)
	delete(c.tx)
	c^ = {}
}

@(private)
conn_flush_tx :: proc(c: ^Conn) -> Error {
	sent := 0
	for sent < c.tx_len {
		n, serr := net.send_tcp(c.sock, c.tx[sent:c.tx_len])
		if serr != .None || n <= 0 {
			return .IO_Error
		}
		sent += n
	}
	c.tx_len = 0
	return .None
}

@(private)
conn_read_some :: proc(c: ^Conn) -> Error {
	constant :: 16384
	need := c.rx_len + constant
	if len(c.rx) < need {
		resize(&c.rx, need)
	}
	n, rerr := net.recv_tcp(c.sock, c.rx[c.rx_len:need])
	if rerr != .None || n <= 0 {
		return .IO_Error
	}
	c.rx_len += n
	return .None
}

@(private)
conn_shift_rx :: proc(c: ^Conn, consumed: int) {
	if consumed <= 0 {
		return
	}
	rem := c.rx_len - consumed
	if rem > 0 {
		copy(c.rx[:rem], c.rx[consumed:c.rx_len])
	}
	if rem < 0 {
		rem = 0
	}
	c.rx_len = rem
}

@(private)
conn_store_err :: proc(c: ^Conn, ep: ERR_Packet) {
	msg_len := min(len(ep.message), len(c.last_err_msg_buf))
	copy(c.last_err_msg_buf[:msg_len], transmute([]u8)ep.message[:msg_len])
	state_len := min(len(ep.sql_state), len(c.last_err_state_buf))
	copy(c.last_err_state_buf[:state_len], transmute([]u8)ep.sql_state[:state_len])
	c.last_err = ERR_Packet{
		code = ep.code,
		sql_state_marker = ep.sql_state_marker,
		sql_state = string(c.last_err_state_buf[:state_len]),
		message = string(c.last_err_msg_buf[:msg_len]),
	}
}

conn_pump :: proc(c: ^Conn, cb: Row_Callback, user: rawptr, want_ready: bool) -> Error {
	for {
		if c.tx_len > 0 {
			if ferr := conn_flush_tx(c); ferr != .None {
				return ferr
			}
		}
		consumed, sw, ev, ferr := core_feed(&c.core, c.rx[:c.rx_len], c.tx[:])
		if ferr == .Output_Too_Small {
			conn_shift_rx(c, consumed)
			resize(&c.tx, max(len(c.tx) * 2, 1024))
			continue
		}
		if sw > 0 {
			c.tx_len = sw
			if flush_err := conn_flush_tx(c); flush_err != .None {
				return flush_err
			}
		}
		if ferr == .Need_More_Data {
			conn_shift_rx(c, consumed)
			if rerr := conn_read_some(c); rerr != .None {
				return rerr
			}
			continue
		}
		if ferr != .None {
			if ev.kind == .ERR {
				conn_store_err(c, ev.err_packet)
				if cb != nil {
					_ = cb(user, ev)
				}
			}
			conn_shift_rx(c, consumed)
			return ferr
		}
		if cb != nil {
			if cerr := cb(user, ev); cerr != .None {
				conn_shift_rx(c, consumed)
				return cerr
			}
		}
		conn_shift_rx(c, consumed)
		if want_ready && c.core.state == .Ready {
			return .None
		}
		if sw == 0 && consumed == 0 && ev.kind == .None {
			if rerr := conn_read_some(c); rerr != .None {
				return rerr
			}
		}
	}
}

// conn_connect opens a TCP connection and completes the MySQL handshake.
@(require_results)
conn_connect :: proc(c: ^Conn, host: string, port: int, cfg: Client_Config) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	if c.has_sock || c.connected {
		return .Invalid_State
	}
	if c.allocator.procedure == nil {
		if ierr := conn_init(c); ierr != .None {
			return ierr
		}
	}
	local_cfg := cfg
	if local_cfg.use_tls && local_cfg.tls_config.server_name == "" {
		local_cfg.tls_config.server_name = host
	}
	if local_cfg.use_tls && local_cfg.quantum_safe && local_cfg.tls_config.hybrid == nil {
		state, aerr := tls.client_hybrid_state_alloc(c.allocator)
		if aerr != nil {
			return .Out_Of_Memory
		}
		c.tls_hybrid = state
		local_cfg.tls_config.hybrid = state
	}
	if cerr := core_init(&c.core, local_cfg); cerr != .None {
		conn_release_hybrid(c)
		return cerr
	}
	sock, nerr := net.dial_tcp(host, port)
	if nerr != nil {
		conn_release_hybrid(c)
		core_destroy(&c.core)
		return .IO_Error
	}
	c.sock = sock
	c.has_sock = true
	c.rx_len = 0
	c.tx_len = 0
	if len(c.tx) < 65536 {
		resize(&c.tx, 65536)
	}
	if perr := conn_pump(c, nil, nil, true); perr != .None {
		conn_release_hybrid(c)
		net.close(c.sock)
		c.has_sock = false
		core_destroy(&c.core)
		return perr
	}
	c.connected = true
	conn_release_hybrid(c)
	return .None
}

// conn_close sends COM_QUIT when possible and closes the socket without freeing buffers.
conn_close :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	if c.has_sock {
		if c.connected && c.core.state == .Ready {
			if len(c.tx) < 64 {
				resize(&c.tx, 64)
			}
			if bw, werr := write_quit(&c.core, c.tx[:]); werr == .None {
				c.tx_len = bw
				_ = conn_flush_tx(c)
			}
		}
		net.close(c.sock)
		c.has_sock = false
		c.connected = false
	}
	conn_release_hybrid(c)
}

@(private)
conn_write_query :: proc(c: ^Conn, sql: string) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	for {
		if len(c.tx) < 1024 {
			resize(&c.tx, max(len(c.tx), 1024))
		}
		bw, werr := write_query(&c.core, c.tx[:], sql)
		if werr == .Output_Too_Small {
			resize(&c.tx, len(c.tx) * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		c.tx_len = bw
		if ferr := conn_flush_tx(c); ferr != .None {
			c.tx_len = 0
			return ferr
		}
		return .None
	}
}

@(private)
conn_exec_cb :: proc(user: rawptr, ev: Event) -> Error {
	_ = user
	_ = ev
	return .None
}

// conn_exec executes sql and drains all result sets on the low-tier Conn.
@(require_results)
conn_exec :: proc(c: ^Conn, sql: string) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	if werr := conn_write_query(c, sql); werr != .None {
		return werr
	}
	return conn_pump(c, conn_exec_cb, nil, true)
}

// conn_query_stream executes sql and invokes cb for each protocol event.
@(require_results)
conn_query_stream :: proc(c: ^Conn, sql: string, cb: Row_Callback, user: rawptr) -> Error {
	if c == nil || !c.connected || c.core.state != .Ready {
		return .Invalid_State
	}
	if werr := conn_write_query(c, sql); werr != .None {
		return werr
	}
	return conn_pump(c, cb, user, true)
}

// connect opens a new heap Conn using allocator.
@(require_results)
connect :: proc(
	host: string,
	port: int,
	cfg: Client_Config,
	allocator := context.allocator,
) -> (
	conn: ^Conn,
	err: Error,
) {
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	conn = new(Conn, a)
	if conn == nil {
		return nil, .Out_Of_Memory
	}
	if ierr := conn_init(conn, a); ierr != .None {
		free(conn, a)
		return nil, ierr
	}
	if cerr := conn_connect(conn, host, port, cfg); cerr != .None {
		conn_destroy(conn)
		free(conn, a)
		return nil, cerr
	}
	return conn, .None
}

// close gracefully closes and frees a Conn returned by the high-tier connect.
close :: proc(conn: ^Conn) {
	if conn == nil {
		return
	}
	a := conn.allocator
	conn_close(conn)
	conn_destroy(conn)
	free(conn, a)
}

// exec executes sql on a high-tier Conn.
@(require_results)
exec :: proc(conn: ^Conn, sql: string) -> Error {
	return conn_exec(conn, sql)
}

// Query_Result is a high-tier allocated result set; call query_result_destroy when done.
Query_Result :: struct {
	columns:   []Column_Def,
	rows:      [][]Value,
	ok:        OK_Packet,
	allocator: runtime.Allocator,
}

@(private)
query_collect :: proc(
	user: rawptr,
	ev: Event,
) -> Error {
	s := (^Query_Collect)(user)
	if s.done {
		return .None
	}
	#partial switch ev.kind {
	case .Column_Def:
		col := ev.column
		col.catalog, _ = clone_owned_string(col.catalog, s.allocator)
		col.schema, _ = clone_owned_string(col.schema, s.allocator)
		col.table, _ = clone_owned_string(col.table, s.allocator)
		col.org_table, _ = clone_owned_string(col.org_table, s.allocator)
		col.name, _ = clone_owned_string(col.name, s.allocator)
		col.org_name, _ = clone_owned_string(col.org_name, s.allocator)
		append(&s.cols, col)
	case .Text_Row, .Binary_Row:
		row := make([]Value, len(ev.values), s.allocator)
		copy(row, ev.values)
		for i in 0 ..< len(row) {
			if len(row[i].bytes) > 0 {
				row[i].bytes, _ = clone_owned_bytes(row[i].bytes, s.allocator)
			}
		}
		append(&s.rows, row)
	case .Result_Set_End:
		s.done = true
	case .OK:
		s.ok = ev.ok
	case .ERR:
		return .Server_Error
	case .None, .Need_Flush, .Need_TLS, .Ready, .EOF, .Prepare_OK:
	}
	return .None
}

@(private)
clone_owned_string :: proc(s: string, a: runtime.Allocator) -> (out: string, err: runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", .None
	}
	bytes, berr := clone_owned_bytes(transmute([]u8)s, a)
	if berr != .None {
		return "", berr
	}
	return string(bytes), .None
}

@(private)
clone_owned_bytes :: proc(src: []u8, a: runtime.Allocator) -> (out: []u8, err: runtime.Allocator_Error) {
	out, err = make([]u8, len(src), a)
	if err != .None {
		return nil, err
	}
	copy(out, src)
	return out, .None
}

@(private)
Query_Collect :: struct {
	cols:      [dynamic]Column_Def,
	rows:      [dynamic][]Value,
	ok:        OK_Packet,
	done:      bool,
	allocator: runtime.Allocator,
}

@(private)
query_collect_destroy :: proc(s: ^Query_Collect) {
	a := s.allocator
	for col in s.cols {
		if len(col.catalog) > 0 { delete(col.catalog, a) }
		if len(col.schema) > 0 { delete(col.schema, a) }
		if len(col.table) > 0 { delete(col.table, a) }
		if len(col.org_table) > 0 { delete(col.org_table, a) }
		if len(col.name) > 0 { delete(col.name, a) }
		if len(col.org_name) > 0 { delete(col.org_name, a) }
	}
	for row in s.rows {
		for v in row {
			if len(v.bytes) > 0 {
				delete(v.bytes, a)
			}
		}
		if len(row) > 0 {
			delete(row, a)
		}
	}
	delete(s.cols)
	delete(s.rows)
	s^ = {}
}

// query_result_destroy frees a Query_Result allocated by query_all.
query_result_destroy :: proc(res: ^Query_Result) {
	if res == nil {
		return
	}
	a := res.allocator
	for col in res.columns {
		if len(col.catalog) > 0 { delete(col.catalog, a) }
		if len(col.schema) > 0 { delete(col.schema, a) }
		if len(col.table) > 0 { delete(col.table, a) }
		if len(col.org_table) > 0 { delete(col.org_table, a) }
		if len(col.name) > 0 { delete(col.name, a) }
		if len(col.org_name) > 0 { delete(col.org_name, a) }
	}
	for row in res.rows {
		for v in row {
			if len(v.bytes) > 0 {
				delete(v.bytes, a)
			}
		}
		if len(row) > 0 {
			delete(row, a)
		}
	}
	if len(res.columns) > 0 {
		delete(res.columns, a)
	}
	if len(res.rows) > 0 {
		delete(res.rows, a)
	}
	res^ = {}
}

// query_all executes sql and copies all rows of the first result set into a Query_Result.
@(require_results)
query_all :: proc(
	conn: ^Conn,
	sql: string,
	allocator := context.allocator,
) -> (
	res: Query_Result,
	err: Error,
) {
	if conn == nil || !conn.connected || conn.core.state != .Ready {
		return {}, .Invalid_State
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	collect := Query_Collect{
		cols = make([dynamic]Column_Def, 0, 0, a),
		rows = make([dynamic][]Value, 0, 0, a),
		allocator = a,
	}
	if werr := conn_write_query(conn, sql); werr != .None {
		query_collect_destroy(&collect)
		return {}, werr
	}
	if perr := conn_pump(conn, query_collect, &collect, true); perr != .None {
		query_collect_destroy(&collect)
		return {}, perr
	}
	res.allocator = a
	res.ok = collect.ok
	if len(collect.cols) > 0 {
		res.columns = make([]Column_Def, len(collect.cols), a)
		copy(res.columns, collect.cols[:])
	}
	if len(collect.rows) > 0 {
		res.rows = make([][]Value, len(collect.rows), a)
		copy(res.rows, collect.rows[:])
	}
	delete(collect.cols)
	delete(collect.rows)
	return res, .None
}
