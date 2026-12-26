// timeout_ms against a local server that goes silent at chosen points.
package postgres

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
TMO_MS :: 150
@(private = "file")
TMO_LIMIT :: 5 * time.Second
@(private = "file")
TMO_SERVER_PATIENCE :: 10 * time.Second

@(private = "file")
Tmo_Server :: struct {
	listen:  net.TCP_Socket,
	port:    int,
	worker:  ^thread.Thread,
	script:  proc(srv: ^Tmo_Server, client: net.TCP_Socket),
	release: sync.Sema, // client to server
	sent:    sync.Sema, // server to client
	extra:   int, // bytes that arrived after the script stopped answering
}

@(private = "file")
tmo_worker :: proc(data: rawptr) {
	srv := (^Tmo_Server)(data)
	client, _, aerr := net.accept_tcp(srv.listen)
	if aerr != nil {
		return
	}
	defer net.close(client)
	// A driver that never gives up is disconnected instead of hanging the test.
	if net.set_option(client, .Receive_Timeout, TMO_SERVER_PATIENCE) != nil {
		return
	}
	srv.script(srv, client)
}

@(private = "file")
tmo_start :: proc(t: ^testing.T, srv: ^Tmo_Server, script: proc(srv: ^Tmo_Server, client: net.TCP_Socket)) -> bool {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "listen") {
		return false
	}
	ep, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "bound endpoint") {
		net.close(listen)
		return false
	}
	srv.listen = listen
	srv.port = ep.port
	srv.script = script
	srv.worker = thread.create_and_start_with_data(srv, tmo_worker)
	return testing.expect(t, srv.worker != nil, "worker")
}

@(private = "file")
tmo_stop :: proc(srv: ^Tmo_Server) {
	thread.join(srv.worker)
	thread.destroy(srv.worker)
	net.close(srv.listen)
}

@(private = "file")
tmo_read :: proc(client: net.TCP_Socket) -> bool {
	buf: [2048]u8
	n, err := net.recv_tcp(client, buf[:])
	return err == nil && n > 0
}

// tmo_silent reads until the client hangs up and never answers.
@(private = "file")
tmo_silent :: proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
	buf: [2048]u8
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n <= 0 {
			return
		}
		srv.extra += n
	}
}

@(private = "file")
tmo_login :: proc(client: net.TCP_Socket) -> bool {
	if !tmo_read(client) {
		return false
	}
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	key := [4]u8{1, 2, 3, 4}
	sb_startup_ok(&script, key[:])
	return txmock_send_all(client, script[:])
}

// tmo_answer reads one request and replies with a command tag and ReadyForQuery.
@(private = "file")
tmo_answer :: proc(client: net.TCP_Socket, tag: string, status: u8 = 'I') -> bool {
	if !tmo_read(client) {
		return false
	}
	script := make([dynamic]u8, 0, 64)
	defer delete(script)
	s := sb_msg_begin(&script, 'C')
	sb_cstr(&script, tag)
	sb_msg_end(&script, s)
	sb_ready(&script, status)
	return txmock_send_all(client, script[:])
}

@(private = "file")
tmo_logged_in_then_silent :: proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
	if tmo_login(client) {
		tmo_silent(srv, client)
	}
}

@(private = "file")
tmo_config :: proc(srv: ^Tmo_Server, timeout_ms: i64 = TMO_MS, ssl_mode := SSL_Mode.Disable) -> Conn_Config {
	return Conn_Config{host = "127.0.0.1", port = srv.port, user = "u", ssl_mode = ssl_mode, timeout_ms = timeout_ms}
}

@(private = "file")
tmo_connect_times_out :: proc(t: ^testing.T, cfg: Conn_Config, loc := #caller_location) {
	c: Conn
	start := time.tick_now()
	testing.expect_value(t, connect(&c, cfg), Error.Timeout, loc = loc)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late", loc = loc)
}

