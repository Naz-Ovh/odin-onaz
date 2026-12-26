// timeout_ms against a local server that goes silent at chosen points.
package mysql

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
	script:  proc(srv: ^Tmo_Server),
	release: sync.Sema, // client to server
	sent:    sync.Sema, // server to client
	extra:   int, // bytes that arrived after the script stopped answering
}

@(private = "file")
tmo_start :: proc(t: ^testing.T, srv: ^Tmo_Server, script: proc(srv: ^Tmo_Server)) -> bool {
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
	srv.worker = thread.create_and_start_with_data(srv, proc(data: rawptr) {
		srv := (^Tmo_Server)(data)
		srv.script(srv)
	})
	return testing.expect(t, srv.worker != nil, "worker")
}

@(private = "file")
tmo_stop :: proc(srv: ^Tmo_Server) {
	thread.join(srv.worker)
	thread.destroy(srv.worker)
	net.close(srv.listen)
}

// tmo_patient makes a driver that never gives up get disconnected instead of hanging the test.
@(private = "file")
tmo_patient :: proc(client: net.TCP_Socket) -> bool {
	return net.set_option(client, .Receive_Timeout, TMO_SERVER_PATIENCE) == nil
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

// tmo_accept logs one client in; the caller closes it.
@(private = "file")
tmo_accept :: proc(srv: ^Tmo_Server) -> (client: net.TCP_Socket, ok: bool) {
	client = t24_accept_handshake(srv.listen) or_return
	if !tmo_patient(client) {
		net.close(client)
		return {}, false
	}
	return client, true
}

@(private = "file")
tmo_logged_in_then_silent :: proc(srv: ^Tmo_Server) {
	client, ok := tmo_accept(srv)
	if !ok {
		return
	}
	defer net.close(client)
	tmo_silent(srv, client)
}

@(private = "file")
tmo_never_greets :: proc(srv: ^Tmo_Server) {
	client, _, err := net.accept_tcp(srv.listen)
	if err != nil {
		return
	}
	defer net.close(client)
	if tmo_patient(client) {
		tmo_silent(srv, client)
	}
}

@(private = "file")
tmo_config :: proc(timeout_ms: i64 = TMO_MS) -> Client_Config {
	return Client_Config{user = "u", password = "p", timeout_ms = timeout_ms}
}

@(private = "file")
tmo_connect_times_out :: proc(t: ^testing.T, srv: ^Tmo_Server, cfg: Client_Config, loc := #caller_location) {
	start := time.tick_now()
	c, err := connect("127.0.0.1", srv.port, cfg)
	testing.expect_value(t, err, Error.Timeout, loc = loc)
	testing.expect(t, c == nil, "connection returned", loc = loc)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late", loc = loc)
}

@(private = "file")
tmo_open :: proc(t: ^testing.T, srv: ^Tmo_Server, timeout_ms: i64 = TMO_MS) -> (^Conn, bool) {
	c, err := connect("127.0.0.1", srv.port, tmo_config(timeout_ms))
	testing.expect_value(t, err, Error.None)
	return c, err == .None
}

// tmo_dead checks that no call reaches the socket and that close still works.
@(private = "file")
tmo_dead :: proc(t: ^testing.T, c: ^Conn) {
	testing.expect_value(t, c.has_sock, false)
	testing.expect_value(t, exec(c, "SELECT 1"), Error.Invalid_State)
	_, eerr := exec_params(c, "SELECT ?", Query_Param(i64(1)))
	testing.expect_value(t, eerr, Error.Invalid_State)
	res, qerr := query_all(c, "SELECT 1")
	testing.expect_value(t, qerr, Error.Invalid_State)
	query_result_destroy(&res)
	_, serr := query_one_struct(struct{ id: i64 }, c, "SELECT 1")
	testing.expect_value(t, serr, Error.Invalid_State)
	tx: Tx
	testing.expect_value(t, tx_begin(&tx, c), Error.Invalid_State)
	// The public pump has no state check of its own.
	testing.expect(t, conn_pump(c, nil, nil, true) != .None, "pump on a closed connection")
	close(c)
}

@(test)
test_timeout_negative_is_rejected :: proc(t: ^testing.T) {
	c, err := connect("127.0.0.1", 1, tmo_config(-1))
	testing.expect_value(t, err, Error.Invalid_Argument)
	testing.expect(t, c == nil, "connection returned")
}

@(test)
test_timeout_waiting_for_greeting :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_never_greets) {
		return
	}
	defer tmo_stop(&srv)
	tmo_connect_times_out(t, &srv, tmo_config())
}

