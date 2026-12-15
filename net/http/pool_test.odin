package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Pool_Server accepts connections on loopback, serves canned
// responses (responses[i] for the i-th request, clamped to the
// last), counts accepts and requests, and captures request bytes.
// One thread per accepted connection; stop via stop_pool_server.
Pool_Server :: struct {
	listen:    net.TCP_Socket,
	port:      int,
	allocator: runtime.Allocator,
	responses: []string,
	close_each: bool,
	total:     int,
	mu:        sync.Mutex,
	accepts:   int,
	served:    int,
	stop:      bool,
	failed:    bool,
	requests:  [dynamic]byte,
	threads:   [dynamic]^thread.Thread,
}

Pool_Conn_Arg :: struct {
	server: ^Pool_Server,
	client: net.TCP_Socket,
}

pool_server_lock :: proc(server: ^Pool_Server) {
	sync.mutex_lock(&server.mu)
}

pool_server_unlock :: proc(server: ^Pool_Server) {
	sync.mutex_unlock(&server.mu)
}

pool_read_request :: proc(server: ^Pool_Server, client: net.TCP_Socket) -> bool {
	local := make([dynamic]byte, 0, 1024, context.temp_allocator)
	buf: [1024]byte
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n == 0 {
			return false
		}
		for i in 0 ..< n {
			append(&local, buf[i])
		}
		captured := string(local[:])
		if head_end := strings.index(captured, "\r\n\r\n"); head_end >= 0 {
			need := head_end + 4 + request_body_length(captured[:head_end])
			if len(local) >= need {
				pool_server_lock(server)
				for b in local {
					append(&server.requests, b)
				}
				pool_server_unlock(server)
				return true
			}
		}
		if len(local) > 65536 {
			return false
		}
	}
}

pool_conn_thread :: proc(data: rawptr) {
	arg := (^Pool_Conn_Arg)(data)
	server := arg.server
	client := arg.client
	defer net.close(client)
	defer free(arg, server.allocator)
	for {
		if !pool_read_request(server, client) {
			return
		}
		pool_server_lock(server)
		idx := server.served
		server.served += 1
		total := server.total
		pool_server_unlock(server)
		if idx >= len(server.responses) {
			idx = len(server.responses) - 1
		}
		if !write_server_response(client, server.responses[idx]) {
			pool_server_lock(server)
			server.failed = true
			pool_server_unlock(server)
			return
		}
		if server.close_each || (total > 0 && idx + 1 >= total && server.close_each) {
			return
		}
		if total > 0 {
			pool_server_lock(server)
			done := server.served >= total
			pool_server_unlock(server)
			if done && server.close_each {
				return
			}
		}
	}
}

pool_accept_thread :: proc(data: rawptr) {
	server := (^Pool_Server)(data)
	for {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			return
		}
		pool_server_lock(server)
		if server.stop {
			pool_server_unlock(server)
			net.close(client)
			return
		}
		server.accepts += 1
		arg := new(Pool_Conn_Arg, server.allocator)
		arg.server = server
		arg.client = client
		th := thread.create_and_start_with_data(rawptr(arg), pool_conn_thread)
		append(&server.threads, th)
		pool_server_unlock(server)
	}
}

start_pool_server :: proc(t: ^testing.T, responses: []string, total: int, close_each: bool) -> (server: ^Pool_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Pool_Server, allocator)
	server.allocator = allocator
	server.responses = responses
	server.total = total
	server.close_each = close_each
	server.requests = make([dynamic]byte, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "pool listen failed") {
		testing.fail_now(t, "pool listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "pool bound_endpoint failed") {
		testing.fail_now(t, "pool bound_endpoint failed")
	}
	server.port = ep.port
	th = thread.create_and_start_with_data(rawptr(server), pool_accept_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_pool_server :: proc(t: ^testing.T, server: ^Pool_Server, th: ^thread.Thread) {
	pool_server_lock(server)
	server.stop = true
	pool_server_unlock(server)
	// Wake the blocked accept with a dummy connection.
	dummy, derr := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = server.port})
	if derr == nil {
		net.close(dummy)
	}
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	pool_server_lock(server)
	threads := server.threads
	server.threads = nil
	failed := server.failed
	pool_server_unlock(server)
	for conn_th in threads {
		thread.join(conn_th)
		thread.destroy(conn_th)
	}
	testing.expect(t, !failed, "pool server write failed")
	runtime.delete(server.requests)
	if threads != nil {
		runtime.delete(threads)
	}
	free(server, server.allocator)
}

pool_captured :: proc(server: ^Pool_Server, allocator: runtime.Allocator) -> string {
	pool_server_lock(server)
	captured, cap_err := strings.clone(string(server.requests[:]), allocator)
	pool_server_unlock(server)
	if cap_err != nil {
		return ""
	}
	return captured
}

pool_server_counts :: proc(server: ^Pool_Server) -> (accepts: int, served: int) {
	pool_server_lock(server)
	defer pool_server_unlock(server)
	return server.accepts, server.served
}

OK_RESPONSE :: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"

