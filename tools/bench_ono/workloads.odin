package main

import "core:fmt"
import "core:mem"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:ono"
import nloop "onaz:net/loop"
import server "onaz:net/http/server"

CLIENT_THREADS :: 4
PIPELINE_DEPTH :: 64
BENCH_DURATION :: 1500 * time.Millisecond
RAW_MAX_LOOPS :: 4
ROUTER_MATCHES :: 1_000_000

HEALTH_BODY :: "ok\n"
USER_BODY :: "{\"id\":\"42\"}"
POST_BODY :: "ada"
TEXT_CONTENT_TYPE :: "text/plain; charset=utf-8"
JSON_CONTENT_TYPE :: "application/json"

HEALTH_REQUEST :: "GET /health HTTP/1.1\r\nHost: bench\r\n\r\n"
USER_REQUEST :: "GET /users/42 HTTP/1.1\r\nHost: bench\r\n\r\n"
POST_JSON_BODY :: "{\"name\":\"ada\",\"age\":36}"
POST_REQUEST :: "POST /users HTTP/1.1\r\nHost: bench\r\nContent-Type: application/json\r\nContent-Length: 23\r\n\r\n{\"name\":\"ada\",\"age\":36}"

Bench_State :: struct {
	tag: int,
}

User_View :: struct {
	id: string,
}

User_Bind :: struct {
	name: string,
	age:  int,
}

raw_health :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	_ = server.response_send(req.resp, 200, transmute([]u8)string(HEALTH_BODY), TEXT_CONTENT_TYPE)
}

raw_user :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	prefix :: "/users/"
	path := req.path
	if len(path) <= len(prefix) || path[:len(prefix)] != prefix {
		_ = server.response_send(req.resp, 400, transmute([]u8)string("bad"), TEXT_CONTENT_TYPE)
		return
	}
	id := path[len(prefix):]
	if len(id) == 0 {
		_ = server.response_send(req.resp, 400, transmute([]u8)string("bad"), TEXT_CONTENT_TYPE)
		return
	}
	_ = server.response_send(req.resp, 200, transmute([]u8)string(USER_BODY), JSON_CONTENT_TYPE)
}

raw_post_head :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	_ = req
}

raw_post_body :: proc(srv: ^server.Server, req: ^server.Request, data: []u8, last: bool) {
	_ = srv
	_ = data
	if !last {
		return
	}
	_ = server.response_send(req.resp, 200, transmute([]u8)string(POST_BODY), TEXT_CONTENT_TYPE)
}

ono_health :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	return ono.text(200, HEALTH_BODY)
}

ono_user_raw :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	_ = id
	return ono.json_raw(200, USER_BODY)
}

ono_user_json :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.json(c, 200, User_View{id = id})
}

ono_bind_user :: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res {
	v := ono.bind_json(c, User_Bind) or_return
	return ono.text(200, v.name)
}

Raw_Shared :: struct {
	port:       int,
	port_ready: int,
	start:      int,
}

Raw_Worker :: struct {
	srv:    server.Server,
	opts:   server.Server_Options,
	index:  int,
	shared: ^Raw_Shared,
	ready:  int,
	err:    nloop.Error,
}

Raw_Cluster :: struct {
	shared:  Raw_Shared,
	workers: [RAW_MAX_LOOPS]Raw_Worker,
	threads: [RAW_MAX_LOOPS]^thread.Thread,
	count:   int,
	port:    int,
}

raw_worker_run :: proc(data: rawptr) {
	w := cast(^Raw_Worker)data
	shared := w.shared
	w.err = server.server_init(&w.srv, w.opts, context.allocator)
	if w.err == .None {
		bind_port := 0
		if w.index > 0 {
			for sync.atomic_load(&shared.port_ready) == 0 {
				time.sleep(100 * time.Microsecond)
			}
			bind_port = shared.port
			if bind_port <= 0 {
				w.err = .Invalid
			}
		}
		if w.err == .None {
			ep := net.Endpoint{address = net.IP4_Loopback, port = bind_port}
			w.err = server.server_listen(&w.srv, ep, w.opts.reuse_port)
		}
		if w.err == .None {
			port, perr := server.server_local_port(&w.srv)
			if perr != .None {
				w.err = perr
			} else if w.index == 0 {
				shared.port = port
				// Seq_cst release: shared.port is visible once port_ready == 1.
				sync.atomic_store(&shared.port_ready, 1)
			} else if port != shared.port {
				w.err = .Invalid
			}
		}
	}
	if w.index == 0 && w.err != .None {
		shared.port = -1
		sync.atomic_store(&shared.port_ready, 1)
	}
	// Seq_cst release: w.err and server state are visible once ready == 1.
	sync.atomic_store(&w.ready, 1)
	for sync.atomic_load(&shared.start) == 0 {
		time.sleep(100 * time.Microsecond)
	}
	if sync.atomic_load(&shared.start) == 1 && w.err == .None {
		w.err = server.server_run(&w.srv)
	}
	server.server_destroy(&w.srv)
}

