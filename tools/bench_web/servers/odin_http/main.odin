package main

// The library-level Odin server of the cross-framework benchmark:
// onaz:net/http/server without ono, onaz:net/ws/server for /ws and
// onaz:encoding/njson for JSON. One server thread per --loops value, each
// with its own loop and SO_REUSEPORT listener, like the other servers.

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:strings"
import "core:thread"
import "core:time"
import njson "onaz:encoding/njson"
import loop "onaz:net/loop"
import server "onaz:net/http/server"
import wsx "onaz:net/ws/server"

FILE_BYTES :: 64 * 1024
TEXT_CT :: "text/plain; charset=utf-8"
JSON_CT :: "application/json"
FILE_CT :: "application/octet-stream"
ROOT_BODY :: "Hello, World!"
JSON_MAX_BODY :: 64 * 1024

file_body: []u8

// User_View is the answer of GET /user/:id.
User_View :: struct {
	id:   string `json:"id"`,
	name: string `json:"name"`,
}

// Json_Body is the request and answer of POST /json.
Json_Body :: struct {
	name: string `json:"name"`,
	age:  int    `json:"age"`,
}

// Json_State accumulates one POST /json body across on_body calls.
Json_State :: struct {
	w:   ^Worker,
	buf: [dynamic]u8,
}

// Worker is one server thread with its HTTP server, WebSocket hub and cache.
Worker :: struct {
	srv:    server.Server,
	hub:    ^wsx.Server,
	cache:  njson.Schema_Cache,
	seq:    u64,
	seed:   u64,
	ep:     net.Endpoint,
	ready:  int,
	err:    loop.Error,
	ws_err: wsx.Error,
}

@(private)
fail :: proc(msg: string) {
	fmt.eprintln(msg)
	os.exit(1)
}

// send_text answers with a plain text body and the shared content type.
@(private)
send_text :: proc(resp: server.Response_Handle, status: int, body: string) -> bool {
	return server.response_send(resp, status, transmute([]u8)body, TEXT_CT)
}

// send_json marshals v with njson and sends it as one JSON answer.
@(private)
send_json :: proc(w: ^Worker, resp: server.Response_Handle, status: int, v: any) -> bool {
	buf: [dynamic]u8
	defer delete(buf)
	mopts := njson.MARSHAL_DEFAULT
	mopts.cache = &w.cache
	if err := njson.marshal_to_buffer(&buf, v, mopts); err != .None {
		return send_text(resp, 500, "invalid json")
	}
	return server.response_send(resp, status, buf[:], JSON_CT)
}

// send_invalid answers a rejected POST /json body like the Go server.
@(private)
send_invalid :: proc(resp: server.Response_Handle) {
	if !send_text(resp, 400, "invalid json") {
		return
	}
}

// splitmix64_next advances a splitmix64 state; the mix is bijective, so
// consecutive sequence values stay unique.
@(private)
splitmix64_next :: proc(state: ^u64) -> u64 {
	s := state^ + 0x9e3779b97f4a7c15
	state^ = s
	z := s
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

// request_id renders 32 lower-case hex digits from the worker sequence.
@(private)
request_id :: proc(w: ^Worker, out: []u8) -> string {
	state := w.seed + sync.atomic_add(&w.seq, 1) * 0x9e3779b97f4a7c15
	hexd := "0123456789abcdef"
	for i in 0 ..< 2 {
		v := splitmix64_next(&state)
		for j := 0; j < 16; j += 1 {
			out[i * 16 + j] = hexd[int((v >> (60 - 4 * u64(j))) & 0xf)]
		}
	}
	return string(out[:32])
}

// ws_echo answers every text or binary message with itself.
@(private)
ws_echo :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = ud
	switch kind {
	case .Text:
		_, _ = wsx.send_text(c, transmute(string)data)
	case .Binary:
		_, _ = wsx.send_binary(c, data)
	}
}

// free_json_state releases one /json accumulation and clears the request slot.
@(private)
free_json_state :: proc(req: ^server.Request, st: ^Json_State) {
	delete(st.buf)
	free(st)
	req.user_data = nil
}

