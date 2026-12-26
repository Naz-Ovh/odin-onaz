// Thin blocking driver over Core, core:net and onaz:crypto/tls.
package postgres

import tls "onaz:crypto/tls"
import "core:mem"
import "core:net"

@(private)
RECV_BASE :: 8 * 1024
@(private)
SEND_BASE :: 2 * 1024
@(private)
TLS_RECV_BASE :: 4 * 1024
@(private)
TLS_RECV_MAX :: tls.MAX_CIPHERTEXT_RECORD * 2
@(private)
POSTGRES_ALPN := [1]string{"postgresql"}

// SSL_Mode selects plain TCP, SSLRequest negotiation, or direct TLS.
SSL_Mode :: enum u8 {
	Disable,
	Prefer,
	Require,
	Direct,
}

// Conn_Config is the blocking connection configuration.
Conn_Config :: struct {
	host:                    string,
	port:                    int,
	user:                    string,
	password:                string,
	database:                string,
	application_name:        string,
	ssl_mode:                SSL_Mode,
	server_name:             string,
	insecure_skip_verify:    bool,
	disable_channel_binding: bool,
	client_nonce:            string,
	quantum_safe:            bool,
}

// Field_Data is one owned high-tier column value.
Field_Data :: struct {
	data:    []u8,
	is_null: bool,
	format:  Format_Code,
}

// Row is one owned high-tier result row.
Row :: struct {
	fields: []Field_Data,
}

// Result owns all rows and the command tag returned by query_all.
Result :: struct {
	rows:      [dynamic]Row,
	tag:       string,
	allocator: mem.Allocator,
}

// Conn is one blocking connection with 8 KiB read and 2 KiB write buffers.
Conn :: struct {
	core:         Core,
	socket:       net.TCP_Socket,
	socket_open:  bool,
	allocator:    mem.Allocator,
	use_tls:      bool,
	tls_client:   tls.Client,
	tls_recv:     []u8,
	tls_recv_len: int,
	recv_buf:     []u8,
	recv_len:     int,
	send_buf:     []u8,
	cb_data:      [32]u8,
	cb_len:       int,
}

// connect opens one TCP connection, negotiates TLS and completes startup.
@(require_results)
connect :: proc(c: ^Conn, cfg: Conn_Config, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	c^ = {}
	c.allocator = allocator
	if len(cfg.host) == 0 || len(cfg.user) == 0 || cfg.port < 0 || cfg.port > 65535 {
		return .Invalid_Argument
	}
	port := cfg.port if cfg.port != 0 else 5432
	if err := core_init(&c.core, allocator); err != .None {
		c^ = {}
		return err
	}
	recv, rerr := make([]u8, RECV_BASE, allocator)
	if rerr != nil {
		_conn_cleanup(c)
		return .Out_Of_Memory
	}
	send, serr := make([]u8, SEND_BASE, allocator)
	if serr != nil {
		delete(recv, allocator)
		_conn_cleanup(c)
		return .Out_Of_Memory
	}
	c.recv_buf = recv
	c.send_buf = send
	sock, derr := net.dial_tcp_from_hostname_with_port_override(cfg.host, port)
	if derr != nil {
		_conn_cleanup(c)
		return .IO_Error
	}
	c.socket = sock
	c.socket_open = true
	use_tls := cfg.ssl_mode == .Direct
	if cfg.ssl_mode == .Prefer || cfg.ssl_mode == .Require {
		n, werr := core_start_ssl_request(&c.core, c.send_buf)
		if werr != .None {
			_conn_cleanup(c)
			return werr
		}
		if serr2 := _conn_raw_send_all(c, c.send_buf[:n]); serr2 != .None {
			_conn_cleanup(c)
			return serr2
		}
		rn, rerr2 := _conn_raw_recv(c, c.recv_buf[:1])
		if rerr2 != .None || rn != 1 {
			_conn_cleanup(c)
			return .IO_Error
		}
		consumed, _, _, ferr := core_feed(&c.core, c.recv_buf[:rn], c.send_buf)
		if ferr != .None || consumed != 1 {
			_conn_cleanup(c)
			if ferr != .None {
				return ferr
			}
			return .Protocol_Error
		}
		if c.core.ssl_accepted {
			use_tls = true
		} else if cfg.ssl_mode == .Require {
			_conn_cleanup(c)
			return .Protocol_Error
		}
	}
	if use_tls {
		if terr := _conn_tls_handshake(c, cfg, cfg.ssl_mode == .Direct); terr != .None {
			_conn_cleanup(c)
			return terr
		}
	}
	if perr := _conn_startup(c, cfg); perr != .None {
		_conn_cleanup(c)
		return perr
	}
	return .None
}

