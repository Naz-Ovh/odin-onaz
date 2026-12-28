package ono

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import njson "onaz:encoding/njson"
import vmem "core:mem/virtual"

@(private = "file")
Jc_State :: struct {
	mu:   sync.Mutex,
	late: Late(Jc_State),
	has:  bool,
	ready: sync.Sema,
	done:  sync.Sema,
}

@(private = "file")
Jc_Inner :: struct {
	x: int `json:"x"`,
}

@(private = "file")
Jc_Shade :: enum u8 {
	None,
	Light,
	Dark,
}

@(private = "file")
Jc_Outer :: struct {
	name:   string            `json:"name"`,
	inner:  Jc_Inner          `json:"inner"`,
	nums:   []int             `json:"nums"`,
	labels: map[string]int    `json:"labels"`,
	shade:  Jc_Shade          `json:"shade"`,
	nick:   string            `json:"nick,omitempty"`,
	skip:   string            `json:"skip,omitempty"`,
}

@(private = "file")
Jc_Second :: struct {
	ok: bool,
	n:  int,
}

@(private = "file")
Jc_Bind_In :: struct {
	name: string,
	age:  int,
}

// jc_outer_value makes the fixed outer value used by the handlers and the expected bytes.
@(private = "file")
jc_outer_value :: proc(alloc: mem.Allocator) -> Jc_Outer {
	nums := make([]int, 3, alloc)
	nums[0], nums[1], nums[2] = 1, 2, 3
	labels := make(map[string]int, alloc)
	labels["a"] = 9
	return Jc_Outer{
		name = "odin",
		inner = Jc_Inner{x = 5},
		nums = nums,
		labels = labels,
		shade = Jc_Shade.Dark,
		nick = "o",
	}
}

// jc_expected marshals v without a cache. The caller deletes the result.
@(private = "file")
jc_expected :: proc(v: any) -> []u8 {
	data, merr := njson.marshal(v, njson.MARSHAL_DEFAULT, context.allocator)
	if merr != .None {
		return nil
	}
	return data
}

// jc_outer_expected marshals the fixed outer value without a cache. The caller deletes it.
@(private = "file")
jc_outer_expected :: proc() -> []u8 {
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		return nil
	}
	defer vmem.arena_destroy(&arena)
	return jc_expected(jc_outer_value(vmem.arena_allocator(&arena)))
}

@(private = "file")
jc_outer :: proc(c: ^Ctx(Jc_State)) -> Res {
	v := jc_outer_value(c.arena)
	return json(c, 200, v)
}

@(private = "file")
jc_inner_outer :: proc(c: ^Ctx(Inner_State)) -> Res {
	v := jc_outer_value(c.arena)
	return json(c, 200, v)
}

@(private = "file")
jc_second :: proc(c: ^Ctx(Jc_State)) -> Res {
	return json(c, 200, Jc_Second{ok = true, n = 3})
}

@(private = "file")
jc_bind :: proc(c: ^Ctx(Jc_State)) -> Res {
	v := bind_json(c, Jc_Outer) or_return
	ok := v.name == "odin" && v.inner.x == 5 && len(v.nums) == 3 && v.nums[1] == 2 &&
		v.labels["a"] == 9 && v.shade == Jc_Shade.Dark && v.nick == "" && v.skip == ""
	return json(c, 201, Jc_Second{ok = ok, n = len(v.nums)})
}

@(private = "file")
jc_blocking :: proc(c: ^Ctx(Jc_State)) -> Res {
	v := bind_json(c, Jc_Bind_In) or_return
	return json(c, 200, Jc_Second{ok = v.name == "odin", n = v.age})
}