@(test)
test_timeout_waiting_for_login_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, _, err := net.accept_tcp(srv.listen)
		if err != nil {
			return
		}
		defer net.close(client)
		scramble := test_scramble()
		pl: [256]u8
		greeting := build_greeting(pl[:], CAPS_SERVER_ALL, "mysql_native_password", scramble[:])
		if tmo_patient(client) && dts_send_packet(client, greeting, 0) && tmo_read(client) {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	tmo_connect_times_out(t, &srv, tmo_config())
}

@(test)
test_timeout_inside_tls_record :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, _, err := net.accept_tcp(srv.listen)
		if err != nil {
			return
		}
		defer net.close(client)
		scramble := test_scramble()
		pl: [256]u8
		greeting := build_greeting(pl[:], CAPS_SERVER_ALL, "mysql_native_password", scramble[:])
		// A handshake record header that promises 80 bytes, then one byte only.
		partial := [6]u8{0x16, 0x03, 0x03, 0x00, 0x50, 0x02}
		if !tmo_patient(client) || !dts_send_packet(client, greeting, 0) || !tmo_read(client) {
			return
		}
		if dts_send_all(client, partial[:]) {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	cfg := tmo_config()
	cfg.use_tls = true
	tmo_connect_times_out(t, &srv, cfg)
}

@(test)
test_timeout_waiting_for_query_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_logged_in_then_silent) {
		return
	}
	defer tmo_stop(&srv)
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	start := time.tick_now()
	testing.expect_value(t, exec(c, "SELECT 1"), Error.Timeout)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late")
	tmo_dead(t, c)
}

@(test)
test_timeout_prepare_and_execute :: proc(t: ^testing.T) {
	// The server is silent on the prepare first, then on the execute.
	scripts := [2]proc(srv: ^Tmo_Server){
		tmo_logged_in_then_silent,
		proc(srv: ^Tmo_Server) {
			client, ok := tmo_accept(srv)
			if !ok {
				return
			}
			defer net.close(client)
			if tmo_read(client) && t24_send_prepare_response(client, 7, 1, 0) {
				tmo_silent(srv, client)
			}
		},
	}
	for script in scripts {
		srv: Tmo_Server
		if !tmo_start(t, &srv, script) {
			return
		}
		c, ok := tmo_open(t, &srv)
		if ok {
			_, err := exec_params(c, "INSERT INTO t VALUES (?)", Query_Param(i64(1)))
			testing.expect_value(t, err, Error.Timeout)
			tmo_dead(t, c)
		}
		tmo_stop(&srv)
	}
}

@(test)
test_timeout_struct_query :: proc(t: ^testing.T) {
	Row_Id :: struct {
		id: i64,
	}
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, ok := tmo_accept(srv)
		if !ok {
			return
		}
		defer net.close(client)
		if tmo_read(client) && t24_send_prepare_response(client, 7, 0, 1) && tmo_read(client) {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	rows, err := query_all_struct(Row_Id, c, "SELECT id FROM t")
	testing.expect_value(t, err, Error.Timeout)
	testing.expect_value(t, len(rows), 0)
	tmo_dead(t, c)
}

@(test)
test_timeout_half_sent_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, ok := tmo_accept(srv)
		if !ok {
			return
		}
		defer net.close(client)
		// A packet header that promises 7 bytes, then two of them.
		partial := [6]u8{7, 0, 0, 1, 0, 0}
		if tmo_read(client) && dts_send_all(client, partial[:]) {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	testing.expect_value(t, exec(c, "SELECT 1"), Error.Timeout)
	tmo_dead(t, c)
}

@(test)
test_timeout_late_answer_is_never_read :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, ok := tmo_accept(srv)
		if !ok {
			return
		}
		defer net.close(client)
		if !tmo_read(client) || !sync.sema_wait_with_timeout(&srv.release, TMO_SERVER_PATIENCE) {
			return
		}
		pl: [32]u8
		late := make_ok_payload(pl[:], 99, 0, SERVER_STATUS_AUTOCOMMIT, 0)
		_ = dts_send_packet(client, late, 1) // the client is gone, so this may fail
		sync.sema_post(&srv.sent)
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	c, ok := tmo_open(t, &srv)
	if !ok {
		tmo_stop(&srv)
		return
	}
	testing.expect_value(t, exec(c, "UPDATE t SET a = 1"), Error.Timeout)
	sync.sema_post(&srv.release)
	testing.expect(t, sync.sema_wait_with_timeout(&srv.sent, TMO_SERVER_PATIENCE), "late answer sent")
	res, err := query_all(c, "SELECT 'fresh'")
	testing.expect_value(t, err, Error.Invalid_State)
	testing.expect_value(t, res.ok.affected_rows, u64(0))
	query_result_destroy(&res)
	close(c)
	tmo_stop(&srv)
	testing.expect_value(t, srv.extra, 0)
}

