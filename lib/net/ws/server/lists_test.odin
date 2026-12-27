package ws_server

// The indexed lists (clients, topics, subscriptions, dirty batch,
// graveyard) under growth, swap removal, leave/close during a shared
// publish, and a refused registration when allocation fails.

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import loop "onaz:net/loop"

@(private = "file")
Lists_Fixture :: struct {
	l:   loop.Loop,
	srv: ^Server,
}

@(private = "file")
lists_fixture_start :: proc(t: ^testing.T, f: ^Lists_Fixture) -> bool {
	testing.expect(t, loop.loop_init(&f.l, 64, size_of(rawptr)) == .None, "loop_init")
	srv, err := server_init(&f.l)
	testing.expect_value(t, err, Error.None)
	f.srv = srv
	return srv != nil
}

@(private = "file")
fake_conn :: proc(f: ^Lists_Fixture) -> ^Conn {
	c := new_conn(&f.l, 0, context.allocator)
	if c == nil {
		return nil
	}
	c.server = f.srv
	c.role = .Server
	c.state = .Open
	c.handlers = &f.srv.opts.handlers
	return c
}

@(private = "file")
lists_cleanup_all :: proc(conns: []^Conn) {
	for c in conns {
		if c != nil && !c.cleaned {
			cleanup_conn(c, 1006, nil)
		}
	}
}

@(private = "file")
lists_fixture_stop :: proc(f: ^Lists_Fixture, conns: []^Conn) {
	lists_cleanup_all(conns)
	server_destroy(f.srv)
	loop.loop_destroy(&f.l)
}

@(private = "file")
queue_len :: proc(c: ^Conn) -> int {
	if c == nil || c.ext == nil {
		return 0
	}
	return c.ext.pub_queue_len
}

@(private = "file")
check_client_places :: proc(t: ^testing.T, srv: ^Server) {
	for c, i in srv.clients {
		testing.expect_value(t, c.client_pos, u32(i))
	}
}

@(private = "file")
check_dirty_places :: proc(t: ^testing.T, srv: ^Server) {
	for i in 0 ..< srv.pub_dirty_len {
		testing.expect_value(t, srv.pub_dirty[i].dirty_pos, u32(i))
	}
}

// in_dirty_list tells if the live dirty batch holds c. A place left from a drained batch does not count.
@(private = "file")
in_dirty_list :: proc(srv: ^Server, c: ^Conn) -> bool {
	for entry in srv.pub_dirty[:srv.pub_dirty_len] {
		if entry == c {
			return true
		}
	}
	return false
}

@(test)
test_clients_list_growth_and_swap_removal :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	conns := make([]^Conn, 1000)
	defer delete(conns)
	for &c in conns {
		c = fake_conn(&f)
		testing.expect(t, append_client(f.srv, c), "append_client")
	}
	defer lists_fixture_stop(&f, conns)
	testing.expect_value(t, len(f.srv.clients), 1000)
	check_client_places(t, f.srv)
	// Remove first, middle and last by their stored places.
	for c in ([3]^Conn{conns[0], conns[500], conns[999]}) {
		remove_client(f.srv, c)
		testing.expect_value(t, c.client_pos, NO_POS)
	}
	testing.expect_value(t, len(f.srv.clients), 997)
	check_client_places(t, f.srv)
	// Remove the rest, always through the live last entry.
	for len(f.srv.clients) > 0 {
		remove_client(f.srv, f.srv.clients[len(f.srv.clients) - 1])
	}
	check_client_places(t, f.srv)
	// The list is reusable after being emptied.
	for i in 0 ..< 3 {
		testing.expect(t, append_client(f.srv, conns[i]), "append after empty")
	}
	testing.expect_value(t, len(f.srv.clients), 3)
	check_client_places(t, f.srv)
}

