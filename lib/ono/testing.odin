package ono

import "core:mem"
import "core:time"
import njson "onaz:encoding/njson"
import "onaz:net/http/server"
import "onaz:net/loop"

// TEST_MAX_RESPONSE_BYTES is the largest response that a test client keeps.
@(private)
TEST_MAX_RESPONSE_BYTES :: 64 * 1024 * 1024

// TEST_DEFAULT_TIMEOUT_MS is how long a request may take when no limit is set.
@(private)
TEST_DEFAULT_TIMEOUT_MS :: 5000

// TEST_CLIENT_MAX_BACKPRESSURE is the output queue limit of the test client socket.
@(private)
TEST_CLIENT_MAX_BACKPRESSURE :: 64 * 1024

// Test_Error tells why a test request did not produce a complete answer.
Test_Error :: enum {
	None,
	Timeout,
	Closed,
	Invalid,
	Bad_Request,
	Bad_Response,
	Too_Large,
	Out_Of_Memory,
}

// Test_Options configures a test client for test_client.
Test_Options :: struct {
	timeout_ms:   int, // Milliseconds one request may take. 0 or less = 5000.
	keep_cookies: bool, // Send saved Set-Cookie values back in later requests when true.
}

// Test_Answer is one answer of test_send or test_more. Its slices stay valid until the next call.
Test_Answer :: struct {
	status:  int,
	headers: []Header_Pair,
	body:    []u8,
	error:   Test_Error,
}

// Test_Conn is the small socket extension of the test client end of the pair.
@(private)
Test_Conn :: struct {
	client: rawptr,
}

// Test_Body_Mode tells how the engine framed the body of the answer.
@(private)
Test_Body_Mode :: enum u8 {
	None,
	Length,
	Chunked,
	Close,
}

// Test_Client is a client for one app on the current thread's loop. It owns that thread's loop
// until test_end. Create and use it on the same thread.
Test_Client :: struct($S: typeid) {
	worker:         Loop_Worker(S),
	allocator:      mem.Allocator,
	options:        Test_Options,
	timeout:        time.Duration,
	client_ctx:     loop.Context,
	server_sock:    loop.Socket,
	client_sock:    loop.Socket,
	connected:      bool,
	client_open:    bool,
	last_close:     bool,
	out:            [dynamic]u8,
	out_pos:        int,
	raw:            [dynamic]u8,
	decode:         [dynamic]u8,
	head_copy:      [dynamic]u8,
	headers:        [dynamic]Header_Pair,
	answer:         Test_Answer,
	head_done:      bool,
	head_len:       int,
	head_status:    int,
	body_mode:      Test_Body_Mode,
	content_length: u64,
	peer_ended:     bool,
	sock_closed:    bool,
	parse_error:    Test_Error,
	write_error:    Test_Error,
	cookies_done:   bool,
	head_request:   bool,
	cookies:        [dynamic]Header_Pair,
}

// test_error_text returns a short text for a Test_Error, for messages in tests.
test_error_text :: proc(e: Test_Error) -> string {
	switch e {
	case .None:
		return "ok"
	case .Timeout:
		return "the answer did not finish in time"
	case .Closed:
		return "the connection closed before the answer completed"
	case .Invalid:
		return "the test client is not valid or not on the loop's thread"
	case .Bad_Request:
		return "the request has a bad method, target or header"
	case .Bad_Response:
		return "the answer is not valid HTTP"
	case .Too_Large:
		return "the answer is too large"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return "unknown error"
}

// test_error_from_loop maps a loop error to a Test_Error.
@(private)
test_error_from_loop :: proc(err: loop.Error) -> Test_Error {
	switch err {
	case .None:
		return .None
	case .Allocation:
		return .Out_Of_Memory
	case .Invalid:
		return .Invalid
	case .Unsupported, .Permission_Denied, .System, .Capacity, .Backpressure, .Closed:
		return .Closed
	}
	return .Closed
}

// test_client_from_socket returns the test client of a client socket extension.
@(private)
test_client_from_socket :: proc(l: ^loop.Loop, s: loop.Socket) -> rawptr {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return nil
	}
	return (^Test_Conn)(ext).client
}

// test_client_release frees the arrays and the client itself.
@(private)
test_client_release :: proc(t: ^Test_Client($S)) {
	for c in t.cookies {
		delete(c.name, t.allocator)
		delete(c.value, t.allocator)
	}
	delete(t.cookies)
	delete(t.out)
	delete(t.raw)
	delete(t.decode)
	delete(t.head_copy)
	delete(t.headers)
	free(t, t.allocator)
}

