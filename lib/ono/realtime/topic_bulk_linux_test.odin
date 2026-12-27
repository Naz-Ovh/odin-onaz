#+build linux
package realtime

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// rt_bulk_topic_name builds one bulk topic name into buf and returns it.
rt_bulk_topic_name :: proc(buf: []u8, index: int) -> string {
	copy(buf, transmute([]u8)string("bulk/"))
	digits, _ := strconv.write_int(buf[5:], i64(index), 10)
	return string(buf[:5 + len(digits)])
}

// rt_bulk_open joins the five topics of the client pair named by its id and counts the open.
rt_bulk_open :: proc(ws: ^ono.Ws(Rt_State)) {
	st_bump(ws.app, .Opens)
	n, ok := ono.ws_param_i64(ws, "id")
	if !ok || n < 0 {
		return
	}
	pair := int(n) / 2
	buf: [32]u8
	for k in 0 ..< 5 {
		_ = join(ws, rt_bulk_topic_name(buf[:], pair * 5 + k))
	}
}

@(test)
test_realtime_topic_many_topics_clients_close_fast :: proc(t: ^testing.T) {
	fds := rt_mem_raise_fd_limit()
	if !testing.expectf(t, fds >= 4200, "descriptor limit %d is too low for the test", fds) {
		return
	}
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "bulk/*", Topic{history = 1, max_members = 2})
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("join", rt_on_join_topic), on("leave", rt_on_leave_topic), on("move", rt_on_move)},
		open = rt_bulk_open,
		close = rt_close_default,
	})
	testing.expectf(t, ono.app_error(&app) == "", "unexpected problem: %s", ono.app_error(&app))
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	clients := make([]Rt_Cli, 2000)
	defer delete(clients)
	opened := 0
	for opened < 2000 {
		id_text := rt_u64_text(u64(opened))
		path := strings.concatenate({"/live/", id_text})
		delete(id_text)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			break
		}
		clients[opened] = c
		opened += 1
	}
	testing.expect_value(t, opened, 2000)
	deadline := time.tick_now()
	for st_count(&app.state, .Opens) < 2000 && time.tick_since(deadline) < 30 * time.Second {
		time.sleep(5 * time.Millisecond)
	}
	testing.expectf(t, st_count(&app.state, .Opens) >= 2000, "every client opened and joined")
	buf: [32]u8
	for k in 0 ..< 5000 {
		testing.expect(t, publish(&app, rt_bulk_topic_name(buf[:], k), "tick", Rt_Note{text = "x"}), "bulk publish kept")
	}
	started := time.tick_now()
	for i in 0 ..< 2000 {
		rt_close_cli(&clients[i])
	}
	deadline = time.tick_now()
	for st_count(&app.state, .Closes) < 2000 && time.tick_since(deadline) < 15 * time.Second {
		time.sleep(2 * time.Millisecond)
	}
	elapsed := time.tick_since(started)
	testing.expectf(t, st_count(&app.state, .Closes) >= 2000, "every client close was processed")
	testing.expectf(t, elapsed < 10 * time.Second, "mass close took %v", elapsed)
	sample, sok := rt_open(t, rs.port, "/live/sample")
	defer rt_close_cli(&sample)
	if !sok {
		return
	}
	samples := [6]int{0, 1, 2, 2499, 4998, 4999}
	for topic_index in samples {
		name := rt_bulk_topic_name(buf[:], topic_index)
		copied := strings.clone(name)
		defer delete(copied)
		rt_join_send(t, &sample, copied, "")
		rt_expect_text(t, &sample, `{"event":"joined","data":{"result":"joined"}}`)
		rt_leave_send(t, &sample, copied)
		rt_expect_text(t, &sample, `{"event":"left","data":{"result":"yes"}}`)
	}
	name0 := rt_bulk_topic_name(buf[:], 0)
	rt_join_send(t, &sample, name0, "")
	rt_expect_text(t, &sample, `{"event":"joined","data":{"result":"joined"}}`)
	testing.expect(t, publish(&app, name0, "tick", Rt_Note{text = "after"}), "publish after mass close")
	text := rt_next_text(t, &sample)
	seq, seq_ok := rt_field_u64(text, "seq")
	testing.expectf(t, seq_ok && seq < 9007199254740992 && strings.contains(text, `"text":"after"`), "topic works after mass close: %q", text)
}
