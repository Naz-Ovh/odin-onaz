package ono

import "core:sync"
import "core:testing"
import "core:time"

// Ws_Space_Batch_Joins keeps the space and member of the pending-at-stop test.
Ws_Space_Batch_Joins :: struct {
	opens:  i32, // Atomic.
	space:  ^Ws_Space,
	member: ^Ws_Space_Member, // Valid while its client stays open.
}

// ws_space_batch_open stores the joined space and member.
ws_space_batch_open :: proc(live: rawptr, member: rawptr) -> bool {
	sp := (cast(^Ws_Space_Test_Live)live).core
	joins := cast(^Ws_Space_Batch_Joins)sp.route.data
	joins.space = sp
	joins.member = cast(^Ws_Space_Member)member
	sync.atomic_add(&joins.opens, 1)
	return true
}

@(test)
test_ws_space_loop_stop_with_own_record_pending :: proc(t: ^testing.T) {
	joins: Ws_Space_Batch_Joins
	app := app_init(Ws_Space_Test_State, Ws_Space_Test_State{})
	defer app_destroy(&app)
	rule := ws_space_test_rule(false)
	rule.data = rawptr(&joins)
	rule.open = ws_space_batch_open
	problem := ws_space_register(&app, "/game/:id", rule, Ws_Options{}, nil)
	testing.expectf(t, problem == "", "space register problem: %s", problem)
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/game/1")
	defer delete(head)
	defer ws_test_close(&c)
	if !ok {
		return
	}
	deadline := time.tick_now()
	for sync.atomic_load(&joins.opens) < 1 && time.tick_since(deadline) < 10*time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&joins.opens), 1)
	time.sleep(100 * time.Millisecond) // The loop finishes the join turn and sleeps.
	l := app._ws.loops[0]
	sp := joins.space
	m := joins.member
	frame, fok := ws_frame_data_new(sp.route.state, sp.allocator, .Text, transmute([]u8)string("pending"))
	testing.expect(t, fok, "the pending frame was made")
	if !fok {
		return
	}
	// Put one Send_All record into the own outbox of the sleeping loop, as a callback of
	// the turn that is now stopped would have left it. The stop that follows must drop
	// the pending record at the loop reset without leaking or crashing; the test memory
	// check catches any leak.
	prev := ws_current_loop
	ws_current_loop = l
	rec := Ws_Space_Record{kind = .Send_All, space = sp, part = m.part, frame = frame, before = sp.next_id}
	appended := ws_space_append_record(l, rec, nil, false)
	ws_current_loop = prev
	ws_frame_release(frame)
	testing.expect(t, appended, "the pending record fit the own outbox")
	spaces := ws_space_loop_load(l)
	pending := false
	for box in spaces.outboxes {
		if box.target == l && len(box.buf) > 0 {
			pending = true
		}
	}
	testing.expect(t, pending, "the own outbox held the record before the stop")
	stop(&rs)
}
