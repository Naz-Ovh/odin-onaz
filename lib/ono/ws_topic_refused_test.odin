package ono

import "core:sync"
import "core:testing"
import "core:time"
import ws_server "onaz:net/ws/server"

// Ws_Topic_Fix_State is the dummy app state of the refused-topic fixture tests.
@(private)
Ws_Topic_Fix_State :: struct {
	unused: int,
}

// Ws_Topic_Fix_Fake is one fake connection, view and membership of the fixture tests.
@(private)
Ws_Topic_Fix_Fake :: struct {
	member: ^Ws_Topic_Member,
	conn:   ^ws_server.Conn,
	view:   ^Ws(u8),
}

// ws_topic_fix_loop makes an unregistered loop control block for the fixture tests.
@(private)
ws_topic_fix_loop :: proc(t: ^testing.T, tree: ^Ws_App) -> ^Ws_Loop {
	l, err := new(Ws_Loop, tree.allocator)
	testing.expect(t, err == nil && l != nil, "fixture loop allocated")
	if l == nil {
		return nil
	}
	l^ = Ws_Loop{
		allocator           = tree.allocator,
		slots               = make([dynamic]Ws_Slot, 0, 0, tree.allocator),
		topic_slow          = make([dynamic]^Ws_Topic_Member, 0, 0, tree.allocator),
		topic_refused_parts = make([dynamic]^Ws_Topic_Part, 0, 0, tree.allocator),
	}
	return l
}

// ws_topic_fix_loop_free releases a fixture loop and its lists.
@(private)
ws_topic_fix_loop_free :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	delete(l.slots)
	delete(l.topic_slow)
	delete(l.topic_refused_parts)
	free(l, l.allocator)
}

// ws_topic_fix_info gets one fixture topic at number 1000 with no holders left.
@(private)
ws_topic_fix_info :: proc(t: ^testing.T, tree: ^Ws_App, name: string) -> ^Ws_Topic_Info {
	info, status := ws_topic_get(tree, name, true)
	testing.expect(t, status == .Ok && info != nil, "fixture topic made")
	if info == nil {
		return nil
	}
	ws_topic_holder_done(info)
	sync.mutex_lock(&info.mutex)
	info.base_seq = 1000
	info.seq = 999
	sync.mutex_unlock(&info.mutex)
	return info
}

// ws_topic_fix_part ensures the part of l in info.
@(private)
ws_topic_fix_part :: proc(t: ^testing.T, info: ^Ws_Topic_Info, l: ^Ws_Loop) -> ^Ws_Topic_Part {
	sync.mutex_lock(&info.mutex)
	part := ws_topic_part_ensure_locked(info, l)
	sync.mutex_unlock(&info.mutex)
	testing.expect(t, part != nil, "fixture part made")
	return part
}

// ws_topic_fix_frame makes one shared fixture frame that the caller releases once.
@(private)
ws_topic_fix_frame :: proc(t: ^testing.T, tree: ^Ws_App) -> ^Ws_Frame_Data {
	frame, ok := ws_topic_frame_new(tree, transmute([]u8)string("fixture"))
	testing.expect(t, ok && frame != nil, "fixture frame made")
	return frame
}

// ws_topic_fix_member adds one fake member with joined_at to l and records it in fixes.
@(private)
ws_topic_fix_member :: proc(
	t: ^testing.T,
	info: ^Ws_Topic_Info,
	part: ^Ws_Topic_Part,
	l: ^Ws_Loop,
	joined_at: u32,
	fixes: ^[dynamic]Ws_Topic_Fix_Fake,
) {
	alloc := l.allocator
	view, verr := new(Ws(u8), alloc)
	conn, cerr := new(ws_server.Conn, alloc)
	member, merr := new(Ws_Topic_Member, alloc)
	testing.expect(t, verr == nil && cerr == nil && merr == nil, "fixture member allocated")
	if view == nil || conn == nil || member == nil {
		return
	}
	conn.state = .Open
	conn.user_data = rawptr(view)
	member^ = Ws_Topic_Member{part = part, conn = conn, joined_at = joined_at}
	view._topic_head = member
	if _, aerr := append(&l.slots, Ws_Slot{active = true, conn = conn}); aerr != nil {
		testing.expect(t, false, "fixture slot appended")
	}
	sync.mutex_lock(&info.mutex)
	info.members += 1
	sync.mutex_unlock(&info.mutex)
	if _, aerr := append(fixes, Ws_Topic_Fix_Fake{member = member, conn = conn, view = view}); aerr != nil {
		testing.expect(t, false, "fixture member recorded")
	}
}

