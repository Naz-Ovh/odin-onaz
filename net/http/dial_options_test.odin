package http

import "base:runtime"
import "core:crypto/tls"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:crypto/tls12"

@(test)
test_set_timeout_on_tls_typed_conn :: proc(t: ^testing.T) {
	// Unit-level: the timeout setters touch only the TCP socket
	// underneath the tagged union, so they must succeed (and take
	// effect) whatever socket kind the Conn currently holds. A
	// stalled plain body proves the window applied while the Conn
	// was TLS-typed is the one the reads then obey.
	responses := []string{"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nabc"}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	server.stall_after = true
	conn: Conn
	defer close(&conn)
	testing.expect(t, dial(&conn, base_url) == nil, "dial failed")
	conn.sock = tls.Socket{}
	testing.expect(t, set_read_timeout(&conn, 150 * time.Millisecond) == nil, "set_read_timeout on TLS-typed conn failed")
	conn.sock = tls12.Socket{}
	testing.expect(t, set_timeouts(&conn, 150 * time.Millisecond, 150 * time.Millisecond) == nil, "set_timeouts on TLS12-typed conn failed")
	conn.sock = nil
	url_a := make_url(t, base_url, "/stall")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	buf := make([]u8, 64, context.allocator)
	defer runtime.delete(buf)
	berr: Error
	for _ in 0 ..< 8 {
		_, _, berr = read_body(&conn, buf)
		if berr != nil {
			break
		}
	}
	testing.expect_value(t, berr, Error(Http_Error.Timed_Out))
	close(&conn)
	stop_test_server(t, server, th)
}

@(test)
test_dial_with_options_read_timeout :: proc(t: ^testing.T) {
	responses := []string{"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nabc"}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url)
	server.stall_after = true
	conn: Conn
	defer close(&conn)
	options := Dial_Options{connect_timeout = 5 * time.Second, read_timeout = 150 * time.Millisecond, write_timeout = 150 * time.Millisecond}
	testing.expect(t, dial_with_options(&conn, base_url, options) == nil, "dial_with_options failed")
	url_a := make_url(t, base_url, "/stall")
	defer runtime.delete(url_a)
	testing.expect(t, send(&conn, Request{method = .GET, url = url_a}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	buf := make([]u8, 64, context.allocator)
	defer runtime.delete(buf)
	berr: Error
	started := time.tick_now()
	for _ in 0 ..< 8 {
		_, _, berr = read_body(&conn, buf)
		if berr != nil {
			break
		}
	}
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect_value(t, berr, Error(Http_Error.Timed_Out))
	testing.expect(t, elapsed < 5 * time.Second, "dial_with_options read timeout took too long")
	close(&conn)
	stop_test_server(t, server, th)
}

@(test)
test_per_connection_tls_root_store :: proc(t: ^testing.T) {
	// install_global = false: the process default store stays nil
	// (OS roots), so this dial can only succeed through the
	// per-connection store handed to dial_with_options.
	srv, store, url, th := start_fb_server_ex(t, "localhost", true, 2, false)
	defer runtime.delete(url)
	conn: Conn
	defer close(&conn)
	derr := dial_with_options(&conn, url, Dial_Options{tls_root_store = store})
	testing.expect(t, derr == nil, "per-connection store dial failed")
	_, is12 := conn.sock.(tls12.Socket)
	testing.expect(t, is12, "conn did not fall back to TLS 1.2")
	testing.expect(t, send(&conn, Request{method = .GET, url = url}) == nil, "send failed")
	resp, rerr := read_head(&conn)
	testing.expect(t, rerr == nil, "read_head failed")
	defer free_response(resp)
	testing.expect_value(t, int(resp.status), 200)
	close(&conn)
	stop_fb_server(t, srv, store, th)
}

Cache_Worker :: struct {
	id:   int,
	done: bool,
}

cache_host_text :: proc(buf: []u8, id: int, n: int) -> string {
	pos := 0
	for c in "cache-" {
		buf[pos] = byte(c)
		pos += 1
	}
	pos = append_decimal(buf, pos, id)
	buf[pos] = '-'
	pos += 1
	pos = append_decimal(buf, pos, n)
	for c in ".example" {
		buf[pos] = byte(c)
		pos += 1
	}
	return transmute(string)buf[:pos]
}

append_decimal :: proc(buf: []u8, pos: int, value: int) -> int {
	digits: [12]byte
	n := 0
	v := value
	if v == 0 {
		buf[pos] = '0'
		return pos + 1
	}
	for v > 0 {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
	}
	at := pos
	for i := n - 1; i >= 0; i -= 1 {
		buf[at] = digits[i]
		at += 1
	}
	return at
}

cache_worker_thread :: proc(data: rawptr) {
	worker := cast(^Cache_Worker)data
	buf: [48]byte
	for n in 0 ..< 40 {
		host := cache_host_text(buf[:], worker.id, n)
		remember_tls12_host(host, 10000 + worker.id * 1000 + n)
		_ = host_needs_tls12(host, 10000 + worker.id * 1000 + n)
	}
	worker.done = true
}

@(test)
test_tls12_host_cache_concurrent :: proc(t: ^testing.T) {
	sync.lock(&fb_test_mu)
	defer sync.unlock(&fb_test_mu)
	workers: [4]Cache_Worker
	threads: [4]^thread.Thread
	for i in 0 ..< 4 {
		workers[i] = Cache_Worker{id = i}
		threads[i] = thread.create_and_start_with_data(rawptr(&workers[i]), cache_worker_thread)
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	buf: [48]byte
	for i in 0 ..< 4 {
		testing.expect(t, workers[i].done, "cache worker did not finish")
		host := cache_host_text(buf[:], i, 20)
		testing.expect(t, host_needs_tls12(host, 10000 + i * 1000 + 20), "remembered host missing after concurrent use")
		missing := cache_host_text(buf[:], i, 999)
		testing.expect(t, !host_needs_tls12(missing, 10000 + i * 1000 + 999), "unknown host reported as TLS 1.2")
	}
}