@(private)
raw_join_threads :: proc(c: ^Raw_Cluster) {
	for i in 0 ..< c.count {
		if c.threads[i] != nil {
			thread.join(c.threads[i])
			thread.destroy(c.threads[i])
			c.threads[i] = nil
		}
	}
}

@(private)
raw_release_failed_start :: proc(c: ^Raw_Cluster) {
	c.shared.port = -1
	sync.atomic_store(&c.shared.port_ready, 1)
	sync.atomic_store(&c.shared.start, -1)
	raw_join_threads(c)
}

@(require_results)
start_raw_cluster :: proc(c: ^Raw_Cluster, opts: server.Server_Options, loops: int) -> bool {
	c^ = Raw_Cluster{}
	if loops < 1 || loops > RAW_MAX_LOOPS {
		return false
	}
	c.count = loops
	server_opts := opts
	server_opts.reuse_port = loops > 1
	for i in 0 ..< loops {
		c.workers[i].opts = server_opts
		c.workers[i].index = i
		c.workers[i].shared = &c.shared
		th := thread.create_and_start_with_data(cast(rawptr)&c.workers[i], raw_worker_run)
		if th == nil {
			fmt.eprintln("raw server thread failed")
			raw_release_failed_start(c)
			return false
		}
		c.threads[i] = th
	}
	wait_start := time.tick_now()
	for i in 0 ..< loops {
		for sync.atomic_load(&c.workers[i].ready) == 0 {
			if time.tick_diff(wait_start, time.tick_now()) > 5 * time.Second {
				fmt.eprintln("raw server did not start")
				raw_release_failed_start(c)
				return false
			}
			time.sleep(time.Millisecond)
		}
	}
	setup_ok := true
	for i in 0 ..< loops {
		if c.workers[i].err != .None {
			fmt.eprintln("raw server", i, "failed:", c.workers[i].err)
			setup_ok = false
		}
	}
	if !setup_ok || c.shared.port <= 0 {
		raw_release_failed_start(c)
		return false
	}
	c.port = c.shared.port
	// Seq_cst release: every worker observed listen success before start == 1.
	sync.atomic_store(&c.shared.start, 1)
	return true
}

@(require_results)
stop_raw_cluster :: proc(c: ^Raw_Cluster) -> bool {
	ok := true
	for i in 0 ..< c.count {
		if err := server.server_stop(&c.workers[i].srv); err != .None {
			fmt.eprintln("raw server", i, "stop failed:", err)
			ok = false
		}
	}
	raw_join_threads(c)
	for i in 0 ..< c.count {
		if c.workers[i].err != .None {
			fmt.eprintln("raw server", i, "run failed:", c.workers[i].err)
			ok = false
		}
	}
	return ok
}

@(require_results)
measure_raw_scenario :: proc(
	name, method, pattern: string,
	handler: server.Handler,
	request, expected_body: string,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	router: server.Router
	server.router_init(&router)
	defer server.router_destroy(&router)
	if !server.router_add(&router, method, pattern, handler) {
		fmt.eprintln("raw router setup failed:", name)
		return row, false
	}
	cluster: Raw_Cluster
	opts := server.Server_Options{capacity = 4096, router = &router}
	if !start_raw_cluster(&cluster, opts, loops) {
		return row, false
	}
	row, ok = measure_load(name, cluster.port, request, expected_body, loops, base_rate, has_base)
	if !stop_raw_cluster(&cluster) {
		ok = false
	}
	time.sleep(50 * time.Millisecond)
	return row, ok
}

@(require_results)
measure_ono_app :: proc(
	name: string,
	app: ^ono.App(Bench_State),
	request, expected_body: string,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	rs, err := ono.start(app, "127.0.0.1", 0, loops)
	if err != .None {
		fmt.eprintln("ono start failed:", name, err)
		return row, false
	}
	row, ok = measure_load(name, rs.port, request, expected_body, loops, base_rate, has_base)
	ono.stop(&rs)
	time.sleep(50 * time.Millisecond)
	return row, ok
}

