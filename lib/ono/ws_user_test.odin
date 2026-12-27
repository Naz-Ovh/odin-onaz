package ono

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"

// Ws_User_State is the app state of the engine user tests.
@(private)
Ws_User_State :: struct {
	opens:           int,
	closes:          int,
	identify_open:   bool,
	last_identify_ok: bool,
}

// ws_user_open counts opens and identifies when the test asked for it.
@(private)
ws_user_open :: proc(ws: ^Ws(Ws_User_State)) {
	ws.app.opens += 1
	if ws.app.identify_open {
		ws.app.last_identify_ok = ws_user_identify(ws, "alice", 0)
	}
}

// ws_user_message echoes the identify result and current user of the connection.
@(private)
ws_user_message :: proc(ws: ^Ws(Ws_User_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	_ = data
	ok := ws_user_identify(ws, "alice", 0)
	verdict := "no"
	if ok {
		verdict = "ok"
	}
	buf: [64]u8
	text := fmt.bprintf(buf[:], "%s:%s", verdict, ws_user_current(ws))
	_ = ws_send(ws, text)
}

// ws_user_close counts closes.
@(private)
ws_user_close :: proc(ws: ^Ws(Ws_User_State), code: u16, reason: string) {
	_ = code
	_ = reason
	ws.app.closes += 1
}

// ws_user_wait_count waits until the engine count of alice reaches want.
@(private)
ws_user_wait_count :: proc(app: ^App(Ws_User_State), want: int) -> bool {
	for _ in 0 ..< 400 {
		if ws_user_count(app, "alice") == want {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return ws_user_count(app, "alice") == want
}

// ws_user_table_entries counts the entries kept in the app user table.
@(private)
ws_user_table_entries :: proc(state: ^Ws_App) -> int {
	if state == nil || ws_users_load(state) == nil {
		return 0
	}
	total := 0
	for i in 0 ..< WS_USER_SHARD_COUNT {
		total += len(ws_users_load(state).shards[i].users)
	}
	return total
}

// ws_user_loops_with_users counts the loops that still hold per-loop user state.
@(private)
ws_user_loops_with_users :: proc(state: ^Ws_App) -> int {
	if state == nil {
		return 0
	}
	total := 0
	for l in state.loops {
		if l.users != nil {
			total += 1
		}
	}
	return total
}

@(test)
test_ws_user_state_lifecycle :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Ws(Ws_Basic_State)), 288)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := app_init(Ws_User_State, Ws_User_State{}, App_Options{}, alloc)
	defer app_destroy(&app)
	ws(&app, "/quiet", Ws_Handlers(Ws_User_State){open = ws_user_open, close = ws_user_close})
	ws(&app, "/alice", Ws_Handlers(Ws_User_State){
		open    = ws_user_open,
		message = ws_user_message,
		close   = ws_user_close,
	})
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	quiet: [3]Ws_Test_Cli
	opened := 0
	defer for i in 0 ..< opened {
		ws_test_close(&quiet[i])
	}
	for opened < len(quiet) {
		c, head, cok := ws_test_open(t, rs.port, "/quiet")
		delete(head)
		if !cok {
			return
		}
		quiet[opened] = c
		opened += 1
	}
	for _ in 0 ..< 400 {
		if app.state.opens >= 3 {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, ws_users_load(app._ws) == nil, "quiet app made no user table")
	testing.expect_value(t, ws_user_loops_with_users(app._ws), 0)
	app.state.identify_open = true
	alic: [2]Ws_Test_Cli
	aopened := 0
	defer for i in 0 ..< aopened {
		ws_test_close(&alic[i])
	}
	for aopened < len(alic) {
		c, head, cok := ws_test_open(t, rs.port, "/alice")
		delete(head)
		if !cok {
			return
		}
		alic[aopened] = c
		aopened += 1
	}
	testing.expect(t, ws_user_wait_count(&app, 2), "both identified")
	testing.expect(t, ws_users_load(app._ws) != nil, "identify made the user table")
	testing.expect(t, ws_user_loops_with_users(app._ws) >= 1, "a loop holds user state")
	testing.expect_value(t, ws_user_table_entries(app._ws), 1)
	buf: [64]u8
	testing.expect(t, ws_test_send(&alic[0], ws_test_masked_text(buf[:], "who")), "who sent")
	ws_test_expect_text(t, &alic[0], "ok:alice")
	for i in 0 ..< aopened {
		ws_test_close(&alic[i])
	}
	testing.expect(t, ws_user_wait_count(&app, 0), "counts fall to zero")
	testing.expect_value(t, ws_user_table_entries(app._ws), 0)
	testing.expect_value(t, ws_user_loops_with_users(app._ws), 0)
}

@(test)
test_ws_user_walk_survives_unlinks :: proc(t: ^testing.T) {
	entry: Ws_User_Entry
	other: Ws_User_Entry
	views: [4]int
	l := Ws_Loop{allocator = context.allocator}
	defer ws_user_loop_drop_empty(&l)
	for i in 0 ..< len(views) {
		testing.expect(t, ws_user_loop_add(&l, &views[i], &entry), "add")
	}
	// The newest connection is first in the list: 3, 2, 1, 0.
	l.users.walk = l.users.by_entry[&entry]
	first := ws_user_walk_next(&l)
	testing.expect(t, first != nil && first.conn == &views[3], "starts at the newest")
	// A callback of the first delivery closes its neighbour and moves the one behind it away.
	test_ws_user_unlink_free(&l, &views[2])
	testing.expect(t, ws_user_loop_move(&l, ws_user_loop_node(&l, &views[1]), &other), "move")
	second := ws_user_walk_next(&l)
	testing.expect(t, second != nil && second.conn == &views[0], "skips the closed and the moved one")
	testing.expect(t, ws_user_walk_next(&l) == nil, "ends")
	// A callback that closes every connection frees the loop state under the walk.
	l.users.walk = l.users.by_entry[&entry]
	testing.expect(t, ws_user_walk_next(&l) != nil, "restarts")
	for i in ([3]int{3, 1, 0}) {
		test_ws_user_unlink_free(&l, &views[i])
	}
	ws_user_loop_drop_empty(&l)
	testing.expect(t, l.users == nil, "state is gone")
	testing.expect(t, ws_user_walk_next(&l) == nil, "a gone state ends the walk")
}

// test_ws_user_unlink_free removes one connection like ws_users_conn_closed, without the app count.
@(private = "file")
test_ws_user_unlink_free :: proc(l: ^Ws_Loop, conn: rawptr) {
	node := ws_user_loop_node(l, conn)
	ws_user_entry_list_unlink(l, node)
	delete_key(&l.users.by_conn, conn)
	l.users.count -= 1
	free(node, l.allocator)
}