@(private)
_conn_startup :: proc(c: ^Conn, cfg: Conn_Config) -> Error {
	startup := Startup_Config{
		user = cfg.user,
		database = cfg.database if len(cfg.database) > 0 else cfg.user,
		password = cfg.password,
		application_name = cfg.application_name,
		nonce = cfg.client_nonce,
	}
	if c.cb_len > 0 {
		startup.channel_binding_type = "tls-exporter"
		startup.channel_binding_data = c.cb_data[:c.cb_len]
	}
	for {
		n, werr := core_start_startup(&c.core, c.send_buf, startup)
		if werr == .Output_Too_Small {
			if gerr := _conn_ensure_send(c, len(c.send_buf) * 2); gerr != .None {
				return gerr
			}
			continue
		}
		if werr != .None {
			return werr
		}
		if serr := _conn_send_plain(c, c.send_buf[:n]); serr != .None {
			return serr
		}
		break
	}
	return _conn_pump_to_ready(c, nil, false)
}

// close sends Terminate, closes TLS/socket and releases Buffers and Core spills.
@(require_results)
close :: proc(c: ^Conn) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	result: Error = .None
	if c.socket_open && c.core.state == .Ready {
		tmp: [5]u8
		if n, werr := write_terminate(tmp[:]); werr == .None {
			if serr := _conn_send_plain(c, tmp[:n]); serr != .None {
				result = serr
			}
		} else {
			result = werr
		}
	}
	if c.socket_open && c.use_tls {
		out: [tls.MAX_CIPHERTEXT_RECORD]u8
		n, terr := tls.client_close_notify(&c.tls_client, out[:])
		if terr == .None && n > 0 {
			if serr := _conn_raw_send_all(c, out[:n]); serr != .None && result == .None {
				result = serr
			}
		}
	}
	_conn_cleanup(c)
	return result
}

// exec runs a simple query and discards its rows.
@(require_results)
exec :: proc(c: ^Conn, sql: string) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	err := _conn_simple_query(c, sql, nil, false)
	_conn_shrink(c)
	return err
}