// test_client_connect creates the local socket pair and arms the client callbacks.
@(private)
test_client_connect :: proc(t: ^Test_Client($S)) -> loop.Error {
	if t.connected {
		return .None
	}
	l := &t.worker.server.lp
	left, right, err := loop.socket_pair(l, &t.worker.server.ctx, &t.client_ctx)
	if err != .None {
		return err
	}
	t.server_sock = left
	t.client_sock = right
	t.connected = true
	t.client_open = false
	t.peer_ended = false
	t.sock_closed = false
	ext := cast(^Test_Conn)loop.socket_ext(l, right)
	if ext != nil {
		ext.client = rawptr(t)
	}
	return .None
}

// test_client_drop closes both ends of the current pair.
@(private)
test_client_drop :: proc(t: ^Test_Client($S)) {
	l := &t.worker.server.lp
	if t.client_sock != 0 {
		loop.close(l, t.client_sock)
		t.client_sock = 0
	}
	if t.server_sock != 0 {
		loop.close(l, t.server_sock)
		t.server_sock = 0
	}
	t.connected = false
	t.client_open = false
	t.last_close = false
}

// test_reset_response forgets the previous answer and its parse state.
@(private)
test_reset_response :: proc(t: ^Test_Client($S)) {
	clear(&t.raw)
	clear(&t.decode)
	clear(&t.head_copy)
	clear(&t.headers)
	t.answer = {}
	t.head_done = false
	t.head_len = 0
	t.head_status = 0
	t.body_mode = .None
	t.content_length = 0
	t.peer_ended = false
	t.sock_closed = false
	t.parse_error = .None
	t.write_error = .None
	t.cookies_done = false
	t.head_request = false
}

// test_flush_request writes the queued request bytes and keeps what the socket did not take.
@(private)
test_flush_request :: proc(l: ^loop.Loop, t: ^Test_Client($S), s: loop.Socket) {
	for t.out_pos < len(t.out) {
		n, err := loop.write(l, s, t.out[t.out_pos:])
		if n < 0 {
			n = 0
		}
		remaining := len(t.out) - t.out_pos
		if n > remaining {
			n = remaining
		}
		t.out_pos += n
		if err == .Backpressure {
			return
		}
		if err != .None {
			t.write_error = test_error_from_loop(err)
			loop.close(l, s)
			return
		}
		if n == 0 {
			return
		}
	}
}

// test_client_data adds received bytes to the response buffer.
@(private)
test_client_data :: proc(t: ^Test_Client($S), data: []u8) {
	if t.parse_error != .None || len(data) == 0 {
		return
	}
	if len(t.raw) > TEST_MAX_RESPONSE_BYTES - len(data) {
		t.parse_error = .Too_Large
		return
	}
	if _, err := append(&t.raw, ..data); err != nil {
		t.parse_error = .Out_Of_Memory
	}
}

// test_client_writable marks the socket open and sends waits of the request.
@(private)
test_client_writable :: proc(l: ^loop.Loop, t: ^Test_Client($S), s: loop.Socket) {
	t.client_open = true
	if t.out_pos < len(t.out) {
		test_flush_request(l, t, s)
	}
}

// test_client_end notes the peer FIN and closes the client end.
@(private)
test_client_end :: proc(l: ^loop.Loop, t: ^Test_Client($S), s: loop.Socket) {
	t.peer_ended = true
	loop.close(l, s)
}

// test_client_close notes that the client end is gone.
@(private)
test_client_close :: proc(t: ^Test_Client($S)) {
	t.sock_closed = true
	t.client_open = false
}

// test_client_init_arrays makes every dynamic field use the client allocator.
@(private)
test_client_init_arrays :: proc(t: ^Test_Client($S)) {
	t.out = make([dynamic]u8, 0, 0, t.allocator)
	t.raw = make([dynamic]u8, 0, 0, t.allocator)
	t.decode = make([dynamic]u8, 0, 0, t.allocator)
	t.head_copy = make([dynamic]u8, 0, 0, t.allocator)
	t.headers = make([dynamic]Header_Pair, 0, 0, t.allocator)
	t.cookies = make([dynamic]Header_Pair, 0, 0, t.allocator)
}

