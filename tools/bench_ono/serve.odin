package main

import "onaz:ono/middleware/session"

import "onaz:ono/middleware"

// The server side of the tool: `bench_ono --serve <case>` runs one application in
// its own process. It reports its port, answers each `s` on stdin with its CPU
// time and peak memory, and exits when stdin closes, so it cannot outlive the tool.

import "core:fmt"
import "core:os"
import "core:strconv"
import "onaz:ono"
import jwt "onaz:crypto/jwt"
import server "onaz:net/http/server"
import tmpl "onaz:text/html_template"
import valo "onaz:valo"

Render_Item :: struct {
	name: string,
	qty:  int,
}

Render_Page :: struct {
	title: string,
	items: []Render_Item,
}

Bench_State :: struct {
	ready:       [SLOTS]string,
	large:       [SLOTS]string,
	render_view: ^tmpl.View(Render_Page),
}

@(private)
render_rows: [RENDER_ITEMS]Render_Item

@(private)
render_bench_set: tmpl.Set

@(private)
render_bench_view: tmpl.View(Render_Page)
Mounted_State :: struct {
	ready: [SLOTS]string,
}

User_View :: struct {
	id: string,
}

User_Bind :: struct {
	name: string,
	age:  int,
}

// slot_of maps a request id to its slot.
@(private)
slot_of :: proc(id: string) -> (int, bool) {
	value, ok := strconv.parse_int(id, 10)
	slot := value - FIRST_ID
	return slot, ok && slot >= 0 && slot < SLOTS
}

ono_health :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	return ono.text(200, HEALTH_BODY)
}

ono_user_ready :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	slot, ok := slot_of(id)
	ono.guard(ok, 404, "unknown id") or_return
	return ono.json_raw(200, c.app.ready[slot])
}

// ono_late_ready defers its answer and posts the late_run callback on the same loop.
ono_late_ready :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		return ono.err(503, "busy")
	}
	if !ono.late_run(late, proc(c: ^ono.Ctx(Bench_State), data: rawptr) -> ono.Res {
		_ = data
		id := ono.param(c, "id") or_return
		slot, known := slot_of(id)
		ono.guard(known, 404, "unknown id") or_return
		return ono.json_raw(200, c.app.ready[slot])
	}) {
		return ono.err(500, "late_run failed")
	}
	return ono.later()
}

ono_mounted_ready :: proc(c: ^ono.Ctx(Mounted_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	slot, ok := slot_of(id)
	ono.guard(ok, 404, "unknown id") or_return
	return ono.json_raw(200, c.app.ready[slot])
}

ono_session_ready :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	if !session.set(c, "bench", "value") {
		return ono.err(500, "session failed")
	}
	return ono_user_ready(c)
}

ono_user_large :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	slot, ok := slot_of(id)
	ono.guard(ok, 404, "unknown id") or_return
	return ono.json_raw(200, c.app.large[slot])
}

ono_user_json :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.json(c, 200, User_View{id = id})
}

// prepare_render_bench prepares the 3 KiB page template and its rows once before start.
prepare_render_bench :: proc() -> bool {
	tmpl.set_init(&render_bench_set)
	for i in 0 ..< len(render_rows) {
		render_rows[i] = Render_Item{name = "benchmark-item", qty = 12}
	}
	_, _ = tmpl.set_add(
		&render_bench_set,
		"page",
		`<!doctype html><html><head><title>{{ title }}</title></head><body><h1>{{ title }}</h1><ul>{{#each items as item}}<li>{{ item.name }} x {{ item.qty }}</li>{{/each}}</ul></body></html>`,
	)
	view, err, ok := tmpl.view_make(&render_bench_set, "page", Render_Page)
	if !ok {
		fmt.eprintln("render view setup failed:", err.kind)
		return false
	}
	render_bench_view = view
	return true
}

// ono_render_page renders the 3 KiB page into the request arena.
ono_render_page :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	page := Render_Page{title = "Items", items = render_rows[:]}
	return ono.render(c, c.app.render_view, &page)
}

ono_bind_user :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	v := ono.bind_json(c, User_Bind) or_return
	return ono.text(200, v.name)
}

User_Valid_Bind :: struct {
	name: string,
	age:  i32,
}

// ono_valid_json_user checks the body with onaz:valo through valid_json.
ono_valid_json_user :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	v: User_Valid_Bind
	fields := [2]valo.Field{
		valo.field("name", &v.name, .Required, valo.min(3), valo.max(64)),
		valo.field("age", &v.age, .Required, valo.min(0), valo.max(120)),
	}
	ono.valid_json(c, fields[:]) or_return
	return ono.text(200, v.name)
}

// pass_through is an empty plain middleware.
pass_through :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	return ono.next(c)
}

