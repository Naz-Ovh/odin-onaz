package ono

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

// Failing_Alloc fails one chosen allocation made by ono's request path.
@(private = "file")
Failing_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int,
	size:    int,
}

@(private = "file")
failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	f := cast(^Failing_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		// Sequentially consistent: the test thread arms and reads while the loop allocates.
		want := sync.atomic_load(&f.size)
		ours := strings.has_suffix(loc.file_path, "/ono/server.odin") || strings.has_suffix(loc.file_path, "/ono/server_dispatch.odin") || strings.has_suffix(loc.file_path, "/ono/server_launch.odin") || strings.has_suffix(loc.file_path, "/ono/pending.odin")
		if ours && (want == 0 || want == size) {
			if sync.atomic_add(&f.calls, 1) + 1 == sync.atomic_load(&f.fail_at) {
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// arm makes the fail_at-th matching allocation from now on fail; zero only counts.
@(private = "file")
arm :: proc(f: ^Failing_Alloc, fail_at: int, size := 0) {
	sync.atomic_store(&f.fail_at, 0)
	sync.atomic_store(&f.calls, 0)
	sync.atomic_store(&f.size, size)
	sync.atomic_store(&f.fail_at, fail_at)
}

@(private = "file")
Fixture :: struct {
	failing: Failing_Alloc,
	app:     App(Test_State),
	server:  Running_Server(Test_State),
}

@(private = "file")
upload_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return text(200, fmt.aprintf("%d:%s", len(body(c)), body(c)[:min(len(body(c)), 8)], allocator = c.arena))
}

@(private = "file")
ping_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "pong")
}

@(private = "file")
fixture_start :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	f.failing.backing = context.allocator
	allocator := runtime.Allocator{procedure = failing_proc, data = &f.failing}
	f.app = app_init(Test_State, Test_State{}, allocator = allocator)
	post(&f.app, "/upload", upload_handler)
	get(&f.app, "/ping", ping_handler)
	rs, err := start(&f.app, "127.0.0.1", 0)
	f.server = rs
	testing.expectf(t, err == .None, "start failed: %v", err)
	return err == .None
}

@(private = "file")
fixture_stop :: proc(f: ^Fixture) {
	stop(&f.server)
	app_destroy(&f.app)
}

@(private = "file")
dial :: proc(t: ^testing.T, f: ^Fixture) -> Socket_Client {
	c, ok := client_dial(f.server.port)
	testing.expect(t, ok, "dial failed")
	return c
}

@(private = "file")
send :: proc(t: ^testing.T, c: ^Socket_Client, data: string) {
	testing.expect(t, client_send_str(c, data), "send failed")
}

@(private = "file")
send_fill :: proc(t: ^testing.T, c: ^Socket_Client, count: int) {
	data := strings.repeat("a", count)
	defer delete(data)
	send(t, c, data)
}

// expect_response reads one Content-Length framed response from an open connection.
@(private = "file")
expect_response :: proc(t: ^testing.T, c: ^Socket_Client, status: int, want: string, loc := #caller_location) {
	res: Test_Response
	for res.head_len < len(res.head) && !strings.has_suffix(string(res.head[:res.head_len]), "\r\n\r\n") {
		b, ok := client_read_byte(c)
		if !ok {
			break
		}
		res.head[res.head_len] = b
		res.head_len += 1
	}
	line: parse.Response_Line
	headers: [32]parse.Header
	_, parsed := parse.parse_response(res.head[:res.head_len], &line, headers[:])
	testing.expectf(t, parsed == .Complete, "no response: %v", parsed, loc = loc)
	if parsed != .Complete {
		return
	}
	value, has_length := parse.header_get(headers[:line.header_count], "Content-Length")
	length, valid := parse.parse_u64_decimal(value)
	if has_length && valid && length <= u64(len(res.body)) && client_read_exact(c, res.body[:length]) {
		res.body_len = int(length)
	}
	got := string(res.body[:res.body_len])
	testing.expectf(t, int(line.status) == status, "status %d want %d", line.status, status, loc = loc)
	testing.expectf(t, got == want, "body %q want %q", got, want, loc = loc)
}

@(private = "file")
expect_no_memory :: proc(t: ^testing.T, c: ^Socket_Client, loc := #caller_location) {
	expect_response(t, c, 500, "Internal Server Error\n", loc)
}

