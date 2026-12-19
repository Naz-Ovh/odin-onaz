package server

import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

@(private)
scan_headers_text :: proc (t: ^testing.T, text: string, minor: int) -> Request_Header_Info {
	buf: [256]u8 = ---
	if len(text) > len(buf) {
		testing.expectf(t, false, "header case too long: %d bytes", len(text))
		return {}
	}
	copy(buf[:], text)
	headers: [16]parse.Header
	_, status := parse.parse_headers(buf[:len(text)], headers[:])
	testing.expect_value(t, status, parse.Status.Complete)
	return scan_request_headers(headers[:parse.headers_count(headers[:])], minor)
}

@(test)
test_scan_request_headers_semantics :: proc (t: ^testing.T) {
	base := scan_headers_text(t, "Host: x\r\nContent-Length: 5\r\n\r\n", 1)
	testing.expect(t, base.content_ok && base.content_length.(u64) == 5)
	testing.expect(t, !base.transfer_present && base.transfer_ok &&
		!base.connection_close && !base.expect_continue && !base.upgrade_present)

	same := scan_headers_text(t, "Content-Length: 5\r\ncontent-length: 5\r\n\r\n", 1)
	testing.expect(t, same.content_ok && same.content_length.(u64) == 5)
	conflict := scan_headers_text(t, "Content-Length: 5\r\nContent-Length: 6\r\n\r\n", 1)
	testing.expect(t, !conflict.content_ok)
	bad_cl := scan_headers_text(t, "Content-Length: 5x\r\n\r\n", 1)
	testing.expect(t, !bad_cl.content_ok)

	te_ok := scan_headers_text(t, "Transfer-Encoding: \t, CHUNKED ,\r\n\r\n", 1)
	testing.expect(t, te_ok.transfer_present && te_ok.transfer_ok && te_ok.transfer_chunked)
	te_dup := scan_headers_text(t,
		"Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n", 1)
	testing.expect(t, te_dup.transfer_present && !te_dup.transfer_ok)
	te_bad := scan_headers_text(t, "Transfer-Encoding: gzip, chunked\r\n\r\n", 1)
	testing.expect(t, te_bad.transfer_present && !te_bad.transfer_ok && !te_bad.transfer_chunked)
	te_empty := scan_headers_text(t, "Transfer-Encoding:\r\n\r\n", 1)
	testing.expect(t, te_empty.transfer_present && !te_empty.transfer_ok)

	conn := scan_headers_text(t, "Connection: keep-alive, Upgrade\r\n\r\n", 1)
	testing.expect(t, !conn.connection_close && !conn.connection_keep_alive)
	conn10 := scan_headers_text(t, "Connection: keep-alive, Upgrade\r\n\r\n", 0)
	testing.expect(t, !conn10.connection_close && conn10.connection_keep_alive)
	close10 := scan_headers_text(t, "Connection: keep-alive\r\nConnection: close\r\n\r\n", 0)
	testing.expect(t, close10.connection_close)

	expect10 := scan_headers_text(t, "Expect: 100-continue\r\n\r\n", 0)
	testing.expect(t, !expect10.expect_continue)
	expect11 := scan_headers_text(t, "Expect: 100-continue\r\n\r\n", 1)
	testing.expect(t, expect11.expect_continue)

	up_empty := scan_headers_text(t, "Upgrade:\r\nUpgrade: websocket\r\n\r\n", 1)
	testing.expect(t, up_empty.upgrade_seen && !up_empty.upgrade_present)
	up_present := scan_headers_text(t, "Upgrade: websocket\r\nUpgrade:\r\n\r\n", 1)
	testing.expect(t, up_present.upgrade_seen && up_present.upgrade_present)
}

// Count_Snapshot is caller-owned and must outlive the server loop join if
// a deferred callback is still pending. count/done are published under mutex
// before cond_broadcast, so the waiter observes them via the same lock.
@(private)
Count_Snapshot :: struct {
	track: ^mem.Tracking_Allocator,
	mutex: sync.Mutex,
	cond:  sync.Cond,
	count: i64,
	done:  bool,
}

@(private)
snapshot_count :: proc (l: ^loop.Loop, data: rawptr) {
	st := cast(^Count_Snapshot)data
	sync.mutex_lock(&st.mutex)
	st.count = st.track.total_allocation_count
	st.done = true
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mutex)
}