// finish_json validates the accumulated body and answers it back.
@(private)
finish_json :: proc(st: ^Json_State, req: ^server.Request) {
	// age starts at the -1 sentinel: a missing age stays invalid, a present
	// one overwrites it. A missing name leaves the empty string, also invalid.
	body := Json_Body{age = -1}
	uopts := njson.UNMARSHAL_DEFAULT
	uopts.cache = &st.w.cache
	uerr := njson.unmarshal(st.buf[:], &body, uopts)
	valid := uerr.kind == .None && len(body.name) >= 1 && len(body.name) <= 64 && body.age >= 0 && body.age <= 120
	if valid {
		_ = send_json(st.w, req.resp, 200, body)
	} else {
		send_invalid(req.resp)
	}
	if len(body.name) > 0 {
		delete(body.name)
	}
}

// on_request routes by method and path; /json only starts its body state here.
@(private)
on_request :: proc(srv: ^server.Server, req: ^server.Request) {
	w := cast(^Worker)req.user_data
	req.user_data = nil
	if req.path == "/ws" {
		on_ws(w, srv, req)
		return
	}
	if req.method == "GET" && (req.path == "/" || req.path == "/static") {
		_ = send_text(req.resp, 200, ROOT_BODY)
		return
	}
	if req.method == "GET" && strings.has_prefix(req.path, "/user/") {
		id := req.path[len("/user/"):]
		if len(id) == 0 || strings.contains(id, "/") {
			_ = send_text(req.resp, 404, "not found")
			return
		}
		_ = send_json(w, req.resp, 200, User_View{id = id, name = "user"})
		return
	}
	if req.method == "POST" && req.path == "/json" {
		st := new(Json_State)
		st.w = w
		req.user_data = cast(rawptr)st
		return
	}
	if req.method == "GET" && req.path == "/file" {
		_ = server.response_send(req.resp, 200, file_body, FILE_CT)
		return
	}
	if req.method == "GET" && req.path == "/mw" {
		on_mw(w, req)
		return
	}
	_ = send_text(req.resp, 404, "not found")
}

// on_mw answers the root body behind request id, CORS and timing headers.
@(private)
on_mw :: proc(w: ^Worker, req: ^server.Request) {
	start := time.tick_now()
	resp := req.resp
	if !server.response_status(resp, 200) {
		return
	}
	if !server.response_header(resp, "Content-Type", TEXT_CT) {
		return
	}
	id_buf: [32]u8
	if !server.response_header(resp, "X-Request-Id", request_id(w, id_buf[:])) {
		return
	}
	if !server.response_header(resp, "Access-Control-Allow-Origin", "*") {
		return
	}
	us_buf: [24]u8
	us := int(time.duration_microseconds(time.tick_since(start)))
	us_text := fmt.bprintf(us_buf[:], "%d", us)
	if !server.response_header(resp, "X-Response-Time-Us", us_text) {
		return
	}
	ms_buf: [32]u8
	ms_text := fmt.bprintf(ms_buf[:], "total;dur=%.3f", f64(us) / 1000)
	if !server.response_header(resp, "Server-Timing", ms_text) {
		return
	}
	_ = server.response_end_with_body(resp, transmute([]u8)string(ROOT_BODY))
}

// on_ws adopts a valid upgrade or answers the upgrade errors as HTTP.
@(private)
on_ws :: proc(w: ^Worker, srv: ^server.Server, req: ^server.Request) {
	switch wsx.request_check(req.headers, req.method, req.minor_version) {
	case .Ok:
		sock, rest, ok := server.response_take_over(req.resp, wsx.upgrade_context(w.hub))
		if !ok {
			send_invalid_ws(req)
			return
		}
		_, aerr := wsx.adopt(w.hub, sock, req.headers, rest, wsx.Adopt_Options{
			handlers = wsx.Handlers{on_message = ws_echo},
		})
		if aerr == .Invalid {
			// Refused before anything was sent; the HTTP server already
			// forgot the socket, so close it instead of answering.
			loop.close(server.server_loop(srv), sock)
		}
	case .Wrong_Version:
		if !server.response_header(req.resp, "Sec-WebSocket-Version", "13") {
			return
		}
		_ = send_text(req.resp, 426, "upgrade required")
	case .Bad, .Not_Upgrade:
		send_invalid_ws(req)
	}
}

// send_invalid_ws answers a bad WebSocket upgrade request as HTTP.
@(private)
send_invalid_ws :: proc(req: ^server.Request) {
	_ = send_text(req.resp, 400, "bad websocket request")
}