// expect_ping proves the connection carries no second answer for the failed request.
@(private = "file")
expect_ping :: proc(t: ^testing.T, c: ^Socket_Client, loc := #caller_location) {
	send(t, c, "GET /ping HTTP/1.1\r\nHost: x\r\n\r\n")
	expect_response(t, c, 200, "pong", loc)
}

// open_upload sends a head and waits for 100 Continue, so the request holds its slot.
@(private = "file")
open_upload :: proc(t: ^testing.T, f: ^Fixture, length: int) -> Socket_Client {
	c := dial(t, f)
	head := fmt.aprintf("POST /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: %d\r\n\r\n", length)
	defer delete(head)
	send(t, &c, head)
	line: [64]u8
	n, ok := client_read_line(&c, line[:])
	testing.expect(t, ok && string(line[:n]) == "HTTP/1.1 100 Continue", "no 100 Continue")
	_, ok = client_read_line(&c, line[:])
	testing.expect(t, ok, "no end of 100 Continue")
	return c
}

// expect_healthy overlaps two uploads, which would share a slot after a double release.
@(private = "file")
expect_healthy :: proc(t: ^testing.T, f: ^Fixture) {
	arm(&f.failing, 0)
	hits := f.app.state.hits
	first := open_upload(t, f, 5)
	defer client_close(&first)
	second := open_upload(t, f, 3)
	defer client_close(&second)
	send(t, &first, "first")
	expect_response(t, &first, 200, "5:first")
	send(t, &second, "two")
	expect_response(t, &second, 200, "3:two")
	testing.expect_value(t, f.app.state.hits, hits + 2)
}

@(private = "file")
CHUNKED_HEAD :: "POST /upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"

// wait_allocations blocks until the loop has made count matching allocations.
@(private = "file")
wait_allocations :: proc(t: ^testing.T, f: ^Fixture, count: int) {
	start_tick := time.tick_now()
	for sync.atomic_load(&f.failing.calls) < count {
		if time.tick_since(start_tick) > 3 * time.Second {
			testing.expect(t, false, "expected allocation never happened")
			return
		}
		time.sleep(time.Millisecond)
	}
}

@(test)
test_body_failure_slot_setup :: proc(t: ^testing.T) {
	// Slot, head, header and body buffers, then pool growth.
	for fail_at in 1 ..= 5 {
		for chunked in ([2]bool{false, true}) {
			f: Fixture
			if !fixture_start(t, &f) {
				return
			}
			defer fixture_stop(&f)
			holders: [4]Socket_Client
			for &holder in holders {
				holder = open_upload(t, &f, 1)
			}
			c := dial(t, &f)
			defer client_close(&c)
			arm(&f.failing, fail_at)
			send(t, &c, chunked ? CHUNKED_HEAD : "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\n")
			expect_no_memory(t, &c)
			send(t, &c, chunked ? "5\r\nhello\r\n0\r\n\r\n" : "hello")
			expect_ping(t, &c)
			testing.expect_value(t, f.app.state.hits, 0)
			for &holder in holders {
				send(t, &holder, "h")
				expect_response(t, &holder, 200, "1:h")
				client_close(&holder)
			}
			expect_healthy(t, &f)
		}
	}
}

@(test)
test_body_failure_head_copy :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	c := dial(t, &f)
	defer client_close(&c)
	arm(&f.failing, 1)
	send(t, &c, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nX-Big: ")
	send_fill(t, &c, 5000)
	send(t, &c, "\r\n\r\n")
	expect_no_memory(t, &c)
	send(t, &c, "hello")
	expect_ping(t, &c)
	testing.expect_value(t, f.app.state.hits, 0)
	expect_healthy(t, &f)
}

@(test)
test_body_failure_first_growth :: proc(t: ^testing.T) {
	for chunked in ([2]bool{false, true}) {
		f: Fixture
		if !fixture_start(t, &f) {
			return
		}
		defer fixture_stop(&f)
		c := dial(t, &f)
		defer client_close(&c)
		arm(&f.failing, 1)
		// 0x4e20 is 20000, past the 16384 bytes a slot starts with.
		send(t, &c, chunked ? CHUNKED_HEAD + "4e20\r\n" : "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 30000\r\n\r\n")
		send_fill(t, &c, 20000)
		expect_no_memory(t, &c)
		if chunked {
			send(t, &c, "\r\n3\r\nend\r\n0\r\n\r\n")
		} else {
			send_fill(t, &c, 10000)
		}
		expect_ping(t, &c)
		testing.expect_value(t, f.app.state.hits, 0)
		expect_healthy(t, &f)
	}
}