// query_all runs a simple query and copies every row into allocator memory.
@(require_results)
query_all :: proc(c: ^Conn, sql: string, allocator := context.allocator) -> (result: Result, err: Error) {
	if c == nil {
		return {}, .Invalid_Argument
	}
	result.allocator = allocator
	rows, aerr := make([dynamic]Row, 0, 8, allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	result.rows = rows
	err = _conn_simple_query(c, sql, &result, true)
	_conn_shrink(c)
	if err != .None {
		result_destroy(&result)
		return {}, err
	}
	return result, .None
}

// result_destroy frees every row, value and tag owned by a Result.
result_destroy :: proc(result: ^Result) {
	if result == nil {
		return
	}
	alloc := result.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	for &row in result.rows {
		for f in row.fields {
			if raw_data(f.data) != nil {
				delete(f.data, alloc)
			}
		}
		if raw_data(row.fields) != nil {
			delete(row.fields, alloc)
		}
	}
	delete(result.rows)
	if raw_data(result.tag) != nil {
		delete(result.tag, alloc)
	}
	result^ = {}
}

// --- high-tier pump ---

@(private)
_conn_simple_query :: proc(c: ^Conn, sql: string, res: ^Result, collect: bool) -> Error {
	if c.core.state != .Ready {
		return .Invalid_State
	}
	needed := 5 + len(sql) + 1
	for len(c.send_buf) < needed {
		if err := _conn_ensure_send(c, max(needed, len(c.send_buf) * 2)); err != .None {
			return err
		}
	}
	n, werr := write_simple_query(c.send_buf, sql)
	if werr != .None {
		return werr
	}
	if serr := _conn_send_plain(c, c.send_buf[:n]); serr != .None {
		return serr
	}
	return _conn_pump_to_ready(c, res, collect)
}

@(private)
_conn_pump_to_ready :: proc(c: ^Conn, res: ^Result, collect: bool) -> Error {
	pending_error: Error = .None
	for {
		if c.recv_len > 0 {
			consumed, written, ev, ferr := core_feed(&c.core, c.recv_buf[:c.recv_len], c.send_buf)
			if ferr == .Output_Too_Small {
				if gerr := _conn_ensure_send(c, len(c.send_buf) * 2); gerr != .None {
					return gerr
				}
				continue
			}
			if consumed > 0 {
				rem := c.recv_len - consumed
				if rem > 0 {
					copy(c.recv_buf[:rem], c.recv_buf[consumed:c.recv_len])
				}
				c.recv_len = rem
			}
			if written > 0 {
				if serr := _conn_send_plain(c, c.send_buf[:written]); serr != .None {
					return serr
				}
			}
			if ferr == .Need_More_Data {
				// read more below
			} else if ferr == .Server_Error {
				pending_error = .Server_Error
				if c.core.state == .Failed {
					return .Server_Error
				}
				continue
			} else if ferr != .None {
				return ferr
			} else {
				switch ev.kind {
				case .Ready:
					return pending_error
				case .Data_Row:
					if collect && res != nil {
						if cerr := _collect_row(res, ev); cerr != .None {
							return cerr
						}
					}
				case .Command_Complete:
					if collect && res != nil {
						if cerr := _collect_tag(res, ev.tag); cerr != .None {
							return cerr
						}
					}
				case .Copy_In_Response:
					if cerr := _conn_send_copy_fail(c); cerr != .None {
						return cerr
					}
				case .Need_Flush, .Row_Description, .Empty_Query, .Parse_Complete,
				     .Bind_Complete, .Close_Complete, .Parameter_Description, .No_Data,
				     .Portal_Suspended, .Notice, .Notification, .Copy_Out_Response,
				     .Copy_Data, .Copy_Done, .None, .Server_Error:
				}
				continue
			}
		}
		if c.use_tls {
			if err := _conn_ensure_recv(c, c.recv_len + tls.MAX_PLAINTEXT_LEN); err != .None {
				return err
			}
		} else if len(c.recv_buf) - c.recv_len < 1024 {
			if err := _conn_ensure_recv(c, c.recv_len + 4096); err != .None {
				return err
			}
		}
		n, rerr := _conn_read_plain(c, c.recv_buf[c.recv_len:])
		if rerr != .None {
			return rerr
		}
		if n <= 0 {
			return .IO_Error
		}
		c.recv_len += n
	}
}

@(private)
_conn_send_copy_fail :: proc(c: ^Conn) -> Error {
	for {
		n, werr := write_copy_fail(c.send_buf, "COPY IN is not supported by this helper")
		if werr == .Output_Too_Small {
			if err := _conn_ensure_send(c, len(c.send_buf) * 2); err != .None {
				return err
			}
			continue
		}
		if werr != .None {
			return werr
		}
		return _conn_send_plain(c, c.send_buf[:n])
	}
}

@(private)
_collect_row :: proc(res: ^Result, ev: Event) -> Error {
	alloc := res.allocator
	fields, aerr := make([]Field_Data, len(ev.fields), alloc)
	if aerr != nil {
		return .Out_Of_Memory
	}
	for f, i in ev.fields {
		if f.is_null {
			fields[i] = Field_Data{is_null = true, format = f.format}
			continue
		}
		data: []u8 = nil
		if len(f.data) > 0 {
			var_data, derr := make([]u8, len(f.data), alloc)
			if derr != nil {
				for j in 0 ..< i {
					if raw_data(fields[j].data) != nil {
						delete(fields[j].data, alloc)
					}
				}
				delete(fields, alloc)
				return .Out_Of_Memory
			}
			copy(var_data, f.data)
			data = var_data
		}
		fields[i] = Field_Data{data = data, is_null = false, format = f.format}
	}
	append(&res.rows, Row{fields = fields})
	return .None
}

@(private)
_collect_tag :: proc(res: ^Result, tag: string) -> Error {
	alloc := res.allocator
	copy_buf: []u8 = nil
	if len(tag) > 0 {
		buf, aerr := make([]u8, len(tag), alloc)
		if aerr != nil {
			return .Out_Of_Memory
		}
		copy(buf, transmute([]byte)tag)
		copy_buf = buf
	}
	if raw_data(res.tag) != nil {
		delete(res.tag, alloc)
	}
	res.tag = string(copy_buf)
	return .None
}

// --- transport ---

@(private)
_conn_alloc :: proc(c: ^Conn) -> mem.Allocator {
	if c.allocator.procedure != nil {
		return c.allocator
	}
	return context.allocator
}

@(private)
_conn_cleanup :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	alloc := _conn_alloc(c)
	if c.socket_open {
		net.close(c.socket)
		c.socket_open = false
	}
	tls.client_reset(&c.tls_client)
	if raw_data(c.recv_buf) != nil {
		delete(c.recv_buf, alloc)
	}
	if raw_data(c.send_buf) != nil {
		delete(c.send_buf, alloc)
	}
	if raw_data(c.tls_recv) != nil {
		delete(c.tls_recv, alloc)
	}
	core_reset(&c.core)
	c^ = {}
}

