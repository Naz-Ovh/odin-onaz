package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(private)
Review_Room_State :: struct {
	dummy: int,
}

@(private)
review_wait_bytes :: proc(app: ^App(Review_Room_State), want: u64) -> bool {
	for _ in 0 ..< 400 {
		if sync.atomic_load(&app._ws.room_history_bytes) >= want {
			return true
		}
		time.sleep(2 * time.Millisecond)
	}
	return sync.atomic_load(&app._ws.room_history_bytes) >= want
}

@(test)
test_ws_room_max_rooms_and_history_budget :: proc(t: ^testing.T) {
	app := app_init(Review_Room_State, Review_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Review_Room_State){
		history = 10, keep_seconds = 1, max_rooms = 2, max_history_bytes = 64,
	})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/chat/a")
	defer delete(head_a)
	b, head_b, ok_b := ws_test_open(t, rs.port, "/chat/b")
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/chat/a", 1), "room a joined")
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 1), "room b joined")
	c, head_c, ok_c := ws_test_open(t, rs.port, "/chat/c")
	defer delete(head_c)
	testing.expectf(t, ok_c, "101 then refusal for room c")
	if ok_c {
		testing.expect_value(t, ws_test_expect_close(t, &c), 1013)
		ws_test_close(&c)
	}
	// A room history larger than the app budget is bounded; room c is refused only because both rooms have members.
	buf: [128]u8
	msg := "01234567890123456789012345678901234567890123456789" // 50 bytes
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], msg)))
	ws_test_expect_text(t, &a, msg)
	testing.expect(t, review_wait_bytes(&app, 50), "history bytes recorded")
	second := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWX" // 50 bytes
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], second)))
	ws_test_expect_text(t, &a, second)
	testing.expect(t, sync.atomic_load(&app._ws.room_history_bytes) <= 64, "app history budget holds")
	// Room c was refused because max_rooms held; close a and b, then verify cleanup frees bytes.
	ws_test_close(&a)
	ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/chat/a", 0), "room a empty")
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 0), "room b empty")
	time.sleep(1100 * time.Millisecond)
	ws_rooms_sweep(rs.workers[0].ws)
	testing.expect_value(t, len(app._ws.rooms), 0)
	testing.expect_value(t, sync.atomic_load(&app._ws.room_history_bytes), u64(0))
}

@(test)
test_ws_room_history_opens_when_budget_full :: proc(t: ^testing.T) {
	app := app_init(Review_Room_State, Review_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Review_Room_State){
		history = 10, keep_seconds = 60, max_rooms = 100, max_history_bytes = 50,
	})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/chat/a")
	defer delete(head_a)
	if !ok_a {
		return
	}
	defer ws_test_close(&a)
	buf: [128]u8
	msg := "01234567890123456789012345678901234567890123456789"
	testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], msg)))
	ws_test_expect_text(t, &a, msg)
	testing.expect(t, review_wait_bytes(&app, 50), "history bytes recorded")
	// The history budget is full, but a new room still opens and its messages are delivered.
	b, head_b, ok_b := ws_test_open(t, rs.port, "/chat/b")
	defer delete(head_b)
	if !ok_b {
		return
	}
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 1), "room b opened with a full history budget")
	bmsg := "delivered but not kept"
	testing.expect(t, ws_test_send(&b, ws_test_masked_text(buf[:], bmsg)))
	ws_test_expect_text(t, &b, bmsg)
	testing.expect_value(t, sync.atomic_load(&app._ws.room_history_bytes), u64(50))
	// A later member replays nothing of the unkept message; its first live text is the next one.
	c, head_c, ok_c := ws_test_open(t, rs.port, "/chat/b")
	defer delete(head_c)
	if !ok_c {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 2), "room c joined room b")
	testing.expect(t, ws_test_send(&b, ws_test_masked_text(buf[:], "live next")))
	ws_test_expect_text(t, &c, "live next")
}