@(private)
request_alloc_count :: proc (
	t: ^testing.T,
	ts: ^Test_Server,
	snap: ^Count_Snapshot,
	track: ^mem.Tracking_Allocator,
) -> (count: i64, ok: bool) {
	srv_loop := server_loop(&ts.srv)
	if !testing.expect(t, srv_loop != nil, "server loop unavailable") {
		return 0, false
	}
	sync.mutex_lock(&snap.mutex)
	snap.track = track
	snap.count = 0
	snap.done = false
	sync.mutex_unlock(&snap.mutex)
	if err := loop.loop_defer(srv_loop, snapshot_count, cast(rawptr)snap); err != .None {
		testing.expectf(t, false, "snapshot defer failed: %v", err)
		return 0, false
	}
	sync.mutex_lock(&snap.mutex)
	for !snap.done {
		if !sync.cond_wait_with_timeout(&snap.cond, &snap.mutex, 2 * time.Second) &&
		   !snap.done {
			sync.mutex_unlock(&snap.mutex)
			testing.expect(t, false, "snapshot timed out")
			return 0, false
		}
	}
	count = snap.count
	sync.mutex_unlock(&snap.mutex)
	return count, true
}

@(test)
test_keepalive_requests_no_allocations :: proc (t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	router: Router
	router_init(&router, allocator)
	if !testing.expect(t, router_add(&router, "GET", "/", Handler{on_request = hello_root}), "add route") {
		router_destroy(&router)
		return
	}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}, allocator) {
		router_destroy(&router)
		return
	}
	c, ok := client_dial(t, ts.port)
	if !ok {
		stop_server(&ts)
		router_destroy(&router)
		return
	}
	// Distinct caller-owned snapshots stay valid through stop_server/join
	// even if a deferred snapshot times out.
	base_snap: Count_Snapshot
	after_snap: Count_Snapshot
	body: [64]u8
	request := "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
	testing.expect(t, client_send_str(&c, request))
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 5 && string(body[:n]) == "hello")
	baseline, base_ok := request_alloc_count(t, &ts, &base_snap, &track)
	if testing.expect(t, base_ok) {
		testing.expect(t, baseline > 0)
		for _ in 0 ..< 64 {
			testing.expect(t, client_send_str(&c, request))
			status, n, rok = client_read_response(&c, body[:])
			if !testing.expect(t, rok && status == 200 && n == 5 &&
			                    string(body[:n]) == "hello") {
				break
			}
		}
		after, after_ok := request_alloc_count(t, &ts, &after_snap, &track)
		if testing.expect(t, after_ok) {
			testing.expect_value(t, after, baseline)
		}
	}
	client_close(&c)
	stop_server(&ts)
	router_destroy(&router)
}

@(test)
test_request_framing_headers_wire :: proc (t: ^testing.T) {
	router: Router
	router_init(&router)
	if !testing.expect(t, router_add(&router, "GET", "/", Handler{on_request = hello_root}), "add GET /") {
		router_destroy(&router)
		return
	}
	if !testing.expect(t, router_add(&router, "POST", "/", Handler{on_request = hello_root}), "add POST /") {
		router_destroy(&router)
		return
	}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{router = &router}) {
		router_destroy(&router)
		return
	}
	body: [64]u8
	reject := [3]string{
		"GET / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n",
		"POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n",
		"POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n",
	}
	for req in reject {
		c, ok := client_dial(t, ts.port)
		if !ok {
			break
		}
		testing.expect(t, client_send_str(&c, req))
		status, _, rok := client_read_response(&c, body[:])
		testing.expectf(t, rok && status == 400, "request %q gave status %d ok=%v", req, status, rok)
		client_close(&c)
	}
	c, ok := client_dial(t, ts.port)
	if ok {
		testing.expect(t, client_send_str(&c,
			"POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: \t, CHUNKED ,\r\n\r\n0\r\n\r\n"))
		status, n, rok := client_read_response(&c, body[:])
		testing.expect(t, rok && status == 200 && n == 5 && string(body[:n]) == "hello")
		client_close(&c)
	}
	stop_server(&ts)
	router_destroy(&router)
}
