package ono

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// Ws_Space_Test_State is the app state of the core space tests.
Ws_Space_Test_State :: struct {}

// Ws_Space_Test_Live is the live value of the core space tests; the core space is its first word.
Ws_Space_Test_Live :: struct {
	core: ^Ws_Space,
	v:    int,
}

ws_space_test_ticks: i32 // Atomic tick count of the core space tests.
ws_space_test_closes: i32 // Atomic close count of the core space tests.

// ws_space_test_make_live makes the live value of the core space tests.
ws_space_test_make_live :: proc(_data: rawptr, alloc: mem.Allocator) -> rawptr {
	live, err := new(Ws_Space_Test_Live, alloc)
	if err != nil || live == nil {
		return nil
	}
	return rawptr(live)
}

// ws_space_test_free_live frees the live value of the core space tests.
ws_space_test_free_live :: proc(live: rawptr, alloc: mem.Allocator) {
	free(cast(^Ws_Space_Test_Live)live, alloc)
}

// ws_space_test_make_member makes a core-only member block.
ws_space_test_make_member :: proc(_data: rawptr, alloc: mem.Allocator) -> rawptr {
	block, berr := mem.alloc_bytes(size_of(Ws_Space_Member), align_of(Ws_Space_Member), alloc)
	if berr != nil || len(block) == 0 {
		return nil
	}
	return raw_data(block)
}

// ws_space_test_destroy_member does nothing: a core-only member has no typed extras.
ws_space_test_destroy_member :: proc(_data: rawptr, _member: rawptr, _alloc: mem.Allocator) {
}

// ws_space_test_message sends one hello frame to every member.
ws_space_test_message :: proc(live: rawptr, _member: rawptr, _kind: Ws_Kind, _data: []u8, _alloc: mem.Allocator) {
	sp := (cast(^Ws_Space_Test_Live)live).core
	hello := "hello"
	_ = ws_space_send_all_data(sp, .Text, transmute([]u8)hello, 0)
}

// ws_space_test_tick counts ticks and sends one tick frame to every member.
ws_space_test_tick :: proc(live: rawptr, _dt: time.Duration) {
	sync.atomic_add(&ws_space_test_ticks, 1)
	sp := (cast(^Ws_Space_Test_Live)live).core
	tick := "tick"
	_ = ws_space_send_all_data(sp, .Text, transmute([]u8)tick, 0)
}

// ws_space_test_close counts closes.
ws_space_test_close :: proc(_live: rawptr, _member: rawptr) {
	sync.atomic_add(&ws_space_test_closes, 1)
}

// Ws_Space_Test_Joins counts the joins of one test and keeps a member of another loop than its owner.
Ws_Space_Test_Joins :: struct {
	opens: i32, // Atomic.
	far:   ^Ws_Space_Member, // Atomic; valid while its client stays open.
}

// ws_space_test_open notes one join in the Ws_Space_Test_Joins of the rule.
ws_space_test_open :: proc(live: rawptr, member: rawptr) -> bool {
	sp := (cast(^Ws_Space_Test_Live)live).core
	joins := cast(^Ws_Space_Test_Joins)sp.route.data
	m := cast(^Ws_Space_Member)member
	if m.loop != sp.owner {
		sync.atomic_store(&joins.far, m)
	}
	sync.atomic_add(&joins.opens, 1)
	return true
}

// ws_space_test_rule builds the rule of the core space tests.
ws_space_test_rule :: proc(with_tick: bool) -> Ws_Space_Rule {
	rule := Ws_Space_Rule{
		make_live      = ws_space_test_make_live,
		free_live      = ws_space_test_free_live,
		make_member    = ws_space_test_make_member,
		destroy_member = ws_space_test_destroy_member,
		message        = ws_space_test_message,
		close          = ws_space_test_close,
		tick_ms        = 20,
		idle_seconds   = 60,
	}
	if with_tick {
		rule.tick = ws_space_test_tick
	}
	return rule
}

// ws_space_test_tick_timer_active tells whether the tick timer of the only loop runs.
ws_space_test_tick_timer_active :: proc(app: ^App(Ws_Space_Test_State)) -> bool {
	if app._ws == nil || len(app._ws.loops) == 0 {
		return false
	}
	spaces := ws_space_loop_load(app._ws.loops[0])
	if spaces == nil || len(spaces.routes) == 0 {
		return false
	}
	return loop.timer_active(&spaces.routes[0].tick_timer)
}

@(test)
test_ws_space_tick_timer_stops_without_members :: proc(t: ^testing.T) {
	app := app_init(Ws_Space_Test_State, Ws_Space_Test_State{})
	defer app_destroy(&app)
	problem := ws_space_register(&app, "/game/:id", ws_space_test_rule(true), Ws_Options{}, nil)
	testing.expectf(t, problem == "", "space register problem: %s", problem)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/game/1")
	defer delete(head)
	if !ok {
		return
	}
	deadline := time.tick_now()
	for sync.atomic_load(&ws_space_test_ticks) < 3 && time.tick_since(deadline) < 10*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expectf(t, sync.atomic_load(&ws_space_test_ticks) >= 3, "ticks ran: %d", sync.atomic_load(&ws_space_test_ticks))
	testing.expect(t, ws_space_test_tick_timer_active(&app), "tick timer runs with a member")
	ws_test_close(&c)
	deadline = time.tick_now()
	for sync.atomic_load(&ws_space_test_closes) < 1 && time.tick_since(deadline) < 10*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expectf(t, sync.atomic_load(&ws_space_test_closes) >= 1, "close ran: %d", sync.atomic_load(&ws_space_test_closes))
	deadline = time.tick_now()
	for ws_space_test_tick_timer_active(&app) && time.tick_since(deadline) < 10*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(t, !ws_space_test_tick_timer_active(&app), "tick timer stopped without members")
}