@(test)
test_ws_room_history_too_large_closes_1013 :: proc(t: ^testing.T) {
	app := app_init(Review_Room_State, Review_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Review_Room_State){history = 5, no_echo = true},
		Ws_Options{max_waiting = 16})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/chat/r")
	defer delete(head_a)
	if !ok_a {
		return
	}
	defer ws_test_close(&a)
	buf: [64]u8
	for text in ([3]string{"0123456789", "abcdefghij", "klmnopqrst"}) {
		testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], text)))
	}
	testing.expect(t, review_wait_bytes(&app, 30), "history bytes recorded")
	b, head_b, ok_b := ws_test_open(t, rs.port, "/chat/r")
	defer delete(head_b)
	if ok_b {
		testing.expect_value(t, ws_test_expect_close(t, &b), 1013)
		ws_test_close(&b)
	}
}

@(test)
test_ws_room_empty_message_is_sent_and_replayed :: proc(t: ^testing.T) {
	app := app_init(Review_Room_State, Review_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Review_Room_State){history = 5})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	topic := "/chat/r"
	a, head_a, ok_a := ws_test_open(t, rs.port, topic)
	b, head_b, ok_b := ws_test_open(t, rs.port, topic)
	defer delete(head_a)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, topic, 2), "two members")
	buf: [64]u8
	for text in ([3]string{"one", "", "three"}) {
		testing.expect(t, ws_test_send(&a, ws_test_masked_text(buf[:], text)))
		// Every member gets the empty message too, in order.
		ws_test_expect_text(t, &a, text)
		ws_test_expect_text(t, &b, text)
	}
	c, head_c, ok_c := ws_test_open(t, rs.port, topic)
	defer delete(head_c)
	if !ok_c {
		return
	}
	defer ws_test_close(&c)
	// A new member gets all three from the history, the empty one included.
	for text in ([3]string{"one", "", "three"}) {
		ws_test_expect_text(t, &c, text)
	}
}

@(private)
Review_Invalid_State :: struct {
	result: int,
}

@(private)
review_unwritable :: proc() {
}

@(private)
review_invalid_message :: proc(ws: ^Ws(Review_Invalid_State), kind: Ws_Kind, data: []u8) {
	if kind != .Text {
		return
	}
	switch string(data) {
	case "bad-utf8":
		bad: [2]u8 = {0xff, 0xfe}
		res := ws_send(ws, string(bad[:]))
		ws.app.result = int(res)
		_ = ws_send(ws, "after")
	case "bad-json":
		res := ws_send_json(ws, review_unwritable)
		ws.app.result = int(res)
		_ = ws_send(ws, "after")
	case:
		_ = ws_send(ws, string(data))
	}
}

@(test)
test_ws_result_invalid_for_bad_data :: proc(t: ^testing.T) {
	app := app_init(Review_Invalid_State, Review_Invalid_State{})
	defer app_destroy(&app)
	ws(&app, "/ws", Ws_Handlers(Review_Invalid_State){message = review_invalid_message})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/ws")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "bad-utf8")))
	ws_test_expect_text(t, &c, "after")
	testing.expect_value(t, app.state.result, int(Ws_Result.Invalid))
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "bad-json")))
	ws_test_expect_text(t, &c, "after")
	testing.expect_value(t, app.state.result, int(Ws_Result.Invalid))
}

@(private)
Review_Queue_State :: struct {
	handle:  Ws_Handle(Review_Queue_State),
	holds:   int,
	release: sync.Sema,
}

@(private)
review_queue_open :: proc(ws: ^Ws(Review_Queue_State)) {
	ws.app.handle = ws_handle(ws)
}

@(private)
review_queue_message :: proc(ws: ^Ws(Review_Queue_State), kind: Ws_Kind, data: []u8) {
	_ = kind
	if string(data) == "hold" {
		sync.atomic_store(&ws.app.holds, 1)
		_ = sync.sema_wait_with_timeout(&ws.app.release, 3000 * time.Millisecond)
	}
}