@(test)
test_topic_hash_stable_and_empty_topic_removed :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	a := fake_conn(&f)
	b := fake_conn(&f)
	defer lists_fixture_stop(&f, []^Conn{a, b})
	testing.expect_value(t, subscribe(a, "alpha"), Error.None)
	testing.expect_value(t, subscribe(a, "alpha"), Error.None)
	testing.expect_value(t, subscriber_count(f.srv, "alpha"), 1)
	testing.expect_value(t, subscribe(b, "alpha"), Error.None)
	testing.expect_value(t, subscribe(a, "beta"), Error.None)
	testing.expect_value(t, subscriber_count(f.srv, "alpha"), 2)
	alpha_topic := topic_find(f.srv, "alpha")
	testing.expect(t, alpha_topic != nil, "alpha exists")
	// 500 more topics: the hash table grows and existing topics keep
	// their identity (and their slot values stay correct after swaps).
	names := make([]string, 500)
	defer delete(names)
	for i in 0 ..< 500 {
		cloned, _ := strings.clone(fmt.tprintf("t%d", i))
		names[i] = cloned
		defer delete(cloned)
		testing.expect_value(t, subscribe(a, cloned), Error.None)
	}
	testing.expect(t, topic_find(f.srv, "alpha") == alpha_topic, "topic pointer stable")
	testing.expect_value(t, subscriber_count(f.srv, "t250"), 1)
	// Leave in an order that swaps entries around.
	testing.expect_value(t, unsubscribe(a, "alpha"), Error.None)
	testing.expect_value(t, subscriber_count(f.srv, "alpha"), 1)
	testing.expect_value(t, unsubscribe(b, "alpha"), Error.None)
	testing.expect(t, topic_find(f.srv, "alpha") == nil, "empty topic removed")
	testing.expect_value(t, subscriber_count(f.srv, "alpha"), 0)
	// The name can be created again, and empty names work too.
	testing.expect_value(t, subscribe(a, "alpha"), Error.None)
	testing.expect_value(t, subscriber_count(f.srv, "alpha"), 1)
	testing.expect_value(t, subscribe(a, ""), Error.None)
	testing.expect_value(t, subscriber_count(f.srv, ""), 1)
	testing.expect_value(t, unsubscribe(a, ""), Error.None)
	testing.expect_value(t, unsubscribe(a, ""), Error.None)
	testing.expect(t, topic_find(f.srv, "") == nil, "empty-name topic removed")
}

@(test)
test_one_connection_many_topics_leave :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	c := fake_conn(&f)
	defer lists_fixture_stop(&f, []^Conn{c})
	names := make([]string, 1000)
	defer delete(names)
	for i in 0 ..< 1000 {
		cloned, _ := strings.clone(fmt.tprintf("x%d", i))
		names[i] = cloned
		defer delete(cloned)
		testing.expect_value(t, subscribe(c, cloned), Error.None)
	}
	testing.expect_value(t, c.ext.subs_len, 1000)
	// Idempotent rejoin through the hash table, then leave every even
	// topic; the odd ones stay findable by name and by record.
	testing.expect_value(t, subscribe(c, names[777]), Error.None)
	testing.expect_value(t, c.ext.subs_len, 1000)
	for i in 0 ..< 1000 {
		if i % 2 == 0 {
			testing.expect_value(t, unsubscribe(c, names[i]), Error.None)
		}
	}
	testing.expect_value(t, c.ext.subs_len, 500)
	testing.expect_value(t, len(f.srv.topics), 500)
	for i in 0 ..< 1000 {
		testing.expect_value(t, subscriber_count(f.srv, names[i]), i % 2)
	}
	for i in 0 ..< 1000 {
		if i % 2 == 1 {
			testing.expect_value(t, unsubscribe(c, names[i]), Error.None)
		}
	}
	testing.expect_value(t, c.ext.subs_len, 0)
	testing.expect_value(t, len(f.srv.topics), 0)
}

@(test)
test_topic_members_leave_and_publish_counts :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	conns := make([]^Conn, 200)
	defer delete(conns)
	for &c in conns {
		c = fake_conn(&f)
		testing.expect_value(t, subscribe(c, "room"), Error.None)
	}
	defer lists_fixture_stop(&f, conns)
	for c, i in conns {
		if i % 3 == 0 {
			testing.expect_value(t, unsubscribe(c, "room"), Error.None)
		}
	}
	testing.expect_value(t, subscriber_count(f.srv, "room"), 133)
	testing.expect_value(t, server_publish(f.srv, "room", "hi"), 133)
	for c, i in conns {
		testing.expect_value(t, queue_len(c), i % 3 == 0 ? 0 : 1)
	}
	check_dirty_places(t, f.srv)
	drain_pending(f.srv)
	testing.expect_value(t, f.srv.pub_dirty_len, 0)
	for c in conns {
		testing.expect(t, !in_dirty_list(f.srv, c), "a drained member is still in the dirty list")
		testing.expect_value(t, queue_len(c), 0)
	}
}

