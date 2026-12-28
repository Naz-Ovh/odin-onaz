package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "onaz:net/loop"

// Ws_Presence_Join_Prep holds the presence allocations made before the topic lock of a join.
@(private)
Ws_Presence_Join_Prep :: struct {
	pres:   ^Ws_Presence_Info, // A spare state to install when the topic has none yet, or nil.
	entry:  ^Ws_Presence_Entry,
	box:    ^Ws_Presence_Box,
	member: ^Ws_Topic_Member,
}

// ws_presence_join_prep makes the record, entry and box of one joining presence member.
@(private, require_results)
ws_presence_join_prep :: proc(info: ^Ws_Topic_Info, l: ^Ws_Loop, member: ^Ws_Topic_Member, user_text: string, me_text: string) -> (prep: Ws_Presence_Join_Prep, ok: bool) {
	if info == nil || l == nil || member == nil {
		return {}, false
	}
	rec := ws_presence_record_new(info.allocator, 0, user_text, me_text)
	if rec == nil {
		return {}, false
	}
	entry, eerr := new(Ws_Presence_Entry, info.allocator)
	if eerr != nil || entry == nil {
		ws_presence_record_release(rec)
		return {}, false
	}
	entry^ = Ws_Presence_Entry{refs = 1, allocator = info.allocator, loop = l, info = info, record = rec}
	box, berr := new(Ws_Presence_Box, l.allocator)
	if berr != nil || box == nil {
		ws_presence_entry_release(entry)
		return {}, false
	}
	box^ = Ws_Presence_Box{entry = entry, member = member, info = info, state = .New, you_pending = true}
	member.presence_box = box
	prep = Ws_Presence_Join_Prep{entry = entry, box = box, member = member}
	if ws_presence_load(info) == nil {
		prep.pres = ws_presence_new(info)
		if prep.pres == nil {
			ws_presence_join_prep_free(l, &prep)
			return {}, false
		}
	}
	return prep, true
}

// ws_presence_join_prep_free releases one unused join preparation.
@(private)
ws_presence_join_prep_free :: proc(l: ^Ws_Loop, prep: ^Ws_Presence_Join_Prep) {
	if prep == nil {
		return
	}
	if prep.member != nil {
		prep.member.presence_box = nil
		prep.member = nil
	}
	if prep.entry != nil {
		ws_presence_entry_release(prep.entry)
		prep.entry = nil
	}
	if prep.box != nil {
		free(prep.box, l.allocator)
		prep.box = nil
	}
	if prep.pres != nil {
		ws_presence_pres_release(prep.pres)
		prep.pres = nil
	}
}

// ws_presence_install_locked puts a prepared entry at the end of the sorted entries of its topic.
// The caller holds the topic mutex; a spare pres stays in prep for the caller to release after.
@(private)
ws_presence_install_locked :: proc(info: ^Ws_Topic_Info, prep: ^Ws_Presence_Join_Prep, part: ^Ws_Topic_Part) -> bool {
	pres := ws_presence_load(info)
	if pres == nil {
		pres = prep.pres
		if pres == nil {
			return false
		}
		prep.pres = nil
		ws_presence_store(info, pres)
	}
	id := pres.next_id
	pres.next_id += 1
	prep.entry.id = id
	prep.entry.pres = pres
	prep.entry.record.id = id
	ws_presence_entry_acquire(prep.entry)
	if _, aerr := append(&pres.entries, prep.entry); aerr != nil {
		ws_presence_entry_release(prep.entry)
		return false
	}
	ws_presence_entry_acquire(prep.entry)
	if _, aerr := append(&pres.changed, prep.entry); aerr != nil {
		// A New member still gets a list; the others hear of the join by the next resync list.
		ws_presence_entry_release(prep.entry)
		pres.resync = true
	} else {
		prep.entry.changed_at = len(pres.changed)
	}
	ws_presence_need_add(pres, 1)
	pres.count_dirty = true
	if part != nil {
		part.pres_n += 1
	}
	return true
}