// ws_topic_fix_release_members removes and frees every fake member of fixes.
@(private)
ws_topic_fix_release_members :: proc(l: ^Ws_Loop, fixes: [dynamic]Ws_Topic_Fix_Fake) {
	for fake in fixes {
		_ = ws_topic_member_remove(fake.member, fake.view, false)
	}
	ws_topic_dead_free_all(l)
	for fake in fixes {
		free(fake.view, l.allocator)
		free(fake.conn, l.allocator)
	}
}

// ws_topic_fix_expire sets the empty-since time of info two seconds into the past.
@(private)
ws_topic_fix_expire :: proc(info: ^Ws_Topic_Info) {
	sync.mutex_lock(&info.mutex)
	info.empty_since = time.tick_add(time.tick_now(), -2 * time.Second)
	info.empty_valid = true
	sync.mutex_unlock(&info.mutex)
}

@(test)
test_ws_topic_refused_part_flight_keeps_topic_alive :: proc(t: ^testing.T) {
	app := app_init(Ws_Topic_Fix_State, Ws_Topic_Fix_State{})
	defer app_destroy(&app)
	testing.expect_value(t, ws_topic_register(&app, "prices/*", Ws_Topic_Rule{slow = .Drop, keep_seconds = 1}), "")
	tree := ws_topic_tree_of(app._ws)
	testing.expect(t, tree != nil)
	if tree == nil {
		return
	}
	l := ws_topic_fix_loop(t, tree)
	defer ws_topic_fix_loop_free(l)
	frame := ws_topic_fix_frame(t, tree)
	defer ws_frame_release(frame)
	info := ws_topic_fix_info(t, tree, "prices/A")
	_ = ws_topic_fix_part(t, info, l)
	sync.mutex_lock(&info.mutex)
	ws_topic_record_refused_locked(info, l, 1000, "", frame)
	sync.mutex_unlock(&info.mutex)
	testing.expect_value(t, sync.atomic_load_explicit(&info.flights, .Acquire), 1)
	testing.expect_value(t, len(l.topic_refused_parts), 1)
	ws_topic_fix_expire(info)
	ws_topics_sweep_state(tree, time.tick_now())
	testing.expect(t, tree.topics["prices/A"] == info, "sweep keeps a refused part alive")
	ws_topics_flush_loop(l)
	testing.expect_value(t, sync.atomic_load_explicit(&info.flights, .Acquire), 0)
	ws_topic_fix_expire(info)
	ws_topics_sweep_state(tree, time.tick_now())
	testing.expect(t, tree.topics["prices/A"] == nil, "sweep frees the topic after the flush")
	info_b := ws_topic_fix_info(t, tree, "prices/B")
	_ = ws_topic_fix_part(t, info_b, l)
	sync.mutex_lock(&info_b.mutex)
	ws_topic_record_refused_locked(info_b, l, 1000, "", frame)
	sync.mutex_unlock(&info_b.mutex)
	testing.expect_value(t, sync.atomic_load_explicit(&info_b.flights, .Acquire), 1)
	ws_topic_fix_expire(info_b)
	ws_topics_sweep_state(tree, time.tick_now())
	testing.expect(t, tree.topics["prices/B"] == info_b, "sweep keeps a refused part before reset")
	ws_loop_reset(l)
	testing.expect_value(t, sync.atomic_load_explicit(&info_b.flights, .Acquire), 0)
	ws_topics_sweep_state(tree, time.tick_now())
	testing.expect(t, tree.topics["prices/B"] == nil, "sweep frees the topic after the reset")
}