@(private = "file")
Shared_Skip_State :: struct {
	conns:    []^Conn,
	mode:     int,
	done:     bool,
	released: int,
}

@(private = "file")
shared_skip_count_release :: proc(data: rawptr) {
	(cast(^Shared_Skip_State)data).released += 1
}

@(private = "file")
shared_skip_mutate :: proc(data: rawptr, c: ^Conn) -> bool {
	_ = c
	st := cast(^Shared_Skip_State)data
	if st.done {
		return false
	}
	st.done = true
	switch st.mode {
	case 0:
		// Member 3 leaves and member 4 closes during the publish.
		_ = unsubscribe(st.conns[3], "room")
		cleanup_conn(st.conns[4], 1006, nil)
	case 1:
		// The whole topic ends during the publish.
		for member in st.conns {
			_ = unsubscribe(member, "room")
		}
	case:
	}
	return false
}

@(test)
test_publish_shared_leaves_and_closes_during_publish :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	conns := make([]^Conn, 5)
	defer delete(conns)
	for &c in conns {
		c = fake_conn(&f)
		testing.expect_value(t, subscribe(c, "room"), Error.None)
	}
	defer lists_fixture_stop(&f, conns)
	frame_buf := [4]u8{0x81, 0x02, 'h', 'i'}
	st := Shared_Skip_State{conns = conns, mode = 0}
	queued, taken := server_publish_shared(f.srv, "room", .Text, frame_buf[:], nil, nil,
		shared_skip_count_release, rawptr(&st), shared_skip_mutate, rawptr(&st))
	testing.expect(t, taken, "frame taken")
	// Snapshot delivery: the closed member is skipped, the member that
	// left during the publish still gets its one queued delivery.
	testing.expect_value(t, queued, 4)
	for i in 0 ..< 4 {
		testing.expect_value(t, queue_len(conns[i]), 1)
	}
	testing.expect_value(t, queue_len(conns[4]), 0)
	testing.expect_value(t, subscriber_count(f.srv, "room"), 3)
	drain_pending(f.srv)
	testing.expect_value(t, st.released, 1)
}

@(test)
test_publish_shared_topic_ends_during_publish :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	conns := make([]^Conn, 3)
	defer delete(conns)
	for &c in conns {
		c = fake_conn(&f)
		testing.expect_value(t, subscribe(c, "room"), Error.None)
	}
	defer lists_fixture_stop(&f, conns)
	frame_buf := [4]u8{0x81, 0x02, 'h', 'i'}
	st := Shared_Skip_State{conns = conns, mode = 1}
	queued, taken := server_publish_shared(f.srv, "room", .Text, frame_buf[:], nil, nil,
		shared_skip_count_release, rawptr(&st), shared_skip_mutate, rawptr(&st))
	testing.expect(t, taken, "frame taken")
	testing.expect_value(t, queued, 3)
	testing.expect(t, topic_find(f.srv, "room") == nil, "topic ended during publish")
	for c in conns {
		testing.expect_value(t, queue_len(c), 1)
	}
	drain_pending(f.srv)
	testing.expect_value(t, st.released, 1)
}

@(test)
test_dirty_and_graveyard_lists :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	conns := make([]^Conn, 100)
	defer delete(conns)
	for &c in conns {
		c = fake_conn(&f)
		testing.expect(t, dirty_append(f.srv, c), "dirty_append")
	}
	check_dirty_places(t, f.srv)
	for c in ([3]^Conn{conns[50], conns[0], conns[99]}) {
		remove_dirty(f.srv, c)
		testing.expect(t, !in_dirty_list(f.srv, c), "a drained member is still in the dirty list")
	}
	testing.expect_value(t, f.srv.pub_dirty_len, 97)
	check_dirty_places(t, f.srv)
	// Mass cleanup in one iteration: the graveyard grows geometrically
	// and every registration leaves its list in constant time.
	many := make([]^Conn, 1000)
	defer delete(many)
	for &c in many {
		c = fake_conn(&f)
		testing.expect(t, append_client(f.srv, c), "append_client")
		testing.expect_value(t, subscribe(c, "room"), Error.None)
	}
	for c in many {
		cleanup_conn(c, 1006, nil)
		// cleanup_conn deferred the free, so the pointer stays valid
		// until the reap below; clear the slot for the stop helper.
	}
	hub := f.srv.hub
	testing.expect_value(t, hub.graveyard_len, 1000)
	testing.expect_value(t, len(f.srv.clients), 0)
	testing.expect(t, topic_find(f.srv, "room") == nil, "topic emptied by mass close")
	reap_graveyard(hub)
	testing.expect_value(t, hub.graveyard_len, 0)
	for &c in many {
		c = nil
	}
	// The dirty connections were never cleaned; the shared stop does it.
	lists_cleanup_all(conns)
	server_destroy(f.srv)
	loop.loop_destroy(&f.l)
}

