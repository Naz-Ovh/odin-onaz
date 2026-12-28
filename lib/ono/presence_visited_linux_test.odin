#+build linux
package ono

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

// Visited_State is the app state of the delivery visited test.
Visited_State :: struct {
}

// vis_open joins the room of the path parameter with a small presence value.
vis_open :: proc(ws: ^Ws(Visited_State)) {
	room, ok := ws_param(ws, "room")
	if !ok {
		return
	}
	topic := strings.concatenate({"room/", room})
	defer delete(topic)
	me := `{"v":1}`
	_ = ws_topic_join_as(ws, topic, transmute([]u8)me)
}

// vis_message changes the presence value of room 0 on the SETME text.
vis_message :: proc(ws: ^Ws(Visited_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	if string(data) == "SETME" {
		me := `{"v":999}`
		_ = ws_topic_set_me(ws, "room/0", transmute([]u8)me)
	}
}

@(test)
test_presence_delivery_visits_one_room :: proc(t: ^testing.T) {
	fds := ws_memory_raise_fd_limit()
	if !testing.expectf(t, fds >= 21000, "descriptor limit %d is too low for the test", fds) {
		return
	}
	app := app_init(Visited_State, Visited_State{}, App_Options{capacity = 11000})
	defer app_destroy(&app)
	problem := ws_topic_register(&app, "room/*", Ws_Topic_Rule{presence = true, presence_ms = 10})
	testing.expect_value(t, problem, "")
	ws(&app, "/live/:room", Ws_Handlers(Visited_State){open = vis_open, message = vis_message})
	testing.expect_value(t, app_error(&app), "")
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&app))
	if err != .None {
		return
	}
	defer stop(&rs)
	ROOMS :: 200
	PER_ROOM :: 50
	N :: ROOMS * PER_ROOM
	clients := make([]Ws_Test_Cli, N)
	defer {
		for i in 0 ..< N {
			ws_test_close(&clients[i])
		}
		delete(clients)
	}
	at := 0
	for room in 0 ..< ROOMS {
		b := strings.builder_make()
		strings.write_int(&b, room)
		room_text := strings.clone(strings.to_string(b))
		strings.builder_destroy(&b)
		defer delete(room_text)
		for _ in 0 ..< PER_ROOM {
			path := strings.concatenate({"/live/", room_text})
			c, head, cok := ws_test_open(t, rs.port, path)
			delete(head)
			delete(path)
			if !cok {
				return
			}
			clients[at] = c
			at += 1
		}
	}
	for _ in 0 ..< 400 {
		list := ws_presence_members(&app, "room/0", context.allocator)
		n := len(list)
		for m in list {
			if len(m.user) > 0 {
				delete(m.user)
			}
			if len(m.me) > 0 {
				delete(m.me)
			}
		}
		delete(list)
		if n == PER_ROOM {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	time.sleep(300 * time.Millisecond)
	// Relaxed: the counter is reset here while no delivery runs after the settle sleep.
	sync.atomic_store_explicit(&ws_presence_visited_n, 0, .Relaxed)
	frame_buf := make([]u8, 64)
	defer delete(frame_buf)
	frame := ws_test_masked_text(frame_buf, "SETME")
	testing.expect(t, ws_test_send(&clients[0], frame))
	payload := make([]u8, 8192)
	defer delete(payload)
	found := false
	deadline := time.tick_now()
	for time.tick_since(deadline) < 10 * time.Second && !found {
		_, n, _, _, got := ws_test_read_frame(&clients[0], payload)
		if !got {
			break
		}
		if strings.contains(string(payload[:n]), `"v":999`) {
			found = true
		}
	}
	testing.expect(t, found, "changed frame arrived")
	time.sleep(100 * time.Millisecond)
	// Relaxed: the counter only proves the size of one delivery walk.
	visited := sync.atomic_load_explicit(&ws_presence_visited_n, .Relaxed)
	testing.expectf(t, visited <= PER_ROOM, "one set_me visited %d boxes, want at most %d", visited, PER_ROOM)
}