// ws_presence_update_entry replaces the record of one entry with a new user or me value. Loop
// thread only. It keeps the old record on any failure.
@(private, require_results)
ws_presence_update_entry :: proc(l: ^Ws_Loop, entry: ^Ws_Presence_Entry, user_text: string, me_text: string, keep_me: bool) -> bool {
	if l == nil || entry == nil || entry.info == nil {
		return false
	}
	info := entry.info
	sync.mutex_lock(&info.mutex)
	pres := ws_presence_load(info)
	if pres == nil || ws_presence_entry_find(pres, entry.id) != entry || entry.record == nil {
		sync.mutex_unlock(&info.mutex)
		return false
	}
	old := entry.record
	ws_presence_record_acquire(old)
	sync.mutex_unlock(&info.mutex)
	if strings.compare(old.user, user_text) == 0 && (keep_me || strings.compare(old.me, me_text) == 0) {
		ws_presence_record_release(old)
		return true
	}
	me_value := me_text
	if keep_me {
		me_value = old.me
	}
	fresh := ws_presence_record_new(info.allocator, entry.id, user_text, me_value)
	ws_presence_record_release(old)
	if fresh == nil {
		return false
	}
	old2: ^Ws_Presence_Record
	sync.mutex_lock(&info.mutex)
	if ws_presence_load(info) != pres || ws_presence_entry_find(pres, entry.id) != entry {
		sync.mutex_unlock(&info.mutex)
		ws_presence_record_release(fresh)
		return false
	}
	old2 = entry.record
	entry.record = fresh
	if entry.changed_at == 0 {
		ws_presence_entry_acquire(entry)
		if _, aerr := append(&pres.changed, entry); aerr != nil {
			ws_presence_entry_release(entry)
			pres.resync = true
		} else {
			entry.changed_at = len(pres.changed)
		}
	}
	sync.mutex_unlock(&info.mutex)
	ws_presence_record_release(old2)
	ws_presence_arm(info, l)
	return true
}

// ws_topic_set_me replaces the me JSON of ws in a presence topic.
// Fails: false when ws is not a member, the topic has no presence, or the JSON is over the limit. The old value stays.
// Thread: loop thread. Use: if !ono.ws_topic_set_me(ws, "room/7", me_json) { ... }
ws_topic_set_me :: proc(ws: ^Ws($S), topic: string, me_json: []u8) -> bool {
	if ws == nil || ws._closed || ws._conn == nil || ws._loop == nil || len(topic) == 0 || len(topic) > WS_TOPIC_MAX_NAME_BYTES {
		return false
	}
	view := cast(^Ws(u8))rawptr(ws)
	for member := view._topic_head; member != nil; member = member.next {
		if member.part != nil && member.part.info != nil && member.part.info.name == topic {
			info := member.part.info
			if !info.pattern.rule.presence || len(me_json) > info.pattern.rule.max_me_bytes {
				return false
			}
			box := member.presence_box
			if box == nil {
				return false
			}
			return ws_presence_update_entry(ws._loop, box.entry, ws_user_current(ws), string(me_json), false)
		}
	}
	return false
}

// ws_presence_conn_identified refreshes the user of every presence membership of one connection.
@(private)
ws_presence_conn_identified :: proc(view: ^Ws(u8), l: ^Ws_Loop, user_id: string) {
	if view == nil || l == nil {
		return
	}
	for member := view._topic_head; member != nil; {
		next := member.next
		if box := member.presence_box; box != nil {
			_ = ws_presence_update_entry(l, box.entry, user_id, "", true)
		}
		member = next
	}
}

// ws_presence_member_removed takes one membership out of its presence table and its part list.
@(private)
ws_presence_member_removed :: proc(member: ^Ws_Topic_Member, l: ^Ws_Loop) {
	if member == nil || member.presence_box == nil {
		return
	}
	box := member.presence_box
	member.presence_box = nil
	entry := box.entry
	info := box.info
	part := member.part
	pres := ws_presence_load(info)
	if box.state == .New || box.state == .Fresh {
		ws_presence_need_add(pres, -1)
	}
	ws_presence_entry_acquire(entry)
	old_rec: ^Ws_Presence_Record
	old_sent: ^Ws_Presence_Record
	removed := false
	was_changed := false
	sync.mutex_lock(&info.mutex)
	pres = ws_presence_load(info)
	if pres != nil {
		if idx, found := ws_presence_entry_index(pres, entry.id); found && pres.entries[idx] == entry {
			ordered_remove(&pres.entries, idx)
			removed = true
			if part != nil && part.pres_n > 0 {
				part.pres_n -= 1
			}
			was_changed = ws_presence_changed_drop(pres, entry)
			old_rec = entry.record
			entry.record = nil
			old_sent = entry.sent_rec
			entry.sent_rec = nil
			if old_sent != nil {
				if _, aerr := append(&pres.left, entry.id); aerr != nil {
					pres.resync = true
				}
			}
			pres.count_dirty = true
			if len(pres.entries) == 0 {
				// Nobody is left to tell. The state stays with the topic, so a join on another loop at this
				// moment finds it and ids never repeat.
				clear(&pres.changed)
				clear(&pres.left)
			}
		}
	}
	sync.mutex_unlock(&info.mutex)
	ws_presence_record_release(old_rec)
	ws_presence_record_release(old_sent)
	if removed {
		ws_presence_entry_release(entry)
	}
	if was_changed {
		ws_presence_entry_release(entry)
	}
	ws_presence_box_unlink(part, box)
	if l != nil {
		free(box, l.allocator)
	}
	ws_presence_entry_release(entry)
	if removed && l != nil {
		ws_presence_arm(info, l)
	}
	ws_presence_entry_release(entry)
}