@(private = "file")
lists_dummy_open_a :: proc(ud: rawptr, c: ^Conn) {
	_ = ud
	_ = c
}

@(private = "file")
lists_dummy_open_b :: proc(ud: rawptr, c: ^Conn) {
	_ = ud
	_ = c
}

@(test)
test_route_handlers_dedupe_and_growth :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	defer lists_fixture_stop(&f, nil)
	h1 := Handlers{on_open = lists_dummy_open_a}
	h2 := Handlers{on_open = lists_dummy_open_b}
	first, ok1 := route_handlers_for(f.srv, h1)
	again, ok2 := route_handlers_for(f.srv, h1)
	second, ok3 := route_handlers_for(f.srv, h2)
	testing.expect(t, ok1 && ok2 && ok3, "route_handlers_for")
	testing.expect(t, first == again && first != second, "tables deduped")
	testing.expect_value(t, f.srv.route_handlers_len, 2)
}

@(private = "file")
Fail_State :: struct {
	inner:  runtime.Allocator,
	budget: int, // allocations left; negative = unlimited
}

@(private = "file")
fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := cast(^Fail_State)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.budget == 0 {
			return nil, .Out_Of_Memory
		}
		if f.budget > 0 {
			f.budget -= 1
		}
	case .Free, .Free_All:
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
Refuse_State :: struct {
	opens:  int,
	closes: int,
}

@(private = "file")
refuse_srv_open :: proc(ud: rawptr, c: ^Conn) {
	_ = c
	(cast(^Refuse_State)ud).opens += 1
}

@(private = "file")
refuse_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	_ = c
	_ = code
	_ = reason
	(cast(^Refuse_State)ud).closes += 1
}

@(test)
test_failed_client_allocation_refuses_connection :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, loop.loop_init(&l, 256, size_of(rawptr)) == .None, "loop_init")
	st: Refuse_State
	fail := Fail_State{inner = context.allocator, budget = -1}
	allocator := runtime.Allocator{procedure = fail_alloc_proc, data = &fail}
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, Server_Options{
		handlers = Handlers{on_open = refuse_srv_open, user_data = &st},
	}, allocator)
	testing.expect_value(t, serr, Error.None)
	port, _ := server_local_port(srv)
	clients := make([]^Conn, 64)
	defer delete(clients)
	cli_opts := Client_Options{handlers = Handlers{on_close = refuse_cli_close, user_data = &st}}
	for i in 0 ..< 64 {
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		clients[i] = cli
	}
	for _ in 0 ..< 400 {
		if st.opens >= 64 {
			break
		}
		_ = loop.loop_run_once(&l, 5)
	}
	testing.expect_value(t, st.opens, 64)
	testing.expect_value(t, len(srv.clients), 64)
	// One allocation left: the Conn allocation succeeds, the clients
	// list growth fails, and the connection is refused cleanly.
	fail.budget = 1
	_, cerr65 := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", cli_opts)
	testing.expect_value(t, cerr65, Error.None)
	for _ in 0 ..< 400 {
		if st.closes >= 1 {
			break
		}
		_ = loop.loop_run_once(&l, 5)
	}
	fail.budget = -1
	testing.expect_value(t, st.closes, 1)
	testing.expect_value(t, st.opens, 64)
	testing.expect_value(t, len(srv.clients), 64)
	// The 64 live connections still work and shut down cleanly.
	for cli in clients {
		terminate(cli)
	}
	server_destroy(srv)
	loop.loop_destroy(&l)
}

@(private = "file")
Dirty_Room_State :: struct {
	l:       ^loop.Loop,
	srv:     ^Server,
	srv_a:   ^Conn,
	srv_b:   ^Conn,
	queued:  int,
	got_a:   int,
	got_b:   int,
	opens:   int,
	subscribed: bool,
}