@(test)
test_ws_publish_large_frame_counts_frame_bytes_and_refusals :: proc(t: ^testing.T) {
	app := app_init(Review_Queue_State, Review_Queue_State{})
	defer app_destroy(&app)
	ws(&app, "/ws", Ws_Handlers(Review_Queue_State){
		open = review_queue_open, message = review_queue_message,
	})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/ws")
	defer delete(head)
	if !ok {
		return
	}
	defer ws_test_close(&c)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "hold")))
	start := time.tick_now()
	for sync.atomic_load(&app.state.holds) == 0 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.holds), 1)
	big := make([]u8, 5 * 1024 * 1024)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = u8(i)
	}
	frame, fok := ws_frame_make(&app, .Binary, big)
	testing.expect(t, fok, "large frame made")
	// The queue is empty, so one oversized frame is accepted even over WS_QUEUE_MAX_BYTES.
	testing.expect(t, ws_publish_frame(&app, "topic", frame), "an oversized frame on an empty queue is accepted")
	testing.expect_value(t, ws_publish_refusals(&app), u64(0))
	// The queue now holds that frame, so the next oversized publish is refused and counted.
	testing.expect(t, !ws_publish_frame(&app, "topic", frame), "a frame over the queue limit is refused")
	ws_frame_free(frame)
	testing.expect(t, ws_publish_refusals(&app) >= 1, "refusal counted")
	testing.expect(t, !ws_publish_binary(&app, "topic", big), "a publish over the limit is refused")
	testing.expect(t, ws_publish_refusals(&app) >= 2, "publish refusal counted")
	sync.sema_post(&app.state.release)
}

@(private)
Review_Deflate_State :: struct {
	opens: int,
}

@(private)
review_deflate_open :: proc(ws: ^Ws(Review_Deflate_State)) {
	sync.atomic_add(&ws.app.opens, 1)
}

@(test)
test_ws_compress_skips_without_deflate_and_trims_scratch :: proc(t: ^testing.T) {
	app := app_init(Review_Deflate_State, Review_Deflate_State{})
	defer app_destroy(&app)
	ws(&app, "/ws", Ws_Handlers(Review_Deflate_State){open = review_deflate_open},
		Ws_Options{compress = true, max_waiting = 1 << 20})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	plain, head_plain, ok_plain := ws_test_open(t, rs.port, "/ws")
	defer delete(head_plain)
	if !ok_plain {
		return
	}
	defer ws_test_close(&plain)
	start := time.tick_now()
	for sync.atomic_load(&app.state.opens) < 1 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app._ws.deflated_conns), 0)
	_ = ws_publish(&app, "topic", "no deflated receiver")
	testing.expect(t, !app._ws.codec_ready, "compression is skipped when no deflated connection exists")
	offer := "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n"
	deflated, head_deflated, ok_deflated := ws_test_open(t, rs.port, "/ws", nil, offer)
	defer delete(head_deflated)
	if !ok_deflated {
		return
	}
	defer ws_test_close(&deflated)
	start = time.tick_now()
	for sync.atomic_load(&app._ws.deflated_conns) < 1 && time.tick_since(start) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app._ws.deflated_conns), 1)
	// Incompressible bytes make the scratch large; it must be returned after the publish.
	payload := make([]u8, 100 * 1024)
	defer delete(payload)
	state: u64 = 1
	for i in 0 ..< len(payload) {
		state = state * 6364136223846793005 + 1442695040888963407
		payload[i] = u8(state >> 33)
	}
	_ = ws_publish_binary(&app, "topic", payload)
	testing.expect(t, app._ws.codec_ready, "deflated publish used the shared compressor")
	testing.expect(t, cap(app._ws.comp_scratch) <= WS_COMP_SCRATCH_KEEP_BYTES, "large compressor scratch is returned")
}

@(private)
Review_Count_Alloc :: struct {
	calls:   int,
	backing: mem.Allocator,
}