@(test)
test_ws_space_blocked_outbox_retries_by_timer :: proc(t: ^testing.T) {
	joins: Ws_Space_Test_Joins
	app := app_init(Ws_Space_Test_State, Ws_Space_Test_State{})
	defer app_destroy(&app)
	rule := ws_space_test_rule(false)
	rule.data = rawptr(&joins)
	rule.open = ws_space_test_open
	problem := ws_space_register(&app, "/game/:id", rule, Ws_Options{}, nil)
	testing.expectf(t, problem == "", "space register problem: %s", problem)
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// The system picks the loop of a connection: open more until one lands on the other loop.
	clients: [40]Ws_Test_Cli
	opened := 0
	defer for i in 0 ..< opened {
		ws_test_close(&clients[i])
	}
	for opened < len(clients) && sync.atomic_load(&joins.far) == nil {
		c, head, cok := ws_test_open(t, rs.port, "/game/1")
		if !cok {
			break
		}
		clients[opened] = c
		delete(head)
		opened += 1
		since := time.tick_now()
		for int(sync.atomic_load(&joins.opens)) < opened && time.tick_since(since) < 10*time.Second {
			time.sleep(time.Millisecond)
		}
	}
	far := sync.atomic_load(&joins.far)
	if !testing.expectf(t, far != nil, "a member of the other loop joined after %d clients", opened) {
		return
	}
	time.sleep(100 * time.Millisecond) // Both loops finish the turn of the join and sleep.
	// Fill the queue of the far loop without waking it: no batch fits behind this job.
	far_loop := far.loop
	filler := Ws_Job{kind = .Space_Batch, inline = true}
	sync.mutex_lock(&far_loop.mutex)
	far_loop.queue_head, far_loop.queue_tail, far_loop.queue_bytes = &filler, &filler, WS_QUEUE_MAX_BYTES
	sync.mutex_unlock(&far_loop.mutex)
	// The first client is on the owner loop: its message makes a hello for the far member, which is stuck.
	frame_buf: [64]u8
	testing.expect(t, ws_test_send(&clients[0], ws_test_masked_text(frame_buf[:], "go")))
	retry := &ws_space_loop_load(far.space.owner).retry_timer
	armed := false
	since := time.tick_now()
	for !armed && time.tick_since(since) < 10*time.Second {
		armed = loop.timer_active(retry)
		time.sleep(time.Millisecond)
	}
	testing.expect(t, armed, "retry timer runs while the handover is stuck")
	// Free the queue without any new traffic: the retry timer alone must bring the hello.
	sync.mutex_lock(&far_loop.mutex)
	far_loop.queue_head, far_loop.queue_tail, far_loop.queue_bytes = nil, nil, 0
	sync.mutex_unlock(&far_loop.mutex)
	payload: [256]u8
	opcode, n, _, _, read_ok := ws_test_read_frame(&clients[opened - 1], payload[:])
	testing.expect(t, read_ok && opcode == 1, "the stuck hello arrived by the retry timer")
	testing.expect_value(t, string(payload[:n]), "hello")
}

@(test)
test_ws_space_tick_round_jobs_for_1000_spaces :: proc(t: ^testing.T) {
	app := app_init(Ws_Space_Test_State, Ws_Space_Test_State{})
	defer app_destroy(&app)
	rule := ws_space_test_rule(true)
	rule.tick_ms = 100
	problem := ws_space_register(&app, "/game/:id", rule, Ws_Options{max_waiting = 4 * 1024 * 1024}, nil)
	testing.expectf(t, problem == "", "space register problem: %s", problem)
	rs, err := start(&app, "127.0.0.1", 0, 4)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	count := 1000
	clients := make([]Ws_Test_Cli, 2 * count)
	defer delete(clients)
	opened := 0
	defer for i in 0 ..< opened {
		ws_test_close(&clients[i])
	}
	for i in 0 ..< count {
		path := ws_space_test_path(i)
		second := 0
		for second < 2 {
			second += 1
			c, head, cok := ws_test_open(t, rs.port, path)
			if !cok {
				break
			}
			clients[opened] = c
			opened += 1
			delete(head)
		}
		delete(path)
	}
	testing.expect_value(t, opened, 2 * count)
	// Let every space tick at least once so timers and buffers are warm, then count one round.
	deadline := time.tick_now()
	for sync.atomic_load(&ws_space_test_ticks) < 1000 && time.tick_since(deadline) < 15*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	sync.atomic_store(&ws_space_test_jobs, 0)
	before := sync.atomic_load(&ws_space_test_ticks)
	deadline = time.tick_now()
	for sync.atomic_load(&ws_space_test_ticks) < before + 1000 && time.tick_since(deadline) < 15*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expectf(t, sync.atomic_load(&ws_space_test_ticks) >= before + 1000, "a full tick round ran")
	time.sleep(250 * time.Millisecond)
	jobs := sync.atomic_load(&ws_space_test_jobs)
	fmt.printfln("tick round jobs for %d spaces on 4 loops: %d", count, jobs)
	testing.expectf(t, jobs <= 64, "tick round made %d batch jobs, want at most one per target loop per round", jobs)
}

// ws_space_test_path builds the path of space i for the tick job test.
ws_space_test_path :: proc(i: int) -> string {
	return fmt.aprintf("/game/%d", i)
}