@(require_results)
measure_ono_health :: proc(
	name: string,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	app := ono.app_init(Bench_State, Bench_State{tag = 1})
	defer ono.app_destroy(&app)
	ono.get(&app, "/health", ono_health)
	return measure_ono_app(name, &app, HEALTH_REQUEST, HEALTH_BODY, loops, base_rate, has_base)
}

@(require_results)
measure_ono_user :: proc(
	name: string,
	handler: proc(c: ^ono.Ctx(Bench_State)) -> ono.Res,
	with_middleware: bool,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	app := ono.app_init(Bench_State, Bench_State{tag = 1})
	defer ono.app_destroy(&app)
	if with_middleware {
		ono.use(&app, ono.cors, ono.timing)
	}
	ono.get(&app, "/users/:id", handler)
	return measure_ono_app(name, &app, USER_REQUEST, USER_BODY, loops, base_rate, has_base)
}

@(require_results)
measure_ono_post :: proc(
	name: string,
	loops: int,
	base_rate: f64,
	has_base: bool,
) -> (row: Row, ok: bool) {
	app := ono.app_init(Bench_State, Bench_State{tag = 1})
	defer ono.app_destroy(&app)
	ono.post(&app, "/users", ono_bind_user)
	return measure_ono_app(name, &app, POST_REQUEST, POST_BODY, loops, base_rate, has_base)
}

@(require_results)
append_pair_row :: proc(rows: ^[dynamic]Row, row: Row, measured: bool) -> f64 {
	if !measured {
		return 0
	}
	append(rows, row)
	return row.req_s
}

@(require_results)
run_health_pair :: proc(rows: ^[dynamic]Row) -> bool {
	raw_row, raw_ok := measure_raw_scenario(
		"GET /health raw", "GET", "/health",
		server.Handler{on_request = raw_health},
		HEALTH_REQUEST, HEALTH_BODY, 1, 0, false,
	)
	base := append_pair_row(rows, raw_row, raw_ok)
	ono_row, ono_ok := measure_ono_health("GET /health ono", 1, base, raw_ok)
	_ = append_pair_row(rows, ono_row, ono_ok)
	return raw_ok && ono_ok
}

@(require_results)
run_user_workloads :: proc(rows: ^[dynamic]Row) -> bool {
	raw_row, raw_ok := measure_raw_scenario(
		"GET /users/:id json_raw raw", "GET", "/users/*",
		server.Handler{on_request = raw_user},
		USER_REQUEST, USER_BODY, 1, 0, false,
	)
	base := append_pair_row(rows, raw_row, raw_ok)
	ok := raw_ok
	raw_json_row, raw_json_ok := measure_ono_user(
		"GET /users/:id json_raw ono", ono_user_raw, false, 1, base, raw_ok,
	)
	_ = append_pair_row(rows, raw_json_row, raw_json_ok)
	ok = ok && raw_json_ok
	json_row, json_ok := measure_ono_user(
		"GET /users/:id ono.json ono", ono_user_json, false, 1, base, raw_ok,
	)
	_ = append_pair_row(rows, json_row, json_ok)
	ok = ok && json_ok
	mw_row, mw_ok := measure_ono_user(
		"GET /users/:id cors+timing ono", ono_user_raw, true, 1, base, raw_ok,
	)
	_ = append_pair_row(rows, mw_row, mw_ok)
	ok = ok && mw_ok
	return ok
}

@(require_results)
run_post_pair :: proc(rows: ^[dynamic]Row) -> bool {
	post_handler := server.Handler{
		on_request = raw_post_head,
		on_body = raw_post_body,
	}
	raw_row, raw_ok := measure_raw_scenario(
		"POST /users bind_json raw", "POST", "/users",
		post_handler, POST_REQUEST, POST_BODY, 1, 0, false,
	)
	base := append_pair_row(rows, raw_row, raw_ok)
	ono_row, ono_ok := measure_ono_post("POST /users bind_json ono", 1, base, raw_ok)
	_ = append_pair_row(rows, ono_row, ono_ok)
	return raw_ok && ono_ok
}