@(private)
review_count_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	counter := cast(^Review_Count_Alloc)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		counter.calls += 1
	}
	return counter.backing.procedure(counter.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
review_ws_app_new :: proc() -> ^Ws_App {
	state, err := new(Ws_App, context.allocator)
	if err != nil || state == nil {
		return nil
	}
	state^ = Ws_App{allocator = context.allocator}
	state.rooms = make(map[string]^Ws_Room_Info, 0, context.allocator)
	return state
}

@(private)
review_add_room :: proc(state: ^Ws_App, topic: string, members: int) -> ^Ws_Room_Info {
	room, err := new(Ws_Room_Info, context.allocator)
	if err != nil || room == nil {
		return nil
	}
	topic_copy, cerr := strings.clone(topic, context.allocator)
	if cerr != nil {
		free(room, context.allocator)
		return nil
	}
	room^ = Ws_Room_Info{
		state             = state,
		topic             = topic_copy,
		allocator         = context.allocator,
		entries           = make([dynamic]Ws_Room_Entry, 0, 0, context.allocator),
		members           = members,
		keep_seconds      = 60,
		max_history_bytes = WS_ROOM_HISTORY_TOTAL_MAX_BYTES,
		empty_since       = time.tick_now(),
		empty_valid       = true,
	}
	state.rooms[topic_copy] = room
	return room
}

@(private)
review_room_present :: proc(state: ^Ws_App, topic: string) -> bool {
	if state == nil {
		return false
	}
	sync.mutex_lock(&state.rooms_mu)
	present := state.rooms[topic] != nil
	sync.mutex_unlock(&state.rooms_mu)
	return present
}

@(test)
test_ws_queue_empty_accepts_oversized_without_overflow :: proc(t: ^testing.T) {
	l, lerr := new(Ws_Loop, context.allocator)
	testing.expect(t, lerr == nil && l != nil, "loop made")
	if l == nil {
		return
	}
	defer free(l, context.allocator)
	l^ = Ws_Loop{allocator = context.allocator, active = true}
	prev := ws_current_loop
	ws_current_loop = l
	defer ws_current_loop = prev
	big, berr := new(Ws_Job, context.allocator)
	testing.expect(t, berr == nil && big != nil, "big job made")
	if big == nil {
		return
	}
	defer free(big, context.allocator)
	big^ = Ws_Job{kind = .Publish, bytes = max(int) - 1}
	small, serr := new(Ws_Job, context.allocator)
	testing.expect(t, serr == nil && small != nil, "small job made")
	if small == nil {
		return
	}
	defer free(small, context.allocator)
	small^ = Ws_Job{kind = .Publish, bytes = WS_QUEUE_JOB_BYTES}
	sync.mutex_lock(&l.mutex)
	accepted_big := ws_queue_job(l, big, true)
	queued := l.queue_bytes
	refused_small := !ws_queue_job(l, small, true)
	sync.mutex_unlock(&l.mutex)
	testing.expect(t, accepted_big, "an oversized job is accepted on an empty queue")
	testing.expect_value(t, queued, WS_QUEUE_MAX_BYTES)
	testing.expect(t, refused_small, "the next job is refused while the oversized job waits")
	head := ws_loop_detach_one_batch(l)
	testing.expect(t, head == big, "the oversized job is the queued batch")
	testing.expect_value(t, l.queue_bytes, 0)
}

@(test)
test_ws_room_evicts_empty_rooms_when_full :: proc(t: ^testing.T) {
	app := app_init(Review_Room_State, Review_Room_State{})
	defer app_destroy(&app)
	ws_room(&app, "/chat/:room", Ws_Room(Review_Room_State){keep_seconds = 60, max_rooms = 2})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	a, head_a, ok_a := ws_test_open(t, rs.port, "/chat/a")
	defer delete(head_a)
	b, head_b, ok_b := ws_test_open(t, rs.port, "/chat/b")
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/chat/a", 1), "room a joined")
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 1), "room b joined")
	ws_test_close(&a)
	ws_test_close(&b)
	testing.expect(t, ws_room_wait_count(&app, "/chat/a", 0), "room a empty")
	testing.expect(t, ws_room_wait_count(&app, "/chat/b", 0), "room b empty")
	// keep_seconds has not elapsed, but freeing the empty rooms makes way for room c at once.
	c, head_c, ok_c := ws_test_open(t, rs.port, "/chat/c")
	defer delete(head_c)
	testing.expect(t, ok_c, "room c opens after empty rooms were freed")
	if !ok_c {
		return
	}
	defer ws_test_close(&c)
	testing.expect(t, ws_room_wait_count(&app, "/chat/c", 1), "room c joined")
	testing.expect(t, review_room_present(app._ws, "/chat/c"), "room c kept")
	testing.expect(t, !review_room_present(app._ws, "/chat/a"), "empty room a freed at once")
	testing.expect(t, !review_room_present(app._ws, "/chat/b"), "empty room b freed at once")
}