// ws_presence_member_drain makes a waiting membership fresh again and arms its topic flush.
@(private)
ws_presence_member_drain :: proc(member: ^Ws_Topic_Member) {
	if member == nil || member.presence_box == nil || member.part == nil {
		return
	}
	box := member.presence_box
	if box.state != .Waiting {
		return
	}
	box.state = .Fresh
	info := box.info
	ws_presence_need_add(ws_presence_load(info), 1)
	ws_presence_arm(info, member.part.loop)
}

// ws_presence_members returns the members of a presence topic in id order, over all loops.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: nil for a topic without presence, an unknown topic, or out of memory.
// Memory: the slice and its texts belong to allocator; the caller frees them with the same allocator.
// Thread: any thread. Use: list := ono.ws_presence_members(&app, "room/7", alloc)
ws_presence_members :: proc(from: $P, topic: string, allocator: mem.Allocator) -> []Ws_Presence_Member {
	state := ws_state(from)
	if state == nil || allocator.procedure == nil {
		return nil
	}
	tree := ws_topic_tree_of(state)
	if sync.atomic_load_explicit(&tree.topic_patterns_n, .Relaxed) == 0 {
		return nil
	}
	pattern := ws_topic_pattern_find(tree, topic)
	if pattern == nil || !pattern.rule.presence {
		return nil
	}
	info, status := ws_topic_get(tree, topic, false)
	if info == nil || status != .Ok {
		return nil
	}
	defer ws_topic_holder_done(info)
	for {
		sync.mutex_lock(&info.mutex)
		pres := ws_presence_load(info)
		if pres == nil || len(pres.entries) == 0 {
			sync.mutex_unlock(&info.mutex)
			return nil
		}
		n := len(pres.entries)
		sync.mutex_unlock(&info.mutex)
		recs, rerr := make([]^Ws_Presence_Record, n, allocator)
		if rerr != nil {
			return nil
		}
		sync.mutex_lock(&info.mutex)
		pres_now := ws_presence_load(info)
		if pres_now != pres || len(pres_now.entries) > n {
			sync.mutex_unlock(&info.mutex)
			delete(recs, allocator)
			if pres_now == nil || len(pres_now.entries) == 0 {
				return nil
			}
			continue
		}
		k := len(pres_now.entries)
		for i in 0 ..< k {
			rec := pres_now.entries[i].record
			ws_presence_record_acquire(rec)
			recs[i] = rec
		}
		sync.mutex_unlock(&info.mutex)
		out, oerr := make([]Ws_Presence_Member, k, allocator)
		if oerr != nil {
			for i in 0 ..< k {
				ws_presence_record_release(recs[i])
			}
			delete(recs, allocator)
			return nil
		}
		failed_at := -1
		for i in 0 ..< k {
			out[i] = Ws_Presence_Member{id = recs[i].id}
			user_copy, uerr := strings.clone(recs[i].user, allocator)
			if uerr != nil {
				failed_at = i
				break
			}
			out[i].user = user_copy
			me_copy, merr := strings.clone(recs[i].me, allocator)
			if merr != nil {
				if len(out[i].user) > 0 {
					delete(out[i].user, allocator)
				}
				out[i].user = ""
				failed_at = i
				break
			}
			out[i].me = me_copy
		}
		for i in 0 ..< k {
			ws_presence_record_release(recs[i])
		}
		delete(recs, allocator)
		if failed_at >= 0 {
			ws_presence_members_free(out, failed_at, allocator)
			return nil
		}
		return out
	}
}

// ws_presence_members_free releases the first n members and the slice of one failed snapshot.
@(private)
ws_presence_members_free :: proc(out: []Ws_Presence_Member, n: int, allocator: mem.Allocator) {
	for i in 0 ..< n {
		if len(out[i].user) > 0 {
			delete(out[i].user, allocator)
		}
		if len(out[i].me) > 0 {
			delete(out[i].me, allocator)
		}
	}
	delete(out, allocator)
}

// ws_presence_loop_reset releases the armed flush timers a stopped loop still held.
@(private)
ws_presence_loop_reset :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	for l.presence_armed != nil {
		pres := l.presence_armed
		l.presence_armed = pres.wake_next
		pres.wake_next = nil
		if l.lp != nil && loop.timer_active(&pres.timer) {
			loop.timer_stop(l.lp, &pres.timer)
		}
		info := pres.info
		sync.mutex_lock(&info.mutex)
		if ws_presence_load(info) == pres {
			pres.timer_armed = false
			pres.pending = true
		}
		sync.mutex_unlock(&info.mutex)
		ws_topic_holder_done(info)
		ws_presence_pres_release(pres)
	}
}