@(private = "file")
jc_late_handler :: proc(c: ^Ctx(Jc_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	sync.mutex_lock(&c.app.mu)
	c.app.late = late
	c.app.has = true
	sync.mutex_unlock(&c.app.mu)
	sync.sema_post(&c.app.ready)
	return later()
}

@(private = "file")
jc_late_cb :: proc(c: ^Ctx(Jc_State), data: rawptr) -> Res {
	_ = data
	v := bind_json(c, Jc_Second) or_return
	return json(c, 200, Jc_Second{ok = true, n = v.n + 10})
}

@(private = "file")
Jc_Late_Worker :: struct {
	state: ^Jc_State,
}

@(private = "file")
jc_late_thread :: proc(data: rawptr) {
	w := cast(^Jc_Late_Worker)data
	if !sync.sema_wait_with_timeout(&w.state.ready, 3 * time.Second) {
		sync.sema_post(&w.state.done)
		return
	}
	sync.mutex_lock(&w.state.mu)
	late := w.state.late
	sync.mutex_unlock(&w.state.mu)
	_ = late_run(late, jc_late_cb)
	sync.sema_post(&w.state.done)
}

// jc_app makes the test app with all routes on state type S handlers below.
@(private = "file")
jc_routes :: proc(app: ^App(Jc_State)) {
	get(app, "/outer", jc_outer)
	get(app, "/second", jc_second)
	post(app, "/bind", jc_bind)
	post_blocking(app, "/slow", jc_blocking)
	post(app, "/late", jc_late_handler)
}

@(private = "file")
jc_get :: proc(t: ^testing.T, port: int, path, want: string) {
	buf: [256]u8
	req := fmt.bprintf(buf[:], "GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", path)
	res := raw_request(port, req)
	testing.expectf(t, res.ok && res.status == 200, "GET %s status %d", path, res.status)
	testing.expect_value(t, string(res.body[:res.body_len]), want)
}

@(private = "file")
jc_post :: proc(t: ^testing.T, port: int, path, body, want: string, want_status := 200) {
	buf: [512]u8
	full := fmt.bprintf(buf[:], "POST %s HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", path, len(body), body)
	res := raw_request(port, full)
	testing.expectf(t, res.ok && res.status == want_status, "POST %s status %d body %s", path, res.status, string(res.body[:res.body_len]))
	testing.expect_value(t, string(res.body[:res.body_len]), want)
}

@(test)
test_json_cache_same_bytes_many_requests_two_loops :: proc(t: ^testing.T) {
	outer_want := jc_outer_expected()
	defer delete(outer_want)
	second_want := jc_expected(Jc_Second{ok = true, n = 3})
	defer delete(second_want)
	bind_want := jc_expected(Jc_Second{ok = true, n = 3})
	defer delete(bind_want)

	inner := app_init(Inner_State, Inner_State{name = "in"})
	defer app_destroy(&inner)
	get(&inner, "/outer", jc_inner_outer)

	app := app_init(Jc_State, Jc_State{})
	defer app_destroy(&app)
	jc_routes(&app)
	testing.expect(t, mount(&app, "/m", &inner), "mount inner app")

	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	defer stop(&rs)

	bind_body := `{"name":"odin","inner":{"x":5},"nums":[1,2,3],"labels":{"a":9},"shade":"Dark"}`
	for _ in 0 ..< 12 {
		jc_get(t, rs.port, "/outer", string(outer_want))
		jc_get(t, rs.port, "/second", string(second_want))
		jc_get(t, rs.port, "/m/outer", string(outer_want))
		jc_post(t, rs.port, "/bind", bind_body, string(bind_want), 201)
	}
	// Errors stay the same, with and without a warm cache.
	jc_post(t, rs.port, "/bind", "{bad", "invalid json", 400)
	res := raw_request(rs.port, "POST /bind HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 400)
}

@(test)
test_json_cache_blocking_and_late :: proc(t: ^testing.T) {
	app := app_init(Jc_State, Jc_State{})
	defer app_destroy(&app)
	jc_routes(&app)
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	defer stop(&rs)

	outer_want := jc_outer_expected()
	defer delete(outer_want)
	slow_want := jc_expected(Jc_Second{ok = true, n = 7})
	defer delete(slow_want)
	late_want := jc_expected(Jc_Second{ok = true, n = 14})
	defer delete(late_want)

	for _ in 0 ..< 6 {
		jc_post(t, rs.port, "/slow", `{"name":"odin","age":7}`, string(slow_want))
		jc_get(t, rs.port, "/outer", string(outer_want))
	}

	worker := Jc_Late_Worker{state = &app.state}
	th := thread.create_and_start_with_data(rawptr(&worker), jc_late_thread)
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	jc_post(t, rs.port, "/late", `{"ok":false,"n":4}`, string(late_want))
	sync.sema_wait_with_timeout(&app.state.done, 3 * time.Second)
	// The loops still answer JSON after the late answer.
	jc_get(t, rs.port, "/outer", string(outer_want))
}

@(test)
test_json_cache_test_client :: proc(t: ^testing.T) {
	app := app_init(Jc_State, Jc_State{})
	defer app_destroy(&app)
	jc_routes(&app)
	client, cerr := test_client(&app, Test_Options{timeout_ms = 3000})
	testing.expect_value(t, cerr, .None)
	if cerr != .None {
		return
	}
	defer test_end(client)

	outer_want := jc_outer_expected()
	defer delete(outer_want)
	bind_want := jc_expected(Jc_Second{ok = true, n = 3})
	defer delete(bind_want)

	a := test_send(client, "GET", "/outer")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), string(outer_want))
	body := transmute([]u8)string(`{"name":"odin","inner":{"x":5},"nums":[1,2,3],"labels":{"a":9},"shade":"Dark"}`)
	a = test_send(client, "POST", "/bind", body)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 201)
	testing.expect_value(t, string(a.body), string(bind_want))
	// A second round uses the warm plans of the test loop.
	a = test_send(client, "GET", "/outer")
	testing.expect_value(t, string(a.body), string(outer_want))
}