@(test)
test_ws_room_evict_scan_at_most_once_a_second :: proc(t: ^testing.T) {
	state := review_ws_app_new()
	testing.expect(t, state != nil, "room state made")
	if state == nil {
		return
	}
	defer {
		ws_rooms_destroy(state)
		free(state, context.allocator)
	}
	busy := review_add_room(state, "/chat/busy", 1)
	blocked := review_add_room(state, "/chat/blocked", 0)
	testing.expect(t, busy != nil && blocked != nil, "rooms made")
	if busy == nil || blocked == nil {
		return
	}
	sync.atomic_store(&blocked.flights, 1)
	blocked.holders = 1
	cfg := Ws_Room(Review_Room_State){keep_seconds = 60, max_rooms = 2}
	room, status := ws_room_get_or_create(state, "/chat/new", cfg)
	testing.expect(t, room == nil && status == .Full, "a room with a member and a blocked room refuse a new room")
	// Clearing the flight does not help at once: no second scan runs within a second.
	sync.atomic_store(&blocked.flights, 0)
	room, status = ws_room_get_or_create(state, "/chat/new", cfg)
	testing.expect(t, room == nil && status == .Full, "no eviction scan within a second")
	// After a second the scan runs, but the holder keeps the blocked room.
	state.room_evict_scan = time.tick_add(time.tick_now(), -2 * time.Second)
	room, status = ws_room_get_or_create(state, "/chat/new", cfg)
	testing.expect(t, room == nil && status == .Full, "a room with a holder stays")
	blocked.holders = 0
	room, status = ws_room_get_or_create(state, "/chat/new", cfg)
	testing.expect(t, room == nil && status == .Full, "no eviction scan within a second of the last one")
	state.room_evict_scan = time.tick_add(time.tick_now(), -2 * time.Second)
	room, status = ws_room_get_or_create(state, "/chat/new", cfg)
	testing.expect(t, room != nil && status == .Ok, "the empty room is freed and the new room opens")
	if room != nil {
		ws_room_release_holder(room)
	}
	testing.expect(t, review_room_present(state, "/chat/busy"), "the room with a member stays")
	testing.expect(t, !review_room_present(state, "/chat/blocked"), "the empty room was freed")
	testing.expect(t, review_room_present(state, "/chat/new"), "the new room was made")
}

@(test)
test_ws_rooms_sweep_allocates_nothing_when_idle :: proc(t: ^testing.T) {
	state := review_ws_app_new()
	testing.expect(t, state != nil, "room state made")
	if state == nil {
		return
	}
	defer {
		ws_rooms_destroy(state)
		free(state, context.allocator)
	}
	room := review_add_room(state, "/chat/idle", 0)
	testing.expect(t, room != nil, "room made")
	if room == nil {
		return
	}
	counter := Review_Count_Alloc{backing = context.allocator}
	alloc := mem.Allocator{procedure = review_count_alloc_proc, data = &counter}
	ws_rooms_sweep_state(state, time.tick_now(), alloc)
	testing.expect_value(t, counter.calls, 0)
	testing.expect(t, review_room_present(state, "/chat/idle"), "a fresh empty room stays")
	sync.mutex_lock(&room.mutex)
	room.empty_since = time.tick_add(time.tick_now(), -120 * time.Second)
	sync.mutex_unlock(&room.mutex)
	ws_rooms_sweep_state(state, time.tick_now(), alloc)
	testing.expect(t, !review_room_present(state, "/chat/idle"), "an expired empty room is freed")
	testing.expect(t, counter.calls >= 1, "the victim list allocates only when a room is freed")
}