@(private)
_conn_replace_buf :: proc(old: []u8, used: int, new_len: int, alloc: mem.Allocator) -> ([]u8, Error) {
	if new_len < used {
		return nil, .Invalid_Argument
	}
	buf, aerr := make([]u8, new_len, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if used > 0 && old != nil {
		copy(buf[:used], old[:used])
	}
	if raw_data(old) != nil {
		delete(old, alloc)
	}
	return buf, .None
}

@(private)
_conn_ensure_recv :: proc(c: ^Conn, need: int) -> Error {
	floor := RECV_BASE
	if c.use_tls {
		floor = max(RECV_BASE, tls.MAX_PLAINTEXT_LEN)
	}
	if len(c.recv_buf) >= need && len(c.recv_buf) >= floor {
		return .None
	}
	new_len := max(len(c.recv_buf) * 2, need, floor)
	buf, err := _conn_replace_buf(c.recv_buf, c.recv_len, new_len, _conn_alloc(c))
	if err != .None {
		return err
	}
	c.recv_buf = buf
	return .None
}

@(private)
_conn_ensure_send :: proc(c: ^Conn, need: int) -> Error {
	if len(c.send_buf) >= need && len(c.send_buf) >= SEND_BASE {
		return .None
	}
	new_len := max(len(c.send_buf) * 2, need, SEND_BASE)
	buf, err := _conn_replace_buf(c.send_buf, 0, new_len, _conn_alloc(c))
	if err != .None {
		return err
	}
	c.send_buf = buf
	return .None
}

@(private)
_conn_ensure_tls_recv :: proc(c: ^Conn, need: int) -> Error {
	if need > TLS_RECV_MAX {
		return .Protocol_Error
	}
	if len(c.tls_recv) >= need {
		return .None
	}
	new_len := max(len(c.tls_recv) * 2, need, TLS_RECV_BASE)
	if new_len > TLS_RECV_MAX {
		new_len = TLS_RECV_MAX
	}
	buf, err := _conn_replace_buf(c.tls_recv, c.tls_recv_len, new_len, _conn_alloc(c))
	if err != .None {
		return err
	}
	c.tls_recv = buf
	return .None
}

@(private)
_conn_shrink :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	floor := RECV_BASE
	if c.use_tls {
		floor = max(RECV_BASE, tls.MAX_PLAINTEXT_LEN)
	}
	if len(c.recv_buf) > floor * 2 && c.recv_len <= floor {
		if buf, err := _conn_replace_buf(c.recv_buf, c.recv_len, floor, _conn_alloc(c)); err == .None {
			c.recv_buf = buf
		}
	}
	if len(c.send_buf) > SEND_BASE * 2 {
		if buf, err := _conn_replace_buf(c.send_buf, 0, SEND_BASE, _conn_alloc(c)); err == .None {
			c.send_buf = buf
		}
	}
	if len(c.tls_recv) > TLS_RECV_BASE * 2 && c.tls_recv_len <= TLS_RECV_BASE {
		if buf, err := _conn_replace_buf(c.tls_recv, c.tls_recv_len, TLS_RECV_BASE, _conn_alloc(c)); err == .None {
			c.tls_recv = buf
		}
	}
}

@(private)
_conn_raw_send_all :: proc(c: ^Conn, data: []byte) -> Error {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(c.socket, data[sent:])
		if err != nil || n <= 0 {
			return .IO_Error
		}
		sent += n
	}
	return .None
}

@(private)
_conn_raw_recv :: proc(c: ^Conn, dst: []byte) -> (int, Error) {
	n, err := net.recv_tcp(c.socket, dst)
	if err != nil || n <= 0 {
		return 0, .IO_Error
	}
	return n, .None
}

@(private)
_conn_send_plain :: proc(c: ^Conn, data: []byte) -> Error {
	if !c.use_tls {
		return _conn_raw_send_all(c, data)
	}
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	sent := 0
	for sent < len(data) {
		end := min(sent + tls.MAX_PLAINTEXT_LEN, len(data))
		n, terr := tls.client_encrypt(&c.tls_client, out[:], data[sent:end])
		if terr != .None {
			return .IO_Error
		}
		if err := _conn_raw_send_all(c, out[:n]); err != .None {
			return err
		}
		sent = end
	}
	return .None
}