// test_client creates a client for app a on a local socket pair (no port), running the real parser, router,
// middleware and answer writer on the calling thread's loop.
// Fails: .Invalid for a nil app; .Allocation and the compile or setup loop errors otherwise.
// Memory: the client owns its loop and buffers in allocator. Free with test_end.
// Thread: create, use and end it on one thread. Use: t, _ := ono.test_client(&app) or_return. See: test_send
@(require_results)
test_client :: proc(a: ^App($S), opts := Test_Options{}, allocator := context.allocator) -> (^Test_Client(S), loop.Error) {
	if a == nil {
		return nil, .Invalid
	}
	root := app_root(a)
	if root == nil {
		return nil, .Invalid
	}
	if cerr := app_compile_and_start(root); cerr != .None {
		return nil, cerr
	}
	if aerr := async_runtime_start_for(root); aerr != .None {
		mount_mark_started(root, -1)
		return nil, aerr
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	t, err := new(Test_Client(S), alloc)
	if err != nil {
		mount_mark_started(root, -1)
		return nil, .Allocation
	}
	t.allocator = alloc
	t.options = opts
	if t.options.timeout_ms <= 0 {
		t.options.timeout_ms = TEST_DEFAULT_TIMEOUT_MS
	}
	t.timeout = time.Duration(t.options.timeout_ms) * time.Millisecond
	test_client_init_arrays(t)
	w := &t.worker
	w.app = root
	w.allocator = alloc
	if perr := worker_prepare(w); perr != .None {
		test_client_release(t)
		mount_mark_started(root, -1)
		return nil, perr
	}
	options := worker_server_options(w)
	options.reuse_port = false
	if serr := server.server_init(&w.server, options, alloc); serr != .None {
		worker_resources_release(w)
		test_client_release(t)
		mount_mark_started(root, -1)
		return nil, serr
	}
	if werr := ws_worker_start(w); werr != .None {
		worker_resources_release(w)
		test_client_release(t)
		mount_mark_started(root, -1)
		return nil, werr
	}
	if lerr := mw_loop_run_start(&w.loop_run, &w.server.lp); lerr != .None {
		worker_resources_release(w)
		test_client_release(t)
		mount_mark_started(root, -1)
		return nil, lerr
	}
	worker_loop_start(w)
	w.server.lp.sweep_data = w
	w.server.lp.on_sweep = proc(l: ^loop.Loop, data: rawptr) {
		_ = l
		worker_on_sweep(cast(^Loop_Worker(S))data)
	}
	t.client_ctx = loop.Context{
		ext_size = size_of(Test_Conn),
		max_backpressure = TEST_CLIENT_MAX_BACKPRESSURE,
		on_open = proc(l: ^loop.Loop, s: loop.Socket) {
			raw := test_client_from_socket(l, s)
			if raw == nil {
				return
			}
			test_client_writable(l, cast(^Test_Client(S))raw, s)
		},
		on_writable = proc(l: ^loop.Loop, s: loop.Socket) {
			raw := test_client_from_socket(l, s)
			if raw == nil {
				return
			}
			test_client_writable(l, cast(^Test_Client(S))raw, s)
		},
		on_data = proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
			raw := test_client_from_socket(l, s)
			if raw == nil {
				return
			}
			test_client_data(cast(^Test_Client(S))raw, data)
		},
		on_end = proc(l: ^loop.Loop, s: loop.Socket) {
			raw := test_client_from_socket(l, s)
			if raw == nil {
				return
			}
			test_client_end(l, cast(^Test_Client(S))raw, s)
		},
		on_close = proc(l: ^loop.Loop, s: loop.Socket) {
			raw := test_client_from_socket(l, s)
			if raw == nil {
				return
			}
			test_client_close(cast(^Test_Client(S))raw)
		},
	}
	if cerr := test_client_connect(t); cerr != .None {
		worker_resources_release(w)
		test_client_release(t)
		mount_mark_started(root, -1)
		return nil, cerr
	}
	return t, .None
}

// test_end closes the socket pair and releases the loop and all test client memory.
// Fails: none. A nil client does nothing. Thread: the thread that created it. See: test_client
test_end :: proc(t: ^Test_Client($S)) {
	if t == nil {
		return
	}
	root := t.worker.app
	test_client_drop(t)
	worker_resources_release(&t.worker)
	if root != nil {
		mount_mark_started(root, -1)
	}
	test_client_release(t)
}

