package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import ws_server "onaz:net/ws/server"

// ws_topic_clone_key copies one history key with allocator for a replay snapshot.
@(private)
ws_topic_clone_key :: proc(key: string, allocator: mem.Allocator) -> (string, bool) {
	cloned, err := strings.clone(key, allocator)
	return cloned, err == nil
}

// ws_topic_replay_append acquires one kept entry into a replay snapshot; caller holds the topic lock.
// Fails: false (nothing appended) when the key copy or the snapshot slice cannot be made.
@(private)
ws_topic_replay_append :: proc(entry: ^Ws_Topic_Entry, replay: ^[dynamic]Ws_Topic_Entry, allocator: mem.Allocator) -> bool {
	ws_frame_acquire(entry.frame)
	key_copy := ""
	if len(entry.key) > 0 {
		cloned, cok := ws_topic_clone_key(entry.key, allocator)
		if !cok {
			ws_frame_release(entry.frame)
			return false
		}
		key_copy = cloned
	}
	if _, aerr := append(replay, Ws_Topic_Entry{seq = entry.seq, frame = entry.frame, key = key_copy, bytes = entry.bytes}); aerr != nil {
		ws_frame_release(entry.frame)
		if len(key_copy) > 0 {
			delete(key_copy, allocator)
		}
		return false
	}
	return true
}

// ws_topic_replay_clear releases every frame reference and key copy of a replay snapshot and empties it.
@(private)
ws_topic_replay_clear :: proc(replay: ^[dynamic]Ws_Topic_Entry, allocator: mem.Allocator) {
	for entry in replay^ {
		ws_frame_release(entry.frame)
		if len(entry.key) > 0 {
			delete(entry.key, allocator)
		}
	}
	clear(replay)
}

// ws_topic_append_recent_locked fills an empty replay snapshot with the newest kept messages, in sequence order.
// Under the Newest rule only the newest message of each key counts.
// Fails: false with an empty snapshot when memory runs out. The caller holds the topic lock.
@(private)
ws_topic_append_recent_locked :: proc(info: ^Ws_Topic_Info, slow: Ws_Topic_Slow, recent: int, replay: ^[dynamic]Ws_Topic_Entry, allocator: mem.Allocator) -> bool {
	picked, perr := make([]int, min(recent, info.ring_len), allocator)
	if perr != nil {
		return false
	}
	defer delete(picked, allocator)
	seen := make(map[string]struct{}, 0, allocator)
	defer delete(seen)
	count := 0
	for i := info.ring_len - 1; i >= 0 && count < len(picked); i -= 1 {
		at := (info.ring_head + i) % len(info.ring)
		if slow == .Newest {
			key := info.ring[at].key
			if key in seen {
				continue
			}
			seen[key] = {}
		}
		picked[count] = at
		count += 1
	}
	#reverse for at in picked[:count] {
		if !ws_topic_replay_append(&info.ring[at], replay, allocator) {
			ws_topic_replay_clear(replay, allocator)
			return false
		}
	}
	return true
}

// ws_topic_maybe_reset_expired starts an expired empty topic over when no delivery is in flight.
@(private)
ws_topic_maybe_reset_expired :: proc(info: ^Ws_Topic_Info) {
	if ws_topic_expired_locked(info, time.tick_now()) && sync.atomic_load_explicit(&info.flights, .Acquire) == 0 {
		ws_topic_reset_locked(info)
	}
}

// ws_topic_engine_subscribe subscribes a connection to a ruled topic on its engine.
@(private)
ws_topic_engine_subscribe :: proc(c: ^ws_server.Conn, topic: string) -> bool {
	return ws_server.subscribe(c, topic) == .None
}

// ws_topic_join_plain subscribes plainly and maps the outcome to a join result.
@(private)
ws_topic_join_plain :: proc(ws: ^Ws($S), topic: string) -> Ws_Topic_Join_Result {
	if ws_join(ws, topic) {
		return .Joined
	}
	return .Closed
}

// ws_topic_join joins ws to topic. Without a pattern it subscribes like ws_join.
// Thread: loop thread. Use: result := ono.ws_topic_join(ws, "room/7", since)
ws_topic_join :: proc(ws: ^Ws($S), topic: string, since: Maybe(u64) = nil) -> Ws_Topic_Join_Result {
	return ws_topic_join_ex(ws, topic, since, nil, false)
}

// ws_topic_join_as joins ws to topic with one me JSON text for presence topics.
// Fails: Invalid when the JSON is over max_me_bytes of a presence topic; a re-join keeps the membership.
// Thread: loop thread. Use: result := ono.ws_topic_join_as(ws, "room/7", me_json, since)
ws_topic_join_as :: proc(ws: ^Ws($S), topic: string, me_json: []u8, since: Maybe(u64) = nil) -> Ws_Topic_Join_Result {
	return ws_topic_join_ex(ws, topic, since, me_json, true)
}