// tmo_dead checks that no call reaches the socket and that close still works.
@(private = "file")
tmo_dead :: proc(t: ^testing.T, c: ^Conn) {
	testing.expect_value(t, c.socket_open, false)
	testing.expect_value(t, exec(c, "SELECT 1"), Error.Invalid_State)
	_, eerr := exec_params(c, "SELECT $1", Param(i64(1)))
	testing.expect_value(t, eerr, Error.Invalid_State)
	res, qerr := query_all(c, "SELECT 1")
	testing.expect_value(t, qerr, Error.Invalid_State)
	result_destroy(&res)
	_, serr := query_one_struct(struct{ id: i64 }, c, "SELECT 1")
	testing.expect_value(t, serr, Error.Invalid_State)
	_, terr := tx_begin(c)
	testing.expect_value(t, terr, Error.Invalid_State)
	testing.expect_value(t, close(c), Error.None)
}

@(test)
test_timeout_negative_is_rejected :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, connect(&c, Conn_Config{host = "127.0.0.1", user = "u", timeout_ms = -1}), Error.Invalid_Argument)
}

@(test)
test_timeout_during_login :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_silent) {
		return
	}
	defer tmo_stop(&srv)
	tmo_connect_times_out(t, tmo_config(&srv))
}

@(test)
test_timeout_waiting_for_ssl_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_silent) {
		return
	}
	defer tmo_stop(&srv)
	tmo_connect_times_out(t, tmo_config(&srv, ssl_mode = .Require))
}

@(test)
test_timeout_inside_tls_record :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		accept_ssl := [1]u8{'S'}
		// A handshake record header that promises 80 bytes, then one byte only.
		partial := [6]u8{0x16, 0x03, 0x03, 0x00, 0x50, 0x02}
		if !tmo_read(client) || !txmock_send_all(client, accept_ssl[:]) {
			return
		}
		if !tmo_read(client) || !txmock_send_all(client, partial[:]) {
			return
		}
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	tmo_connect_times_out(t, tmo_config(&srv, ssl_mode = .Require))
}

@(test)
test_timeout_waiting_for_query_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_logged_in_then_silent) {
		return
	}
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		return
	}
	start := time.tick_now()
	testing.expect_value(t, exec(&c, "SELECT 1"), Error.Timeout)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late")
	tmo_dead(t, &c)
}

@(test)
test_timeout_prepared_and_struct_queries :: proc(t: ^testing.T) {
	Row_Id :: struct {
		id: i64,
	}
	for struct_query in ([2]bool{false, true}) {
		srv: Tmo_Server
		if !tmo_start(t, &srv, tmo_logged_in_then_silent) {
			return
		}
		c: Conn
		if testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
			if struct_query {
				rows, err := query_all_struct(Row_Id, &c, "SELECT $1", []Param{Param(i64(1))})
				testing.expect_value(t, err, Error.Timeout)
				testing.expect_value(t, len(rows), 0)
			} else {
				_, err := exec_params(&c, "INSERT INTO t VALUES ($1)", Param(i64(1)))
				testing.expect_value(t, err, Error.Timeout)
			}
			tmo_dead(t, &c)
		}
		tmo_stop(&srv)
	}
}

@(test)
test_timeout_half_sent_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		// A CommandComplete that promises 13 bytes and stops after the header.
		partial := [7]u8{'C', 0, 0, 0, 13, 'S', 'E'}
		if !tmo_login(client) || !tmo_read(client) || !txmock_send_all(client, partial[:]) {
			return
		}
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		return
	}
	testing.expect_value(t, exec(&c, "SELECT 1"), Error.Timeout)
	tmo_dead(t, &c)
}

@(test)
test_timeout_late_answer_is_never_read :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_login(client) || !tmo_read(client) {
			return
		}
		if !sync.sema_wait_with_timeout(&srv.release, TMO_SERVER_PATIENCE) {
			return
		}
		late := [19]u8{'C', 0, 0, 0, 12, 'S', 'T', 'A', 'L', 'E', ' ', '1', 0, 'Z', 0, 0, 0, 5, 'I'}
		_ = txmock_send_all(client, late[:]) // the client is gone, so this may fail
		sync.sema_post(&srv.sent)
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		tmo_stop(&srv)
		return
	}
	testing.expect_value(t, exec(&c, "SELECT 'stale'"), Error.Timeout)
	sync.sema_post(&srv.release)
	testing.expect(t, sync.sema_wait_with_timeout(&srv.sent, TMO_SERVER_PATIENCE), "late answer sent")
	res, err := query_all(&c, "SELECT 'fresh'")
	testing.expect_value(t, err, Error.Invalid_State)
	testing.expect_value(t, res.tag, "")
	result_destroy(&res)
	testing.expect_value(t, close(&c), Error.None)
	tmo_stop(&srv)
	testing.expect_value(t, srv.extra, 0)
}