@(require_results)
run_scaling_workloads :: proc(rows: ^[dynamic]Row) -> bool {
	loop_values := [2]int{1, 4}
	loop_count := 2
	when ODIN_OS != .Linux {
		loop_count = 1
	}
	ok := true
	raw_rates: [5]f64
	for li in 0 ..< loop_count {
		loops := loop_values[li]
		raw_row, raw_ok := measure_raw_scenario(
			"SO_REUSEPORT /health raw", "GET", "/health",
			server.Handler{on_request = raw_health},
			HEALTH_REQUEST, HEALTH_BODY, loops, 0, false,
		)
		if raw_ok {
			raw_rates[loops] = append_pair_row(rows, raw_row, true)
		} else {
			ok = false
		}
	}
	for li in 0 ..< loop_count {
		loops := loop_values[li]
		base := raw_rates[loops]
		ono_row, ono_ok := measure_ono_health("SO_REUSEPORT /health ono", loops, base, base > 0)
		if ono_ok {
			_ = append_pair_row(rows, ono_row, true)
		} else {
			ok = false
		}
	}
	return ok
}

@(require_results)
run_http_benchmarks :: proc(rows: ^[dynamic]Row) -> bool {
	ok := true
	if !run_health_pair(rows) {
		ok = false
	}
	if !run_user_workloads(rows) {
		ok = false
	}
	if !run_post_pair(rows) {
		ok = false
	}
	if !run_scaling_workloads(rows) {
		ok = false
	}
	return ok
}

Route_Spec :: struct {
	method:  ono.Router_Method,
	pattern: string,
}

@(private)
build_micro_router :: proc(r: ^ono.Router) -> bool {
	ono.router_init(r)
	specs := [20]Route_Spec{
		{method = .Get, pattern = "/health"},
		{method = .Get, pattern = "/status"},
		{method = .Get, pattern = "/metrics"},
		{method = .Get, pattern = "/version"},
		{method = .Get, pattern = "/about"},
		{method = .Get, pattern = "/docs"},
		{method = .Post, pattern = "/login"},
		{method = .Post, pattern = "/logout"},
		{method = .Get, pattern = "/users/me"},
		{method = .Get, pattern = "/api/v1/status"},
		{method = .Get, pattern = "/users/:id"},
		{method = .Get, pattern = "/users/:id/posts"},
		{method = .Get, pattern = "/items/:id"},
		{method = .Get, pattern = "/orgs/:org/members"},
		{method = .Get, pattern = "/orders/:id/items"},
		{method = .Get, pattern = "/teams/:team/projects/:project"},
		{method = .Delete, pattern = "/files/:name/meta"},
		{method = .Get, pattern = "/files/*"},
		{method = .Get, pattern = "/assets/*"},
		{method = .Get, pattern = "/static/*"},
	}
	for spec in specs {
		if _, added := ono.router_add(r, spec.method, spec.pattern); !added {
			return false
		}
	}
	ono.router_compile(r)
	return true
}

@(require_results)
run_router_micro :: proc() -> bool {
	r: ono.Router
	defer ono.router_destroy(&r)
	if !build_micro_router(&r) {
		fmt.eprintln("router micro setup failed")
		return false
	}
	paths := [3]string{"/api/v1/status", "/users/42", "/files/a/b/c"}
	params: [ono.MAX_PARAMS]ono.Param
	allow: [128]u8

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	mem.tracking_allocator_reset(&tracking)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&tracking)

	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	match_ok := true
	for i in 0 ..< ROUTER_MATCHES {
		path := paths[i % len(paths)]
		res := ono.router_match(&r, "GET", path, &params, allow[:])
		if res.status != .Found {
			match_ok = false
			break
		}
	}
	wall_s := time.duration_seconds(time.tick_diff(wall0, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu0

	context.allocator = old
	allocations := tracking.total_allocation_count
	zero_alloc := allocations == 0 && len(tracking.allocation_map) == 0 && len(tracking.bad_free_array) == 0
	elapsed := wall_s
	if cpu_s > 0 {
		elapsed = cpu_s
	}
	ns_match := elapsed * 1.0e9 / f64(ROUTER_MATCHES)
	if !match_ok || !zero_alloc {
		fmt.eprintln("router micro failed: matches_ok =", match_ok, "allocations =", allocations)
		return false
	}
	fmt.printfln("router_match: %d matches on 20 routes (static, :param, *wildcard) = %.3f ns/match, allocations=%d",
		ROUTER_MATCHES, ns_match, allocations)
	return true
}