@(test)
test_timeout_blocked_send :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, ok := tmo_accept(srv)
		if !ok {
			return
		}
		defer net.close(client)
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
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	start := time.tick_now()
	testing.expect_value(t, exec(c, big), Error.Timeout)
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late")
	tmo_dead(t, c)
}

// tmo_in_transaction accepts START TRANSACTION and goes silent afterwards.
@(private = "file")
tmo_in_transaction :: proc(srv: ^Tmo_Server) {
	client, ok := tmo_accept(srv)
	if !ok {
		return
	}
	defer net.close(client)
	pl: [32]u8
	done := make_ok_payload(pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	if tmo_read(client) && dts_send_packet(client, done, 1) {
		tmo_silent(srv, client)
	}
}

@(test)
test_timeout_query_inside_transaction :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_in_transaction) {
		return
	}
	defer tmo_stop(&srv)
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	tx: Tx
	testing.expect_value(t, tx_begin(&tx, c), Error.None)
	testing.expect_value(t, exec(c, "UPDATE t SET a = 1"), Error.Timeout)
	testing.expect_value(t, tx_savepoint(&tx, "s"), Error.Invalid_State)
	testing.expect_value(t, tx_commit(&tx), Error.Invalid_State)
	testing.expect_value(t, tx_rollback(&tx), Error.Invalid_State)
	testing.expect_value(t, tx.active, true)
	tmo_dead(t, c)
}

@(test)
test_timeout_on_commit_and_rollback :: proc(t: ^testing.T) {
	for commit in ([2]bool{false, true}) {
		srv: Tmo_Server
		if !tmo_start(t, &srv, tmo_in_transaction) {
			return
		}
		c, ok := tmo_open(t, &srv)
		if ok {
			tx: Tx
			testing.expect_value(t, tx_begin(&tx, c), Error.None)
			end := tx_commit(&tx) if commit else tx_rollback(&tx)
			testing.expect_value(t, end, Error.Timeout)
			testing.expect_value(t, tx.active, true)
			tmo_dead(t, c)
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
	testing.expect_value(t, pool_init(&p, Pool_Config{max_size = 1}), Error.None)
	first, ferr := pool_checkout(&p, 0)
	testing.expect_value(t, ferr, Error.None)
	c, ok := tmo_open(t, &srv)
	if !ok {
		return
	}
	testing.expect_value(t, exec(c, "SELECT 1"), Error.Timeout)
	// The pool does no I/O: the caller sees the closed socket and discards.
	testing.expect_value(t, c.has_sock, false)
	testing.expect_value(t, pool_discard(&p, first.handle), Error.None)
	close(c)
	next, nerr := pool_checkout(&p, 1)
	testing.expect_value(t, nerr, Error.None)
	testing.expect_value(t, next.action, Pool_Action.Connect)
}

@(test)
test_timeout_zero_waits_for_a_slow_answer :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server) {
		client, ok := tmo_accept(srv)
		if !ok {
			return
		}
		defer net.close(client)
		if !tmo_read(client) {
			return
		}
		time.sleep(3 * TMO_MS * time.Millisecond)
		pl: [32]u8
		done := make_ok_payload(pl[:], 3, 0, SERVER_STATUS_AUTOCOMMIT, 0)
		if dts_send_packet(client, done, 1) {
			tmo_silent(srv, client)
		}
	}
	if !tmo_start(t, &srv, script) {
		return
	}
	defer tmo_stop(&srv)
	c, ok := tmo_open(t, &srv, 0)
	if !ok {
		return
	}
	testing.expect_value(t, exec(c, "DELETE FROM t"), Error.None)
	close(c)
}
