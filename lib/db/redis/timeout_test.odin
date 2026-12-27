// timeout_ms against a local server that goes silent at chosen points.
package redis

import "core:net"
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
	port:    u16,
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
	if aerr != nil { return }
	defer net.close(client)
	// A driver that never gives up is disconnected instead of hanging the test.
	if net.set_option(client, .Receive_Timeout, TMO_SERVER_PATIENCE) != nil { return }
	srv.script(srv, client)
}

@(private = "file")
tmo_start :: proc(t: ^testing.T, srv: ^Tmo_Server, script: proc(srv: ^Tmo_Server, client: net.TCP_Socket)) -> bool {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "listen") { return false }
	ep, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "bound endpoint") {
		net.close(listen)
		return false
	}
	srv.listen = listen
	srv.port = u16(ep.port)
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

@(private = "file")
tmo_send :: proc(client: net.TCP_Socket, data: string) -> bool {
	n, err := net.send_tcp(client, transmute([]u8)data)
	return err == nil && n == len(data)
}

// tmo_silent reads until the client hangs up and never answers.
@(private = "file")
tmo_silent :: proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
	buf: [2048]u8
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n <= 0 { return }
		srv.extra += n
	}
}

@(private = "file")
tmo_options :: proc(srv: ^Tmo_Server, timeout_ms: i64 = TMO_MS) -> Connect_Options {
	return Connect_Options{host = "127.0.0.1", port = srv.port, timeout_ms = timeout_ms}
}

@(private = "file")
tmo_quick :: proc(t: ^testing.T, start: time.Tick, loc := #caller_location) {
	testing.expect(t, time.tick_since(start) < TMO_LIMIT, "gave up too late", loc = loc)
}

// tmo_dead checks that no call reaches the socket and that close still works.
@(private = "file")
tmo_dead :: proc(t: ^testing.T, c: ^Conn) {
	testing.expect_value(t, c.socket_open, false)
	testing.expect_value(t, ping(c), Error.Closed)
	reply, gerr := get(c, "k")
	testing.expect_value(t, gerr, Error.Closed)
	reply_destroy(&reply)
	testing.expect_value(t, pipeline_begin(c), Error.Closed)
	testing.expect_value(t, multi(c), Error.Closed)
	ereply, eerr := exec(c)
	testing.expect_value(t, eerr, Error.Closed)
	reply_destroy(&ereply)
	testing.expect_value(t, discard(c), Error.Closed)
	testing.expect_value(t, close(c), Error.None)
}

@(test)
test_timeout_negative_is_rejected :: proc(t: ^testing.T) {
	c: Conn
	opts := Connect_Options{host = "127.0.0.1", timeout_ms = -1}
	testing.expect_value(t, connect(&c, opts), Error.Invalid_Argument)
}

@(test)
test_timeout_during_login :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_silent) { return }
	defer tmo_stop(&srv)
	opts := tmo_options(&srv)
	opts.password = "pw"
	c: Conn
	start := time.tick_now()
	testing.expect_value(t, connect(&c, opts), Error.Timeout)
	tmo_quick(t, start)
}

@(test)
test_timeout_inside_tls_record :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		// A handshake record header that promises 80 bytes, then one byte only.
		if !tmo_read(client) || !tmo_send(client, "\x16\x03\x03\x00\x50\x02") { return }
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	opts := tmo_options(&srv)
	opts.use_tls = true
	c: Conn
	start := time.tick_now()
	testing.expect_value(t, connect(&c, opts), Error.Timeout)
	tmo_quick(t, start)
}

@(test)
test_timeout_waiting_for_reply :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_silent) { return }
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	start := time.tick_now()
	testing.expect_value(t, ping(&c), Error.Timeout)
	tmo_quick(t, start)
	tmo_dead(t, &c)
}

@(test)
test_timeout_half_sent_reply :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_read(client) || !tmo_send(client, "$10\r\nhel") { return }
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	reply, err := get(&c, "k")
	testing.expect_value(t, err, Error.Timeout)
	reply_destroy(&reply)
	tmo_dead(t, &c)
}