@(test)
test_pool_reuses_keep_alive :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, false)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	for _ in 0 ..< 2 {
		resp, body, perr := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
		testing.expect(t, perr == nil, "pool_request failed")
		testing.expect_value(t, string(body), "ok")
		free_response(resp, allocator)
		runtime.delete(body, allocator)
	}
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_discards_closed :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, true)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	resp, body, perr := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
	testing.expect(t, perr == nil, "first pool_request failed")
	testing.expect_value(t, string(body), "ok")
	free_response(resp, allocator)
	runtime.delete(body, allocator)
	// Let the server side close land before checkout probes it.
	time.sleep(30 * time.Millisecond)
	resp2, body2, perr2 := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
	testing.expect(t, perr2 == nil, "second pool_request failed")
	testing.expect_value(t, string(body2), "ok")
	free_response(resp2, allocator)
	runtime.delete(body2, allocator)
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_idle_timeout :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, false)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, Pool_Options{idle_timeout = 40 * time.Millisecond}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	resp, body, perr := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
	testing.expect(t, perr == nil, "pool_request failed")
	free_response(resp, allocator)
	runtime.delete(body, allocator)
	time.sleep(90 * time.Millisecond)
	resp2, body2, perr2 := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
	testing.expect(t, perr2 == nil, "second pool_request failed")
	testing.expect_value(t, string(body2), "ok")
	free_response(resp2, allocator)
	runtime.delete(body2, allocator)
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_total_cap :: proc(t: ^testing.T) {
	allocator := context.allocator
	pool: Pool
	init_pool(&pool, Pool_Options{max_idle_total = 2, max_idle_per_origin = 8}, allocator)
	defer pool_close(&pool)
	bases: [3]string
	servers: [3]^Pool_Server
	ths: [3]^thread.Thread
	for i in 0 ..< 3 {
		s, b, th := start_pool_server(t, []string{OK_RESPONSE}, 1, false)
		servers[i] = s
		bases[i] = b
		ths[i] = th
		url := make_url(t, b, "/a")
		resp, body, perr := pool_request(&pool, Request{method = .GET, url = url}, {}, allocator)
		testing.expect(t, perr == nil, "pool_request failed under cap test")
		testing.expect_value(t, string(body), "ok")
		free_response(resp, allocator)
		runtime.delete(body, allocator)
		runtime.delete(url, allocator)
	}
	testing.expect_value(t, pool_idle_count(&pool), 2)
	pool_close(&pool)
	for i in 0 ..< 3 {
		runtime.delete(bases[i], allocator)
		stop_pool_server(t, servers[i], ths[i])
	}
}

@(test)
test_pool_per_origin_cap :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, false)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, Pool_Options{max_idle_total = 16, max_idle_per_origin = 1}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	// Hold two connections out at once, exchange on both, then
	// check both in: only one may stay idle for this origin.
	conn_a, aerr := pool_checkout(&pool, url, {}, allocator)
	testing.expect(t, aerr == nil, "checkout A failed")
	conn_b, berr := pool_checkout(&pool, url, {}, allocator)
	testing.expect(t, berr == nil, "checkout B failed")
	resp_a, body_a := exchange(t, conn_a, Request{method = .GET, url = url})
	testing.expect_value(t, string(body_a[:]), "ok")
	free_response(resp_a)
	runtime.delete(body_a)
	resp_b, body_b := exchange(t, conn_b, Request{method = .GET, url = url})
	testing.expect_value(t, string(body_b[:]), "ok")
	free_response(resp_b)
	runtime.delete(body_b)
	pool_checkin(&pool, conn_a)
	pool_checkin(&pool, conn_b)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	accepts, _ := pool_server_counts(server)
	testing.expect_value(t, accepts, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

Concurrent_Task :: struct {
	pool:      ^Pool,
	url:       string,
	allocator: runtime.Allocator,
	status:    int,
	body:      []u8,
	failed:    bool,
}

concurrent_pool_task :: proc(data: rawptr) {
	task := (^Concurrent_Task)(data)
	resp, body, perr := pool_request(task.pool, Request{method = .GET, url = task.url}, {}, task.allocator)
	if perr != nil {
		task.failed = true
		return
	}
	task.status = int(resp.status)
	task.body = body
	free_response(resp, task.allocator)
	// body memory owned by task.body; freed by test owner.
}

concurrent_body_owner :: proc(task: ^Concurrent_Task) {
	if len(task.body) > 0 {
		runtime.delete(task.body, task.allocator)
	}
}

@(test)
test_pool_concurrent_checkout :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 4, true)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	tasks: [4]Concurrent_Task
	threads: [4]^thread.Thread
	for i in 0 ..< 4 {
		tasks[i].pool = &pool
		tasks[i].url = url
		tasks[i].allocator = allocator
		threads[i] = thread.create_and_start_with_data(rawptr(&tasks[i]), concurrent_pool_task)
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	for i in 0 ..< 4 {
		testing.expect(t, !tasks[i].failed, "concurrent pool_request failed")
		testing.expect_value(t, tasks[i].status, 200)
		testing.expect_value(t, string(tasks[i].body), "ok")
		concurrent_body_owner(&tasks[i])
	}
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, served, 4)
	testing.expect(t, accepts >= 1 && accepts <= 4, "accepts out of range")
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_request_cookies_and_auth :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nSet-Cookie: sid=abc; Path=/\r\n\r\nok",
		OK_RESPONSE,
	}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, allocator)
	opts := Pool_Request_Options{cookies = &jar, basic_auth = Basic_Credentials{username = "user", password = "pass", set = true}}
	resp, body, perr := pool_request(&pool, Request{method = .GET, url = url}, opts, allocator)
	testing.expect(t, perr == nil, "first pool_request failed")
	testing.expect_value(t, string(body), "ok")
	free_response(resp, allocator)
	runtime.delete(body, allocator)
	testing.expect_value(t, cookie_jar_count(&jar, 0), 1)
	resp2, body2, perr2 := pool_request(&pool, Request{method = .GET, url = url}, opts, allocator)
	testing.expect(t, perr2 == nil, "second pool_request failed")
	free_response(resp2, allocator)
	runtime.delete(body2, allocator)
	captured := pool_captured(server, allocator)
	defer runtime.delete(captured, allocator)
	testing.expect_value(t, count_substring(captured, "Authorization: Basic dXNlcjpwYXNz"), 2)
	testing.expect_value(t, count_substring(captured, "Cookie: sid=abc"), 1)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}