// discard_log is the access log output in the mw-access-log case: measuring, not printing.
discard_log :: proc(lines: []u8) {
	_ = lines
}

// bench_ws_message echoes one WebSocket message of the ws-echo case.
bench_ws_message :: proc(ws: ^ono.Ws(Bench_State), kind: ono.Ws_Kind, data: []u8) {
	switch kind {
	case .Text:
		_ = ono.ws_send(ws, string(data))
	case .Binary:
		_ = ono.ws_send_binary(ws, data)
	}
}

// STATIC_HEADER_LINES are the six fixed headers of the static-headers case.
STATIC_HEADER_LINES :: [6][2]string{
	{"X-Content-Type-Options", "nosniff"},
	{"X-Frame-Options", "DENY"},
	{"Referrer-Policy", "no-referrer"},
	{"X-DNS-Prefetch-Control", "off"},
	{"Cross-Origin-Opener-Policy", "same-origin"},
	{"X-Download-Options", "noopen"},
}

// static_headers holds the six headers, prepared once before the server starts.
static_headers: [6]ono.Static_Header

// send_static_headers sets the six prepared headers.
send_static_headers :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	for h in static_headers {
		_ = ono.header_static(c, h)
	}
	return ono.next(c)
}

// prepare_static_headers builds the six headers; it returns false if one is refused.
prepare_static_headers :: proc() -> bool {
	lines := STATIC_HEADER_LINES
	for line, i in lines {
		ok: bool
		if static_headers[i], ok = ono.static_header(line[0], line[1], context.allocator); !ok {
			return false
		}
	}
	return true
}

raw_health :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	// A failed send reaches the client as a missing answer, which fails the run.
	_ = server.response_send(req.resp, 200, transmute([]u8)string(HEALTH_BODY), TEXT_CONTENT_TYPE)
}

raw_user :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	state := cast(^Bench_State)req.user_data
	prefix :: "/users/"
	path := req.path
	if len(path) > len(prefix) && path[:len(prefix)] == prefix {
		if slot, ok := slot_of(path[len(prefix):]); ok {
			_ = server.response_send(req.resp, 200, transmute([]u8)state.ready[slot], JSON_CONTENT_TYPE)
			return
		}
	}
	_ = server.response_send(req.resp, 404, transmute([]u8)string("bad"), TEXT_CONTENT_TYPE)
}

// control_loop answers stat requests until the tool closes stdin, then exits the process.
@(private)
control_loop :: proc(port: int) -> ! {
	fmt.printfln("ready %d", port)
	buf: [16]u8
	for {
		n, err := os.read(os.stdin, buf[:])
		if n <= 0 || err != nil {
			os.exit(0)
		}
		for b in buf[:n] {
			if b == 's' {
				cpu_ns, peak_kib := process_stats()
				fmt.printfln("%d %d", cpu_ns, peak_kib)
			}
		}
	}
}

@(private)
serve_raw :: proc(c: Case, state: ^Bench_State) -> bool {
	router: server.Router
	server.router_init(&router)
	handler := server.Handler{on_request = raw_health, user_data = state}
	pattern := "/health"
	if c.kind == .Raw_Param_Ready {
		handler.on_request = raw_user
		pattern = "/users/*"
	}
	if !server.router_add(&router, "GET", pattern, handler) {
		fmt.eprintln("raw router setup failed:", c.name)
		return false
	}
	cluster: Raw_Cluster
	opts := server.Server_Options{capacity = 4096, router = &router}
	if !start_raw_cluster(&cluster, opts, c.loops) {
		return false
	}
	control_loop(cluster.port)
}