@(test)
test_json_cache_no_loop_and_manual_set :: proc(t: ^testing.T) {
	state := Jc_State{}
	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), mem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	aalloc := vmem.arena_allocator(&arena)

	outer_want := jc_outer_expected()
	defer delete(outer_want)

	// No loop: a zero context has no cache and answers the same bytes.
	c: Ctx(Jc_State)
	c.arena = aalloc
	c.app = &state
	res := json(&c, 200, jc_outer_value(aalloc))
	b, is_body := res.(Body)
	testing.expect(t, is_body, "json without a loop is a Body")
	if is_body {
		testing.expect_value(t, string(b.data), string(outer_want))
	}
	vmem.arena_free_all(&arena)

	// With a loop set by hand: the first call allocates the plans, later calls do not.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	set: Json_Loop
	set.allocator = mem.tracking_allocator(&track)
	run := Loop_Run{json_loop = &set}
	c._loops = &run
	c.body = transmute([]u8)string(`{"ok":true,"n":3}`)

	before := track.current_memory_allocated
	res = json(&c, 200, jc_outer_value(aalloc))
	b, is_body = res.(Body)
	testing.expect(t, is_body, "json with a loop set is a Body")
	if is_body {
		testing.expect_value(t, string(b.data), string(outer_want))
	}
	got, rerr := bind_json(&c, Jc_Second)
	testing.expect(t, rerr == nil, "bind_json with a loop set")
	testing.expect(t, got.ok && got.n == 3, "bind_json values")
	vmem.arena_free_all(&arena)

	after_first := track.current_memory_allocated
	total_first := track.total_memory_allocated
	testing.expect(t, after_first > before, "first calls allocate the plans")
	testing.expectf(t, after_first - before < 8192, "plans for two types stay small: %d bytes", after_first - before)
	for _ in 0 ..< 20 {
		res = json(&c, 200, jc_outer_value(aalloc))
		_, is_body = res.(Body)
		testing.expect(t, is_body, "json repeat is a Body")
		got, rerr = bind_json(&c, Jc_Second)
		testing.expect(t, rerr == nil && got.ok && got.n == 3, "bind_json repeat")
		vmem.arena_free_all(&arena)
	}
	testing.expect_value(t, track.current_memory_allocated, after_first)
	testing.expect_value(t, track.total_memory_allocated, total_first)

	json_loop_destroy(&set)
	testing.expect_value(t, track.current_memory_allocated, before)
	testing.expect_value(t, len(track.allocation_map), 0)
}

// jc_stop_snapshot starts a two-loop server on a tracking allocator, optionally answers JSON,
// stops it, and returns the bytes still held. It notes leaks after app_destroy on t.
@(private = "file")
jc_stop_snapshot :: proc(t: ^testing.T, use_json: bool) -> i64 {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := app_init(Jc_State, Jc_State{}, allocator = alloc)
	get(&app, "/outer", jc_outer)
	get(&app, "/second", jc_second)
	post(&app, "/bind", jc_bind)
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expect_value(t, err, .None)
	if err != .None {
		app_destroy(&app)
		return -1
	}
	if use_json {
		bind_want := jc_expected(Jc_Second{ok = true, n = 3})
		defer delete(bind_want)
		res := raw_request(rs.port, "GET /outer HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		testing.expect_value(t, res.status, 200)
		res = raw_request(rs.port, "GET /second HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		testing.expect_value(t, res.status, 200)
		jc_post(t, rs.port, "/bind", `{"name":"odin","inner":{"x":5},"nums":[1,2,3],"labels":{"a":9},"shade":"Dark"}`, string(bind_want), 201)
	}
	stop(&rs)
	snap := track.current_memory_allocated
	app_destroy(&app)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	return snap
}

@(test)
test_json_cache_stop_frees_plans :: proc(t: ^testing.T) {
	without := jc_stop_snapshot(t, false)
	with := jc_stop_snapshot(t, true)
	testing.expect_value(t, with, without)
}