// test_header returns the first answer header with name, ignoring case, and whether it exists.
// Memory: valid until the next test_send or test_more. See: test_send, Test_Answer
test_header :: proc(a: ^Test_Answer, name: string) -> (string, bool) {
	if a == nil {
		return "", false
	}
	for h in a.headers {
		if eq_ci_ascii(h.name, name) {
			return h.value, true
		}
	}
	return "", false
}

// test_json unmarshals the answer body as JSON into out.
// Fails: false for a nil answer or out, an answer error, an empty body, or invalid JSON.
// Memory: texts and slices in out use the context allocator; the caller frees them.
// See: test_send, bind_json
test_json :: proc(a: ^Test_Answer, out: ^$T) -> bool {
	if a == nil || out == nil || a.error != .None || len(a.body) == 0 {
		return false
	}
	uerr := njson.unmarshal(a.body, out, njson.UNMARSHAL_DEFAULT, context.allocator)
	return uerr.kind == .None
}

// test_send sends one request through the real stack without a port and runs until the answer is complete or
// the time limit (Test_Options.timeout_ms) ends. The failure kind is Test_Answer.error.
// Fails: .Timeout, .Closed, .Invalid (nil client), .Bad_Request, .Bad_Response, .Too_Large over 64 MiB, .Out_Of_Memory.
// Memory: headers and body stay valid until the next test_send or test_more. Thread: the creating thread.
// See: test_more, test_client, Test_Answer
test_send :: proc(
	t: ^Test_Client($S),
	method, target: string,
	body: []u8 = nil,
	headers: []Header_Pair = nil,
) -> Test_Answer {
	ans: Test_Answer
	if t == nil {
		ans.error = .Invalid
		return ans
	}
	if t.connected && (t.last_close || t.peer_ended || t.sock_closed || !t.cookies_done) {
		test_client_drop(t)
	}
	t.last_close = false
	if !t.connected {
		if cerr := test_client_connect(t); cerr != .None {
			ans.error = test_error_from_loop(cerr)
			return ans
		}
	}
	test_reset_response(t)
	if perr := test_build_request(t, method, target, body, headers); perr != .None {
		t.answer.error = perr
		return t.answer
	}
	if t.client_open {
		test_flush_request(&t.worker.server.lp, t, t.client_sock)
	}
	complete, werr := test_run_until(t, test_done_complete)
	if complete {
		test_finalize_answer(t)
	} else {
		_ = test_update_answer(t)
		if t.answer.error == .None {
			t.answer.error = werr
		}
		if t.answer.error == .None {
			t.answer.error = .Timeout
		}
	}
	if t.answer.error != .Timeout && t.answer.error != .None {
		test_client_drop(t)
	}
	if t.last_close {
		test_client_drop(t)
	}
	return t.answer
}

// test_more runs the loop again for an answer that stays open (a stream, SSE, or a late reply).
// It returns as soon as new bytes arrive or the answer completes.
// Fails: .Timeout when nothing came before the limit; .Closed when not connected or the peer ended;
// the loop error mapped to Test_Error otherwise. Memory: as test_send, until the next call.
// Thread: the creating thread. See: test_send, sse_begin, live_open
test_more :: proc(t: ^Test_Client($S)) -> Test_Answer {
	ans: Test_Answer
	if t == nil {
		ans.error = .Invalid
		return ans
	}
	if !t.connected {
		ans.error = .Closed
		return ans
	}
	seen := len(t.raw)
	start := time.tick_now()
	l := &t.worker.server.lp
	for {
		if test_update_answer(t) {
			test_finalize_answer(t)
			if t.last_close {
				test_client_drop(t)
			}
			return t.answer
		}
		if len(t.raw) > seen {
			return t.answer
		}
		if t.parse_error != .None || t.write_error != .None || t.peer_ended || t.sock_closed {
			if t.answer.error == .None {
				t.answer.error = t.parse_error if t.parse_error != .None else .Closed
			}
			test_client_drop(t)
			return t.answer
		}
		wait := test_remaining_ms(start, t.timeout)
		if wait == 0 {
			t.answer.error = .Timeout
			return t.answer
		}
		prev_ws_loop := ws_current_loop
		if t.worker.ws != nil {
			ws_current_loop = t.worker.ws
		}
		lerr := loop.loop_run_once(l, wait)
		ws_current_loop = prev_ws_loop
		if lerr != .None {
			t.answer.error = test_error_from_loop(lerr)
			test_client_drop(t)
			return t.answer
		}
	}
}