@(private)
_conn_tls_compact :: proc(c: ^Conn, consumed: int) {
	if consumed <= 0 {
		return
	}
	n := min(consumed, c.tls_recv_len)
	rem := c.tls_recv_len - n
	if rem > 0 {
		copy(c.tls_recv[:rem], c.tls_recv[n:c.tls_recv_len])
	}
	c.tls_recv_len = rem
}

@(private)
_conn_tls_handshake :: proc(c: ^Conn, cfg: Conn_Config, direct: bool) -> Error {
	server_name := cfg.server_name if len(cfg.server_name) > 0 else cfg.host
	tcfg := tls.Client_Config{
		server_name = server_name,
		insecure_skip_verify = cfg.insecure_skip_verify,
	}
	if direct {
		tcfg.alpn = POSTGRES_ALPN[:]
	}
	state: ^tls.X25519MLKEM768_State = nil
	alloc := _conn_alloc(c)
	if cfg.quantum_safe {
		allocated, aerr := tls.client_hybrid_state_alloc(alloc)
		if aerr != nil {
			return .Out_Of_Memory
		}
		state = allocated
		tcfg.hybrid = state
	}
	defer if state != nil {
		tls.client_hybrid_state_free(&c.tls_client, state, alloc)
	}
	if terr := tls.client_init(&c.tls_client, tcfg); terr != .None {
		return .IO_Error
	}
	if err := _conn_ensure_tls_recv(c, TLS_RECV_BASE); err != .None {
		return err
	}
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	hn, herr := tls.client_start_handshake(&c.tls_client, out[:])
	if herr != .None {
		return .IO_Error
	}
	if serr := _conn_raw_send_all(c, out[:hn]); serr != .None {
		return serr
	}
	for tls.client_state(&c.tls_client) != .Connected {
		if c.tls_recv_len > 0 {
			consumed, written, ev, ferr := tls.client_feed(&c.tls_client, c.tls_recv[:c.tls_recv_len], out[:])
			if written > 0 {
				if serr := _conn_raw_send_all(c, out[:written]); serr != .None {
					return serr
				}
			}
			if ferr != .None && ferr != .Need_More_Data {
				return .IO_Error
			}
			if consumed > 0 {
				_conn_tls_compact(c, consumed)
			}
			if ev.kind == .Handshake_Complete {
				break
			}
			if ev.kind == .Alert || ev.kind == .Close_Notify {
				return .IO_Error
			}
			if consumed > 0 {
				continue
			}
		}
		if err := _conn_ensure_tls_recv(c, c.tls_recv_len + 2048); err != .None {
			return err
		}
		n, rerr := _conn_raw_recv(c, c.tls_recv[c.tls_recv_len:])
		if rerr != .None {
			return rerr
		}
		c.tls_recv_len += n
	}
	c.use_tls = true
	if !cfg.disable_channel_binding {
		if terr := tls.client_channel_binding_exporter(&c.tls_client, c.cb_data[:]); terr == .None {
			c.cb_len = len(c.cb_data)
		}
	}
	return .None
}

@(private)
_conn_read_plain :: proc(c: ^Conn, dst: []byte) -> (int, Error) {
	if !c.use_tls {
		return _conn_raw_recv(c, dst)
	}
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	for {
		if c.tls_recv_len > 0 {
			consumed, written, ev, ferr := tls.client_feed(&c.tls_client, c.tls_recv[:c.tls_recv_len], out[:])
			if written > 0 {
				if serr := _conn_raw_send_all(c, out[:written]); serr != .None {
					return 0, serr
				}
			}
			if ferr != .None && ferr != .Need_More_Data {
				return 0, .IO_Error
			}
			if ev.kind == .Application_Data {
				n := len(ev.data)
				if n > len(dst) {
					return 0, .Output_Too_Small
				}
				if n > 0 {
					copy(dst[:n], ev.data)
				}
				if consumed > 0 {
					_conn_tls_compact(c, consumed)
				}
				if n > 0 {
					return n, .None
				}
				if consumed == 0 {
					// need more ciphertext
				} else {
					continue
				}
			} else if ev.kind == .Close_Notify || ev.kind == .Alert {
				if consumed > 0 {
					_conn_tls_compact(c, consumed)
				}
				return 0, .IO_Error
			} else if consumed > 0 {
				_conn_tls_compact(c, consumed)
				continue
			}
		}
		if err := _conn_ensure_tls_recv(c, c.tls_recv_len + 2048); err != .None {
			return 0, err
		}
		n, rerr := _conn_raw_recv(c, c.tls_recv[c.tls_recv_len:])
		if rerr != .None {
			return 0, rerr
		}
		c.tls_recv_len += n
	}
}