@(test)
test_timeout_blocked_send :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_login(client) {
			return
		}
		// Stop reading, behind a small window, so the client's send cannot finish.
		if net.set_option(client, .Receive_Buffer_Size, 4096) != nil {
			return
		}
		_ = sync.sema_wait_with_timeout(&srv.release, TMO_SERVER_PATIENCE)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	defer sync.sema_post(&srv.release)
	big, aerr := strings.repeat("x", 32 * 1024 * 1024)
	if !testing.expect(t, aerr == nil, "alloc") {
		return
	}
	defer delete(big)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		return
	}
	start := time.tick_now()
	testing.expect_value(t, exec(&c, big), Error.Timeout)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late")
	tmo_dead(t, &c)
}

@(test)
test_timeout_query_inside_transaction :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if tmo_login(client) && tmo_answer(client, "BEGIN", 'T') {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		return
	}
	tx, berr := tx_begin(&c)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, exec(&c, "UPDATE t SET a = 1"), Error.Timeout)
	testing.expect_value(t, tx_savepoint(&tx, "s"), Error.Invalid_State)
	testing.expect_value(t, tx_commit(&tx), Error.Invalid_State)
	testing.expect_value(t, tx_rollback(&tx), Error.Tx_Not_Active)
	tmo_dead(t, &c)
}

@(test)
test_timeout_on_commit_and_rollback :: proc(t: ^testing.T) {
	for commit in ([2]bool{false, true}) {
		srv: Tmo_Server
		script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
			if tmo_login(client) && tmo_answer(client, "BEGIN", 'T') {
				tmo_silent(srv, client)
			}
		}
		if !tmo_start(t, &srv, script) {
			return
		}
		c: Conn
		if testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
			tx, berr := tx_begin(&c)
			testing.expect_value(t, berr, Error.None)
			end := tx_commit(&tx) if commit else tx_rollback(&tx)
			testing.expect_value(t, end, Error.Timeout)
			tmo_dead(t, &c)
		}
		tmo_stop(&srv)
	}
}

@(test)
test_timeout_connection_is_discarded_from_pool :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_logged_in_then_silent) {
		return
	}
	defer tmo_stop(&srv)
	p: Pool
	testing.expect_value(t, pool_init(&p), Error.None)
	first, ferr := pool_acquire(&p, 0)
	testing.expect_value(t, ferr, Error.None)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv)), Error.None) {
		return
	}
	testing.expect_value(t, pool_attach(&p, first.handle, &c, 0), Error.None)
	testing.expect_value(t, exec(&c, "SELECT 1"), Error.Timeout)
	// The pool does no I/O: the caller sees the closed socket and discards.
	testing.expect_value(t, c.socket_open, false)
	dead, derr := pool_discard(&p, first.handle)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, close((^Conn)(dead)), Error.None)
	next, nerr := pool_acquire(&p, 1)
	testing.expect_value(t, nerr, Error.None)
	testing.expect_value(t, next.action, Pool_Action.Connect)
	testing.expect(t, next.connection == nil, "the dead connection came back")
}

@(test)
test_timeout_zero_waits_for_a_slow_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_login(client) || !tmo_read(client) {
			return
		}
		time.sleep(3 * TMO_MS * time.Millisecond)
		complete := [14]u8{'C', 0, 0, 0, 13, 'S', 'E', 'L', 'E', 'C', 'T', ' ', '0', 0}
		ready := [6]u8{'Z', 0, 0, 0, 5, 'I'}
		if !txmock_send_all(client, complete[:]) {
			return
		}
		// Sent apart: query_all corrupts a tag when the next message is in the same read.
		time.sleep(TMO_MS * time.Millisecond)
		if !txmock_send_all(client, ready[:]) {
			return
		}
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_config(&srv, 0)), Error.None) {
		return
	}
	res, err := query_all(&c, "SELECT 1")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.tag, "SELECT 0")
	result_destroy(&res)
	testing.expect_value(t, close(&c), Error.None)
}