@(private)
serve_ono :: proc(c: Case, state: ^Bench_State) -> bool {
	if c.kind == .Render_3kb {
		if !prepare_render_bench() {
			return false
		}
		state.render_view = &render_bench_view
	}
	language_supported := [2]string{"en", "pt-BR"}
	app := ono.app_init(Bench_State, state^)
	switch c.kind {
	case .Text:
		ono.get(&app, "/health", ono_health)
	case .Param_Ready:
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Late_Inline:
		ono.get(&app, "/users/:id", ono_late_ready)
	case .Blocking:
		ono.get_blocking(&app, "/users/:id", ono_user_ready)
	case .Mw_Timeout:
		ono.use(&app, middleware.Timeout{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Upload_10mb:
		if !ono.post_upload(&app, "/upload", ono.Upload(Bench_State){
			end = proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
				_ = c
				return ono.text(200, HEALTH_BODY)
			},
		}) {
			return false
		}
	case .Param_Mounted:
		inner := ono.app_init(Mounted_State, Mounted_State{ready = state.ready})
		ono.get(&inner, "/users/:id", ono_mounted_ready)
		if !ono.mount(&app, "/api", &inner) {
			fmt.eprintln("mounted case setup failed:", ono.app_error(&app))
			return false
		}
	case .Mw_Basic:
		ono.use(&app, middleware.Basic{users = []middleware.Basic_User{{"bench", "bench"}}})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Bearer:
		ono.use(&app, middleware.Bearer{tokens = []string{"bench"}})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Jwt:
		key := jwt.hmac_key_prepare(transmute([]u8)string("bench"))
		ono.use(&app, middleware.Jwt{key = jwt.Key(key), algorithm = .HS256})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Session:
		secret := transmute([]u8)string("0123456789abcdef0123456789abcdef")
		ono.use(&app, middleware.Session{secret = secret})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Session_Memory:
		secret := transmute([]u8)string("0123456789abcdef0123456789abcdef")
		ono.use(&app, middleware.Session{store = .Memory, secret = secret})
		ono.get(&app, "/users/:id", ono_session_ready)
	case .Json_Encode:
		ono.get(&app, "/users/:id", ono_user_json)
	case .Json_Decode:
		ono.post(&app, "/users", ono_bind_user)
	case .Json_Valid:
		ono.post(&app, "/users", ono_valid_json_user)
	case .Cors:
		ono.use(&app, middleware.cors)
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Csrf:
		ono.use(&app, middleware.Csrf{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Ip_Filter:
		ono.use(&app, middleware.Ip_Filter{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Rate:
		ono.use(&app, middleware.Rate{limit = 100000000, window_seconds = 60})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Body_Limit:
		ono.use(&app, middleware.Body_Limit{max_bytes = 1024})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Timing:
		ono.use(&app, middleware.timing)
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Cors_Timing:
		ono.use(&app, middleware.cors, middleware.timing)
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Ready_Large:
		ono.get(&app, "/users/:id", ono_user_large)
	case .Zstd:
		ono.use(&app, middleware.zstd)
		ono.get(&app, "/users/:id", ono_user_large)
	case .Static_Headers:
		if !prepare_static_headers() {
			fmt.eprintln("static header setup failed")
			return false
		}
		ono.use(&app, send_static_headers)
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Three_Mw:
		ono.use(&app, pass_through, pass_through, pass_through)
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Render_3kb:
		ono.get(&app, "/page", ono_render_page)
	case .Mw_Language:
		ono.use(&app, middleware.Language{supported = language_supported[:]})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Request_Id:
		ono.use(&app, middleware.Request_Id{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Access_Log:
		ono.use(&app, middleware.Access_Log{output = discard_log})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Metrics:
		ono.use(&app, middleware.Metrics{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Etag:
		ono.use(&app, middleware.Etag{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Secure_Headers:
		ono.use(&app, middleware.Secure_Headers{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Compress:
		ono.use(&app, middleware.Compress{})
		ono.get(&app, "/users/:id", ono_user_large)
	case .Mw_Cache:
		ono.use(&app, middleware.Cache{})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Mw_Idempotency:
		ono.use(&app, middleware.Idempotency{methods = []string{"GET"}})
		ono.get(&app, "/users/:id", ono_user_ready)
	case .Ws_Echo:
		ono.ws(&app, "/ws", ono.Ws_Handlers(Bench_State){message = bench_ws_message})
	case .Proxy:
		target_app := new(ono.App(Bench_State))
		if target_app == nil {
			fmt.eprintln("proxy target allocation failed")
			return false
		}
		target_app^ = ono.app_init(Bench_State, state^)
		ono.get(target_app, "/users/:id", ono_user_ready)
		target_rs, terr := ono.start(target_app, "127.0.0.1", 0, 1)
		if terr != .None {
			fmt.eprintln("proxy target start failed:", terr)
			return false
		}
		url_buf: [64]u8
		target_url := fmt.bprintf(url_buf[:], "http://127.0.0.1:%d", target_rs.port)
		ono.all(&app, "/users/*", middleware.Proxy{
			targets = []string{target_url},
			max_idle = 64,
			max_connections = 256,
		})
	case .Raw_Text, .Raw_Param_Ready:
		return false
	}
	running, err := ono.start(&app, "127.0.0.1", 0, c.loops)
	if err != .None {
		fmt.eprintln("ono start failed:", c.name, err)
		return false
	}
	control_loop(running.port)
}

// serve runs the named case as a server process; it returns only when setup fails.
serve :: proc(name: string) -> bool {
	for c in CHANNEL_CASES {
		if name == c.name {
			return serve_channel()
		}
	}
	c, found := find_case(name)
	if !found {
		fmt.eprintln("unknown case:", name)
		return false
	}
	state := new(Bench_State)
	for i in 0 ..< SLOTS {
		state.ready[i] = ready_body(i)
		state.large[i] = large_body(i)
	}
	if c.kind == .Raw_Text || c.kind == .Raw_Param_Ready {
		return serve_raw(c, state)
	}
	return serve_ono(c, state)
}