// ws_topic_join_ex is ws_topic_join with the me JSON of a presence join.
@(private)
ws_topic_join_ex :: proc(ws: ^Ws($S), topic: string, since: Maybe(u64), me_json: []u8, has_me: bool) -> Ws_Topic_Join_Result {
	if ws == nil || ws._closed || ws._conn == nil || ws._loop == nil {
		return .Closed
	}
	if len(topic) == 0 || len(topic) > WS_TOPIC_MAX_NAME_BYTES {
		return .Invalid
	}
	if ws._loop.app == nil || !ws_topic_name_valid(topic) {
		return ws_topic_join_plain(ws, topic)
	}
	tree := ws_topic_tree_of(ws._loop.app)
	if sync.atomic_load_explicit(&tree.topic_patterns_n, .Relaxed) == 0 {
		return ws_topic_join_plain(ws, topic)
	}
	info, status := ws_topic_get(tree, topic, true)
	if info == nil {
		if status == .No_Pattern {
			return ws_topic_join_plain(ws, topic)
		}
		if status == .Full {
			return .Full
		}
		return .Unavailable
	}
	defer ws_topic_holder_done(info)
	view := cast(^Ws(u8))rawptr(ws)
	if existing := ws_topic_member_find_info(view._topic_head, info); existing != nil {
		if info.pattern.rule.presence {
			if has_me && len(me_json) > info.pattern.rule.max_me_bytes {
				return .Invalid
			}
			me_text := "null"
			if has_me {
				me_text = string(me_json)
			}
			box := existing.presence_box
			if box == nil {
				return .Unavailable
			}
			if !ws_presence_update_entry(ws._loop, box.entry, ws_user_current(ws), me_text, false) {
				return .Unavailable
			}
		}
		return .Joined
	}
	pattern := info.pattern
	member, merr := new(Ws_Topic_Member, ws._loop.allocator)
	if merr != nil || member == nil {
		return .Unavailable
	}
	member^ = Ws_Topic_Member{}
	pres_prep: Ws_Presence_Join_Prep
	has_pres_prep := false
	if pattern.rule.presence {
		if has_me && len(me_json) > pattern.rule.max_me_bytes {
			free(member, ws._loop.allocator)
			return .Invalid
		}
		me_text := "null"
		if has_me {
			me_text = string(me_json)
		}
		prep, pok := ws_presence_join_prep(info, ws._loop, member, ws_user_current(ws), me_text)
		if !pok {
			free(member, ws._loop.allocator)
			return .Unavailable
		}
		pres_prep = prep
		has_pres_prep = true
	}
	replay: [dynamic]Ws_Topic_Entry
	replay.allocator = ws._loop.allocator
	defer {
		for entry in replay {
			ws_frame_release(entry.frame)
			if len(entry.key) > 0 {
				delete(entry.key, ws._loop.allocator)
			}
		}
		delete(replay)
	}
	gap := false
	joined_seq: u64
	part: ^Ws_Topic_Part
	sync.mutex_lock(&info.mutex)
	ws_topic_maybe_reset_expired(info)
	ws_topic_history_age_locked(info, time.tick_now())
	if pattern.rule.max_members > 0 && info.members >= pattern.rule.max_members {
		sync.mutex_unlock(&info.mutex)
		if has_pres_prep {
			ws_presence_join_prep_free(ws._loop, &pres_prep)
		}
		free(member, ws._loop.allocator)
		return .Full
	}
	joined_seq = info.seq
	joined_count := info.seq - info.base_seq + 1
	joined_at := u32(max(u32))
	if joined_count <= u64(max(u32)) {
		joined_at = u32(joined_count)
	}
	if since != nil {
		want := since.(u64)
		if want == info.seq {
			// Already current: nothing to replay.
		} else if want < info.seq {
			if info.ring_len == 0 {
				gap = true
			} else if ws_topic_ring_oldest(info).seq > want + 1 {
				gap = true
			} else {
				for i in 0 ..< info.ring_len {
					entry := &info.ring[(info.ring_head+i) % len(info.ring)]
					if entry.seq <= want {
						continue
					}
					if !ws_topic_replay_append(entry, &replay, ws._loop.allocator) {
						gap = true
						break
					}
				}
			}
		} else {
			gap = true
		}
	}
	if gap {
		ws_topic_replay_clear(&replay, ws._loop.allocator)
	}
	if pattern.rule.recent > 0 && (since == nil || gap) {
		if !ws_topic_append_recent_locked(info, pattern.rule.slow, pattern.rule.recent, &replay, ws._loop.allocator) {
			gap = true
		}
	}
	part = ws_topic_part_ensure_locked(info, ws._loop)
	if part == nil {
		sync.mutex_unlock(&info.mutex)
		if has_pres_prep {
			ws_presence_join_prep_free(ws._loop, &pres_prep)
		}
		free(member, ws._loop.allocator)
		return .Unavailable
	}
	if joined_at > part.newest_join_at {
		part.newest_join_at = joined_at
	}
	join_limit := ws_topic_waiting_limit(ws._conn)
	if part.min_limit == 0 || join_limit < part.min_limit {
		part.min_limit = join_limit
	}
	if has_pres_prep && !ws_presence_install_locked(info, &pres_prep, part) {
		sync.mutex_unlock(&info.mutex)
		ws_presence_join_prep_free(ws._loop, &pres_prep)
		free(member, ws._loop.allocator)
		return .Unavailable
	}
	info.members += 1
	info.empty_valid = false
	member.part = part
	member.conn = ws._conn
	member.joined_at = joined_at
	sync.mutex_unlock(&info.mutex)
	if has_pres_prep && pres_prep.pres != nil {
		ws_presence_pres_release(pres_prep.pres)
		pres_prep.pres = nil
	}
	member.next = view._topic_head
	view._topic_head = member
	if has_pres_prep {
		ws_presence_box_link(part, pres_prep.box)
	}
	if !ws_topic_engine_subscribe(ws._conn, topic) {
		_ = ws_topic_member_remove(member, view, false)
		return .Unavailable
	}
	member.counted_sub = true
	part.members_n += 1
	conn := ws._conn
	if has_pres_prep {
		if yframe, yok := ws_presence_encode_you(info, pres_prep.entry.id); yok {
			ysent := ws_topic_try_send(conn, yframe)
			ws_frame_release(yframe)
			if ws_topic_member_is_dead(member) {
				return .Closed
			}
			if ysent == .Sent {
				pres_prep.box.you_pending = false
			}
			if ysent == .Closed {
				_ = ws_topic_member_remove(member, view, true)
				return .Closed
			}
		}
	}
	result := Ws_Topic_Join_Result.Joined
	if gap {
		result = .Joined_Gap
		sent := ws_topic_send_control(tree, topic, joined_seq, true, 0, conn)
		if ws_topic_member_is_dead(member) {
			return .Closed
		}
		if sent == .Closed {
			_ = ws_topic_member_remove(member, view, true)
			return .Closed
		}
		if sent == .Full {
			if pattern.rule.slow == .Close {
				ws_topic_member_close_mark(member)
				return .Closed
			}
			ws_topic_record_missed(member, joined_seq, 1, false)
		}
	}
	for i in 0 ..< len(replay) {
		sent := ws_topic_try_send(conn, replay[i].frame)
		if ws_topic_member_is_dead(member) {
			return .Closed
		}
		if sent == .Sent {
			continue
		}
		if sent == .Closed {
			_ = ws_topic_member_remove(member, view, true)
			return .Closed
		}
		if pattern.rule.slow == .Close {
			ws_topic_member_close_mark(member)
			return .Closed
		}
		for j in i ..< len(replay) {
			ws_topic_pending_insert(member, replay[j].key, replay[j].frame, replay[j].seq)
		}
		break
	}
	if has_pres_prep {
		ws_presence_arm(info, ws._loop)
	}
	return result
}

// ws_topic_leave removes ws from topic and tells whether it was a member. Without a pattern it unsubscribes like ws_leave.
// Thread: loop thread. Use: if ono.ws_topic_leave(ws, "room/7") { ... }
ws_topic_leave :: proc(ws: ^Ws($S), topic: string) -> bool {
	if ws == nil || len(topic) == 0 || len(topic) > WS_TOPIC_MAX_NAME_BYTES {
		return false
	}
	view := cast(^Ws(u8))rawptr(ws)
	for member := view._topic_head; member != nil; member = member.next {
		if member.part != nil && member.part.info != nil && member.part.info.name == topic {
			return ws_topic_member_remove(member, view, true)
		}
	}
	if ws._loop == nil || ws._loop.app == nil {
		return ws_leave(ws, topic)
	}
	tree := ws_topic_tree_of(ws._loop.app)
	if sync.atomic_load_explicit(&tree.topic_patterns_n, .Relaxed) == 0 {
		return ws_leave(ws, topic)
	}
	if ws_topic_pattern_find(tree, topic) == nil {
		return ws_leave(ws, topic)
	}
	return false
}