// on_body accumulates /json bodies and finishes them on the last piece.
@(private)
on_body :: proc(srv: ^server.Server, req: ^server.Request, data: []u8, last: bool) {
	_ = srv
	if req.user_data == nil {
		return
	}
	st := cast(^Json_State)req.user_data
	if len(data) > 0 {
		if _, aerr := append(&st.buf, ..data); aerr != nil || len(st.buf) > JSON_MAX_BODY {
			send_invalid(req.resp)
			free_json_state(req, st)
			return
		}
	}
	if last {
		finish_json(st, req)
		free_json_state(req, st)
	}
}

// on_aborted drops the /json state of a request the engine ended early.
@(private)
on_aborted :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	if req.user_data != nil {
		free_json_state(req, cast(^Json_State)req.user_data)
	}
}

// worker_main initializes one HTTP server and WebSocket hub, then runs it.
@(private)
worker_main :: proc(data: rawptr) {
	w := cast(^Worker)data
	options := server.Server_Options{
		reuse_port = true,
		handler = server.Handler{
			user_data  = cast(rawptr)w,
			on_request = on_request,
			on_body    = on_body,
			on_aborted = on_aborted,
		},
	}
	w.err = server.server_init(&w.srv, options)
	if w.err == .None {
		w.hub, w.ws_err = wsx.server_init(server.server_loop(&w.srv), wsx.Server_Options{
			handlers = wsx.Handlers{on_message = ws_echo},
		})
		if w.ws_err != .None {
			w.err = .Invalid
		}
	}
	njson.schema_cache_init(&w.cache)
	if w.err == .None {
		w.err = server.server_listen(&w.srv, w.ep, true)
	}
	// Seq_cst ready publish: w.err and the initialized server are visible
	// to main after it observes ready == 1.
	sync.atomic_store(&w.ready, 1)
	if w.err == .None {
		w.err = server.server_run(&w.srv)
	}
	if w.hub != nil {
		wsx.server_destroy(w.hub)
	}
	njson.schema_cache_destroy(&w.cache)
	server.server_destroy(&w.srv)
}

// parse_args reads --port and --loops; loops 0 means every core.
@(private)
parse_args :: proc() -> (port: int, loops: int) {
	port = 8080
	loops = 1
	for i := 1; i < len(os.args); i += 1 {
		switch os.args[i] {
		case "--port", "--loops":
			if i + 1 >= len(os.args) {
				fmt.eprintln("usage: odin_http --port <n> --loops <n|0=all>")
				os.exit(2)
			}
			value, ok := strconv.parse_int(os.args[i + 1], 10)
			if !ok {
				fmt.eprintln("bad integer:", os.args[i + 1])
				os.exit(2)
			}
			if os.args[i] == "--port" {
				port = value
			} else {
				loops = value
			}
			i += 1
		case:
			fmt.eprintln("usage: odin_http --port <n> --loops <n|0=all>")
			os.exit(2)
		}
	}
	if loops == 0 {
		loops = os.get_processor_core_count()
		if loops < 1 {
			loops = 1
		}
	}
	if port < 1 || port > 65535 || loops < 1 {
		fmt.eprintln("usage: odin_http --port <n> --loops <n|0=all>")
		os.exit(2)
	}
	return port, loops
}

main :: proc() {
	port, loops := parse_args()
	file_body = make([]u8, FILE_BYTES)
	defer delete(file_body)
	for i in 0 ..< len(file_body) {
		file_body[i] = u8('a' + i % 26)
	}
	workers := make([]Worker, loops)
	defer delete(workers)
	threads := make([]^thread.Thread, loops)
	defer delete(threads)
	seed := u64(transmute(i64)time.tick_now())
	for i in 0 ..< loops {
		workers[i].ep = net.Endpoint{address = net.IP4_Loopback, port = port}
		workers[i].seed = seed + u64(i)
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], worker_main)
	}
	for i in 0 ..< loops {
		for sync.atomic_load(&workers[i].ready) == 0 {
			time.sleep(time.Millisecond)
		}
		if workers[i].err != .None {
			fail("odin-http: worker failed to listen")
		}
	}
	for t in threads {
		thread.join(t)
	}
}