@(test)
test_timeout_late_reply_is_never_read :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_read(client) { return }
		if !sync.sema_wait_with_timeout(&srv.release, TMO_SERVER_PATIENCE) { return }
		_ = tmo_send(client, "$5\r\nstale\r\n") // the client is gone, so this may fail
		sync.sema_post(&srv.sent)
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) {
		tmo_stop(&srv)
		return
	}
	first, ferr := get(&c, "a")
	testing.expect_value(t, ferr, Error.Timeout)
	reply_destroy(&first)
	sync.sema_post(&srv.release)
	testing.expect(t, sync.sema_wait_with_timeout(&srv.sent, TMO_SERVER_PATIENCE), "late reply sent")
	second, serr := get(&c, "b")
	testing.expect_value(t, serr, Error.Closed)
	testing.expect_value(t, len(second.reply.nodes), 0)
	reply_destroy(&second)
	testing.expect_value(t, close(&c), Error.None)
	tmo_stop(&srv)
	testing.expect_value(t, srv.extra, 0)
}

@(test)
test_timeout_blocked_send :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		// Never read, behind a small window, so the client's send cannot finish.
		if net.set_option(client, .Receive_Buffer_Size, 4096) != nil { return }
		_ = sync.sema_wait_with_timeout(&srv.release, TMO_SERVER_PATIENCE)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	defer sync.sema_post(&srv.release)
	big, aerr := make([]u8, 32 * 1024 * 1024)
	if !testing.expect(t, aerr == nil, "alloc") { return }
	defer delete(big)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	start := time.tick_now()
	testing.expect_value(t, set(&c, "k", string(big)), Error.Timeout)
	tmo_quick(t, start)
	tmo_dead(t, &c)
}

@(test)
test_timeout_in_pipeline :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_read(client) || !tmo_send(client, "+OK\r\n") { return }
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	replies, err := pipeline(&c, [][]string{{"SET", "a", "1"}, {"SET", "b", "2"}})
	testing.expect_value(t, err, Error.Timeout)
	testing.expect_value(t, len(replies), 0)
	tmo_dead(t, &c)
}

@(test)
test_timeout_in_transaction :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_read(client) || !tmo_send(client, "+OK\r\n") { return }
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	testing.expect_value(t, multi(&c), Error.None)
	reply, err := exec(&c)
	testing.expect_value(t, err, Error.Timeout)
	reply_destroy(&reply)
	tmo_dead(t, &c)
}

@(test)
test_timeout_connection_is_discarded_from_pool :: proc(t: ^testing.T) {
	srv: Tmo_Server
	if !tmo_start(t, &srv, tmo_silent) { return }
	defer tmo_stop(&srv)
	p: Pool
	testing.expect_value(t, pool_init(&p), Error.None)
	first, ferr := pool_acquire(&p, 0)
	testing.expect_value(t, ferr, Error.None)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv)), Error.None) { return }
	testing.expect_value(t, pool_attach(&p, first.handle, &c, 0), Error.None)
	testing.expect_value(t, ping(&c), Error.Timeout)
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
test_timeout_zero_waits_for_a_slow_reply :: proc(t: ^testing.T) {
	srv: Tmo_Server
	script := proc(srv: ^Tmo_Server, client: net.TCP_Socket) {
		if !tmo_read(client) || !tmo_send(client, "$5\r\nhe") { return }
		time.sleep(3 * TMO_MS * time.Millisecond)
		if !tmo_send(client, "llo\r\n") { return }
		tmo_silent(srv, client)
	}
	if !tmo_start(t, &srv, script) { return }
	defer tmo_stop(&srv)
	c: Conn
	if !testing.expect_value(t, connect(&c, tmo_options(&srv, 0)), Error.None) { return }
	reply, err := get(&c, "k")
	testing.expect_value(t, err, Error.None)
	s, serr := reply_string(reply.reply)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, s, "hello")
	reply_destroy(&reply)
	testing.expect_value(t, close(&c), Error.None)
}