@(test)
test_body_failure_later_piece :: proc(t: ^testing.T) {
	for chunked in ([2]bool{false, true}) {
		f: Fixture
		if !fixture_start(t, &f) {
			return
		}
		defer fixture_stop(&f)
		c := dial(t, &f)
		defer client_close(&c)
		arm(&f.failing, 2)
		send(t, &c, chunked ? CHUNKED_HEAD + "4e20\r\n" : "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 90000\r\n\r\n")
		send_fill(t, &c, 20000)
		wait_allocations(t, &f, 1)
		// The first growth holds at most 52768 bytes, so these force a second one.
		if chunked {
			send(t, &c, "\r\nea60\r\n")
		}
		send_fill(t, &c, 60000)
		expect_no_memory(t, &c)
		if chunked {
			send(t, &c, "\r\n3\r\nend\r\n0\r\n\r\n")
		} else {
			send_fill(t, &c, 10000)
		}
		expect_ping(t, &c)
		testing.expect_value(t, f.app.state.hits, 0)
		expect_healthy(t, &f)
	}
}

@(test)
test_body_failure_last_piece :: proc(t: ^testing.T) {
	for chunked in ([2]bool{false, true}) {
		f: Fixture
		if !fixture_start(t, &f) {
			return
		}
		defer fixture_stop(&f)
		c := dial(t, &f)
		defer client_close(&c)
		arm(&f.failing, 1)
		// Only byte 16385 needs growth. The chunked end travels in the same send as the data.
		data := strings.repeat("a", 16385)
		defer delete(data)
		request := strings.concatenate(
			chunked ? []string{CHUNKED_HEAD, "4001\r\n", data, "\r\n0\r\n\r\n"} :
			[]string{"POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 16385\r\n\r\n", data},
		)
		defer delete(request)
		send(t, &c, request)
		expect_no_memory(t, &c)
		expect_ping(t, &c)
		testing.expect_value(t, f.app.state.hits, 0)
		expect_healthy(t, &f)
	}
}

@(test)
test_body_failure_then_disconnect :: proc(t: ^testing.T) {
	for chunked in ([2]bool{false, true}) {
		f: Fixture
		if !fixture_start(t, &f) {
			return
		}
		defer fixture_stop(&f)
		c := dial(t, &f)
		arm(&f.failing, 1)
		send(t, &c, chunked ? CHUNKED_HEAD + "4e20\r\n" : "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 30000\r\n\r\n")
		send_fill(t, &c, 20000)
		expect_no_memory(t, &c)
		client_close(&c)
		testing.expect_value(t, f.app.state.hits, 0)
		expect_healthy(t, &f)
	}
}

@(test)
test_body_failure_pool_shrink :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	c := dial(t, &f)
	defer client_close(&c)
	// The replacement buffer of an oversized slot is the only 16384 byte request.
	arm(&f.failing, 1, 16384)
	send(t, &c, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 100000\r\n\r\n")
	send_fill(t, &c, 100000)
	expect_response(t, &c, 200, "100000:aaaaaaaa")
	wait_allocations(t, &f, 1)
	expect_healthy(t, &f)
}

@(test)
test_body_failure_pool_start :: proc(t: ^testing.T) {
	// start's two slices precede the pool list and the warm slot.
	for fail_at in 3 ..= 4 {
		failing := Failing_Alloc{backing = context.allocator}
		app := app_init(Test_State, Test_State{}, allocator = runtime.Allocator{failing_proc, &failing})
		defer app_destroy(&app)
		arm(&failing, fail_at)
		rs, err := start(&app, "127.0.0.1", 0)
		defer stop(&rs)
		if fail_at == 3 {
			testing.expect_value(t, err, loop.Error.Allocation)
		} else {
			testing.expect_value(t, err, loop.Error.None)
		}
	}
}