@(test)
test_ws_topic_refused_newest_stays_sorted :: proc(t: ^testing.T) {
	app := app_init(Ws_Topic_Fix_State, Ws_Topic_Fix_State{})
	defer app_destroy(&app)
	testing.expect_value(t, ws_topic_register(&app, "prices/*", Ws_Topic_Rule{slow = .Newest}), "")
	tree := ws_topic_tree_of(app._ws)
	testing.expect(t, tree != nil)
	if tree == nil {
		return
	}
	l := ws_topic_fix_loop(t, tree)
	defer ws_topic_fix_loop_free(l)
	frame := ws_topic_fix_frame(t, tree)
	defer ws_frame_release(frame)
	info := ws_topic_fix_info(t, tree, "prices/A")
	part := ws_topic_fix_part(t, info, l)
	fixes: [dynamic]Ws_Topic_Fix_Fake
	fixes.allocator = tree.allocator
	defer delete(fixes)
	ws_topic_fix_member(t, info, part, l, 0, &fixes)
	member := fixes[0].member
	sync.mutex_lock(&info.mutex)
	ws_topic_record_refused_locked(info, l, 1000, "a", frame)
	ws_topic_record_refused_locked(info, l, 1001, "b", frame)
	ws_topic_record_refused_locked(info, l, 1002, "a", frame)
	testing.expect_value(t, len(part.refused), 2)
	if len(part.refused) == 2 {
		testing.expect_value(t, part.refused[0].seq, u64(1001))
		testing.expect_value(t, part.refused[0].key, "b")
		testing.expect_value(t, part.refused[1].seq, u64(1002))
		testing.expect_value(t, part.refused[1].key, "a")
	}
	sync.mutex_unlock(&info.mutex)
	ws_topic_apply_refused(part, 1002)
	testing.expect_value(t, ws_topic_member_pending_count(member), 1)
	if member.pending != nil && len(member.pending.entries) == 1 {
		testing.expect_value(t, member.pending.entries[0].seq, u64(1001))
		testing.expect_value(t, member.pending.entries[0].key, "b")
	}
	sync.mutex_lock(&info.mutex)
	testing.expect_value(t, len(part.refused), 1)
	if len(part.refused) == 1 {
		testing.expect_value(t, part.refused[0].seq, u64(1002))
	}
	sync.mutex_unlock(&info.mutex)
	ws_topic_apply_refused(part, max(u64))
	testing.expect_value(t, ws_topic_member_pending_count(member), 2)
	if member.pending != nil && len(member.pending.entries) == 2 {
		testing.expect_value(t, member.pending.entries[0].key, "b")
		testing.expect_value(t, member.pending.entries[1].key, "a")
	}
	ws_topic_fix_release_members(l, fixes)
}

@(test)
test_ws_topic_refused_range_counts_for_many_members :: proc(t: ^testing.T) {
	app := app_init(Ws_Topic_Fix_State, Ws_Topic_Fix_State{})
	defer app_destroy(&app)
	testing.expect_value(t, ws_topic_register(&app, "prices/*", Ws_Topic_Rule{slow = .Drop}), "")
	tree := ws_topic_tree_of(app._ws)
	testing.expect(t, tree != nil)
	if tree == nil {
		return
	}
	l := ws_topic_fix_loop(t, tree)
	defer ws_topic_fix_loop_free(l)
	frame := ws_topic_fix_frame(t, tree)
	defer ws_frame_release(frame)
	info := ws_topic_fix_info(t, tree, "prices/A")
	part := ws_topic_fix_part(t, info, l)
	fixes: [dynamic]Ws_Topic_Fix_Fake
	fixes.allocator = tree.allocator
	defer delete(fixes)
	for i in 0 ..< 1000 {
		joined: u32
		if i == 0 {
			joined = 50000
		}
		ws_topic_fix_member(t, info, part, l, joined, &fixes)
	}
	sync.mutex_lock(&info.mutex)
	for i in 0 ..< 100_000 {
		ws_topic_record_refused_locked(info, l, 1000 + u64(i), "", frame)
	}
	testing.expect_value(t, len(part.refused), 1)
	if len(part.refused) == 1 {
		testing.expect_value(t, part.refused[0].seq, u64(1000))
		testing.expect_value(t, part.refused[0].last_seq, u64(100999))
	}
	sync.mutex_unlock(&info.mutex)
	start := time.tick_now()
	ws_topic_apply_refused(part, max(u64))
	elapsed := time.tick_since(start)
	testing.expectf(t, elapsed < 100 * time.Millisecond, "applying the range took %v", elapsed)
	for fake, i in fixes {
		want: u32 = 100_000
		if i == 0 {
			want = 50_000
		}
		member := fake.member
		if member.pending == nil {
			testing.expect(t, false, "member has missed state")
			continue
		}
		testing.expect_value(t, member.pending.missed_count, want)
		testing.expect_value(t, member.pending.missed_last, u64(100999))
	}
	ws_topic_fix_release_members(l, fixes)
}