@(private = "file")
dirty_room_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Dirty_Room_State)ud
	if st.srv_a == nil {
		st.srv_a = c
	} else if st.srv_b == nil {
		st.srv_b = c
	}
	if subscribe(c, "room") == .None && st.srv_a != nil && st.srv_b != nil {
		st.subscribed = true
	}
}

@(private = "file")
dirty_room_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Dirty_Room_State)ud
	_ = kind
	_ = data
	if c == st.srv_a {
		st.queued = server_publish(st.srv, "room", "hello")
		// Closing B after queueing must drop B's delivery and its
		// dirty entry, and must not disturb A's.
		terminate(st.srv_b)
	}
}

@(private = "file")
dirty_room_cli_open :: proc(ud: rawptr, c: ^Conn) {
	_ = c
	(cast(^Dirty_Room_State)ud).opens += 1
}

@(private = "file")
dirty_room_count_a :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	_ = c
	_ = kind
	_ = data
	(cast(^Dirty_Room_State)ud).got_a += 1
}

@(private = "file")
dirty_room_count_b :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	_ = c
	_ = kind
	_ = data
	(cast(^Dirty_Room_State)ud).got_b += 1
}

@(test)
test_member_closed_after_publish_before_drain_gets_nothing :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, loop.loop_init(&l, 256, size_of(rawptr)) == .None, "loop_init")
	st: Dirty_Room_State
	st.l = &l
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, Server_Options{
		handlers = Handlers{on_open = dirty_room_open, on_message = dirty_room_msg, user_data = &st},
	})
	testing.expect_value(t, serr, Error.None)
	st.srv = srv
	port, _ := server_local_port(srv)
	cli_a, cerr_a := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", Client_Options{
		handlers = Handlers{on_open = dirty_room_cli_open, on_message = dirty_room_count_a, user_data = &st},
	})
	testing.expect_value(t, cerr_a, Error.None)
	cli_b, cerr_b := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", Client_Options{
		handlers = Handlers{on_open = dirty_room_cli_open, on_message = dirty_room_count_b, user_data = &st},
	})
	testing.expect_value(t, cerr_b, Error.None)
	for _ in 0 ..< 400 {
		if st.subscribed && st.opens >= 2 {
			break
		}
		_ = loop.loop_run_once(&l, 5)
	}
	testing.expect(t, st.subscribed && st.opens >= 2, "both subscribed and open")
	_, serr_send := send_text(cli_a, "go")
	testing.expect_value(t, serr_send, Error.None)
	for _ in 0 ..< 4000 {
		if st.got_a >= 1 {
			break
		}
		_ = loop.loop_run_once(&l, 1)
	}
	testing.expect_value(t, st.queued, 2)
	testing.expect_value(t, st.got_a, 1)
	testing.expect_value(t, st.got_b, 0)
	testing.expect_value(t, subscriber_count(srv, "room"), 1)
	terminate(cli_a)
	terminate(cli_b)
	server_destroy(srv)
	loop.loop_destroy(&l)
}

@(test)
test_topic_churn_keeps_tables_small :: proc(t: ^testing.T) {
	f: Lists_Fixture
	if !lists_fixture_start(t, &f) {
		return
	}
	c := fake_conn(&f)
	defer lists_fixture_stop(&f, []^Conn{c})
	buf: [32]u8
	// 40 topics stay, so the connection uses its hash table; 50,000 more come and go.
	for i in 0 ..< 40 {
		testing.expect_value(t, subscribe(c, fmt.bprintf(buf[:], "stay%d", i)), Error.None)
	}
	for i in 0 ..< 50_000 {
		name := fmt.bprintf(buf[:], "room%d", i)
		if subscribe(c, name) != .None || unsubscribe(c, name) != .None {
			testing.expect(t, false, "churn failed")
			return
		}
	}
	testing.expect_value(t, len(f.srv.topics), 40)
	testing.expect(t, len(f.srv.topic_slots) <= 128, "the topic table grew with topics that are gone")
	testing.expect(t, len(c.ext.sub_map.slots) <= 128, "the connection table grew with topics that are gone")
	for i in 0 ..< 40 {
		testing.expect_value(t, subscriber_count(f.srv, fmt.bprintf(buf[:], "stay%d", i)), 1)
	}
}
