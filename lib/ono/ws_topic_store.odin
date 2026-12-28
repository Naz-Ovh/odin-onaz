package ono

import "core:strings"
import "core:sync"
import "core:time"

// ws_topic_entry_free releases one history entry that the caller owns or copies.
@(private)
ws_topic_entry_free :: proc(info: ^Ws_Topic_Info, entry: ^Ws_Topic_Entry) {
	if info == nil || entry == nil {
		return
	}
	if entry.frame != nil {
		ws_frame_release(entry.frame)
		entry.frame = nil
	}
	if len(entry.key) > 0 {
		delete(entry.key, info.allocator)
		entry.key = ""
	}
}

// ws_topic_ring_oldest returns the oldest kept entry. The caller holds the topic mutex and the ring is non-empty.
@(private)
ws_topic_ring_oldest :: #force_inline proc(info: ^Ws_Topic_Info) -> ^Ws_Topic_Entry {
	return &info.ring[info.ring_head]
}

// ws_topic_history_evict_front_locked drops the oldest kept message in constant time. The caller holds the topic mutex.
@(private)
ws_topic_history_evict_front_locked :: proc(info: ^Ws_Topic_Info) {
	if info == nil || info.ring_len == 0 {
		return
	}
	oldest := ws_topic_ring_oldest(info)
	entry := oldest^
	ws_topic_entry_free(info, &entry)
	if entry.bytes > 0 {
		info.bytes -= entry.bytes
		if info.bytes < 0 {
			info.bytes = 0
		}
	}
	oldest^ = Ws_Topic_Entry{}
	info.ring_head += 1
	if info.ring_head >= len(info.ring) {
		info.ring_head = 0
	}
	info.ring_len -= 1
	if info.ring_len == 0 {
		info.ring_head = 0
	}
}

// ws_topic_history_age_locked drops kept messages older than the rule age limit. The caller holds the topic mutex.
@(private)
ws_topic_history_age_locked :: proc(info: ^Ws_Topic_Info, now: time.Tick) {
	if info == nil || info.pattern.rule.history_seconds <= 0 || info.ring_len == 0 {
		return
	}
	limit := time.Duration(info.pattern.rule.history_seconds) * time.Second
	for info.ring_len > 0 && time.tick_since(ws_topic_ring_oldest(info).tick) >= limit {
		ws_topic_history_evict_front_locked(info)
	}
	_ = now
}

// ws_topic_ring_reserve_locked grows the history ring geometrically until one more entry fits. The caller holds the topic mutex.
@(private)
ws_topic_ring_reserve_locked :: proc(info: ^Ws_Topic_Info) -> bool {
	if info == nil {
		return false
	}
	if info.ring_len < len(info.ring) {
		return true
	}
	cap_max := info.pattern.rule.history
	if cap_max <= 0 {
		return false
	}
	new_cap := len(info.ring) * 2
	if new_cap < 8 {
		new_cap = 8
	}
	if new_cap > cap_max {
		new_cap = cap_max
	}
	if new_cap < info.ring_len + 1 {
		new_cap = info.ring_len + 1
	}
	if new_cap <= len(info.ring) {
		return false
	}
	grown, aerr := make([]Ws_Topic_Entry, new_cap, info.allocator)
	if aerr != nil {
		return false
	}
	for i in 0 ..< info.ring_len {
		grown[i] = info.ring[(info.ring_head + i) % len(info.ring)]
	}
	if len(info.ring) > 0 {
		delete(info.ring, info.allocator)
	}
	info.ring = grown
	info.ring_head = 0
	return true
}

// ws_topic_history_add_locked keeps one message and drops the oldest until the count, byte and age limits fit.
@(private)
ws_topic_history_add_locked :: proc(info: ^Ws_Topic_Info, seq: u64, frame: ^Ws_Frame_Data, key: string, payload_bytes: int) {
	if info == nil || frame == nil || info.pattern.rule.history <= 0 {
		return
	}
	ws_topic_history_age_locked(info, time.tick_now())
	byte_limit := info.pattern.rule.history_bytes
	if payload_bytes > byte_limit {
		for info.ring_len > 0 {
			ws_topic_history_evict_front_locked(info)
		}
	} else {
		for info.ring_len > 0 && (info.ring_len >= info.pattern.rule.history ||
			info.bytes + payload_bytes > byte_limit) {
			ws_topic_history_evict_front_locked(info)
		}
	}
	key_copy := ""
	if len(key) > 0 {
		cloned, kerr := strings.clone(key, info.allocator)
		if kerr != nil {
			ws_topic_history_age_locked(info, time.tick_now())
			return
		}
		key_copy = cloned
	}
	if !ws_topic_ring_reserve_locked(info) {
		if len(key_copy) > 0 {
			delete(key_copy, info.allocator)
		}
		return
	}
	ws_frame_acquire(frame)
	at := (info.ring_head + info.ring_len) % len(info.ring)
	info.ring[at] = Ws_Topic_Entry{seq = seq, frame = frame, key = key_copy, tick = time.tick_now(), bytes = payload_bytes}
	info.ring_len += 1
	info.bytes += payload_bytes
}

// ws_topic_expired_locked tells whether an empty topic may start over or be swept. The caller holds the topic mutex.
@(private)
ws_topic_expired_locked :: proc(info: ^Ws_Topic_Info, now: time.Tick) -> bool {
	if info == nil || info.members > 0 || !info.empty_valid {
		return false
	}
	keep := ws_topic_keep_seconds(info.pattern)
	if keep <= 0 {
		return false
	}
	return time.tick_since(info.empty_since) >= time.Duration(keep) * time.Second
}

// ws_topic_reset_locked starts an expired empty topic over at a fresh number above every number given before. The caller holds the topic mutex.
@(private)
ws_topic_reset_locked :: proc(info: ^Ws_Topic_Info) {
	if info == nil {
		return
	}
	for info.ring_len > 0 {
		ws_topic_history_evict_front_locked(info)
	}
	info.bytes = 0
	for part in info.parts {
		for refused in part.refused {
			r := refused
			if r.frame != nil {
				ws_frame_release(r.frame)
			}
			if len(r.key) > 0 {
				delete(r.key, info.allocator)
			}
		}
		clear(&part.refused)
		part.newest_join_at = 0
	}
	base := ws_topic_now_us()
	if base <= info.seq {
		base = info.seq + 1
	}
	if base > WS_TOPIC_SEQ_MAX {
		base = WS_TOPIC_SEQ_MAX
	}
	info.base_seq = base
	info.seq = base - 1
	info.empty_since = time.tick_now()
	info.empty_valid = true
}

// ws_topic_touch_empty_locked records the moment a topic became empty. The caller holds the topic mutex.
@(private)
ws_topic_touch_empty_locked :: proc(info: ^Ws_Topic_Info) {
	if info != nil && info.members == 0 {
		info.empty_since = time.tick_now()
		info.empty_valid = true
	}
}

// ws_topic_part_find_locked returns the part of loop, or nil. The caller holds the topic mutex.
@(private)
ws_topic_part_find_locked :: proc(info: ^Ws_Topic_Info, loop_ptr: ^Ws_Loop) -> ^Ws_Topic_Part {
	if info == nil {
		return nil
	}
	for part in info.parts {
		if part.loop == loop_ptr {
			return part
		}
	}
	return nil
}

// ws_topic_part_ensure_locked returns the part of loop, making it when absent. The caller holds the topic mutex.
@(private)
ws_topic_part_ensure_locked :: proc(info: ^Ws_Topic_Info, loop_ptr: ^Ws_Loop) -> ^Ws_Topic_Part {
	if info == nil || loop_ptr == nil {
		return nil
	}
	if part := ws_topic_part_find_locked(info, loop_ptr); part != nil {
		return part
	}
	part, perr := new(Ws_Topic_Part, info.allocator)
	if perr != nil || part == nil {
		return nil
	}
	part^ = Ws_Topic_Part{
		info    = info,
		loop    = loop_ptr,
		refused = make([dynamic]Ws_Topic_Refused, 0, 0, info.allocator),
	}
	if _, aerr := append(&info.parts, part); aerr != nil {
		delete(part.refused)
		free(part, info.allocator)
		return nil
	}
	return part
}

// ws_topic_refused_shift_out removes the entry at idx keeping the order of the rest and returns it for the caller to release.
@(private)
ws_topic_refused_shift_out :: proc(part: ^Ws_Topic_Part, idx: int) -> Ws_Topic_Refused {
	removed := part.refused[idx]
	for i in idx + 1 ..< len(part.refused) {
		part.refused[i - 1] = part.refused[i]
	}
	part.refused[len(part.refused) - 1] = {}
	resize(&part.refused, len(part.refused) - 1)
	return removed
}

// ws_topic_part_flight_drop drops the flight held for one entry of a loop refused-parts list; callers use part last here.
@(private)
ws_topic_part_flight_drop :: proc(part: ^Ws_Topic_Part) {
	info := part.info
	sync.atomic_add_explicit(&info.flights, -1, .Acq_Rel)
}

// ws_topic_record_refused_locked keeps one refused publication for the part of its loop. The caller holds the topic mutex.
@(private)
ws_topic_record_refused_locked :: proc(info: ^Ws_Topic_Info, loop_ptr: ^Ws_Loop, seq: u64, key: string, frame: ^Ws_Frame_Data) {
	if info == nil || loop_ptr == nil || frame == nil {
		return
	}
	part := ws_topic_part_find_locked(info, loop_ptr)
	if part == nil {
		return
	}
	recorded := false
	if info.pattern.rule.slow == .Newest {
		found := -1
		for existing, idx in part.refused {
			if existing.frame != nil && existing.key == key {
				found = idx
				break
			}
		}
		if found >= 0 {
			key_copy := ""
			if len(key) > 0 {
				cloned, kerr := strings.clone(key, info.allocator)
				if kerr != nil {
					return
				}
				key_copy = cloned
			}
			old := ws_topic_refused_shift_out(part, found)
			ws_frame_release(old.frame)
			if len(old.key) > 0 {
				delete(old.key, info.allocator)
			}
			ws_frame_acquire(frame)
			if _, aerr := append(&part.refused, Ws_Topic_Refused{seq = seq, last_seq = seq, key = key_copy, frame = frame}); aerr != nil {
				ws_frame_release(frame)
				if len(key_copy) > 0 {
					delete(key_copy, info.allocator)
				}
				return
			}
			recorded = true
		} else if len(part.refused) >= WS_TOPIC_PENDING_MAX_KEYS {
			evicted := ws_topic_refused_shift_out(part, 0)
			ws_frame_release(evicted.frame)
			if len(evicted.key) > 0 {
				delete(evicted.key, info.allocator)
			}
		}
	}
	if !recorded {
		if info.pattern.rule.slow != .Newest {
			last_idx := len(part.refused) - 1
			if last_idx >= 0 && part.refused[last_idx].frame == nil &&
				part.refused[last_idx].last_seq + 1 == seq {
				part.refused[last_idx].last_seq = seq
			} else if _, aerr := append(&part.refused, Ws_Topic_Refused{seq = seq, last_seq = seq}); aerr != nil {
				return
			}
		} else {
			entry := Ws_Topic_Refused{seq = seq, last_seq = seq}
			if len(key) > 0 {
				cloned, kerr := strings.clone(key, info.allocator)
				if kerr != nil {
					return
				}
				entry.key = cloned
			}
			ws_frame_acquire(frame)
			entry.frame = frame
			if _, aerr := append(&part.refused, entry); aerr != nil {
				ws_frame_release(entry.frame)
				if len(entry.key) > 0 {
					delete(entry.key, info.allocator)
				}
				return
			}
		}
	}
	sync.mutex_lock(&loop_ptr.mutex)
	if !part.refused_queued {
		if _, aerr := append(&loop_ptr.topic_refused_parts, part); aerr == nil {
			part.refused_queued = true
			sync.atomic_add_explicit(&info.flights, 1, .Acq_Rel)
			sync.atomic_store_explicit(&loop_ptr.topic_refused_dirty, 1, .Release)
		}
	}
	sync.mutex_unlock(&loop_ptr.mutex)
}

// ws_topic_apply_refused applies refused publications older than upto_seq to the members of one part. Loop thread only.
@(private)
ws_topic_apply_refused :: proc(part: ^Ws_Topic_Part, upto_seq: u64) {
	if part == nil {
		return
	}
	info := part.info
	sync.mutex_lock(&info.mutex)
	if len(part.refused) == 0 {
		sync.mutex_unlock(&info.mutex)
		return
	}
	entries := part.refused
	part.refused = make([dynamic]Ws_Topic_Refused, 0, 0, info.allocator)
	sync.mutex_unlock(&info.mutex)
	split := 0
	for split < len(entries) && entries[split].seq < upto_seq {
		split += 1
	}
	rule := info.pattern.rule.slow
	rest_prefix: Ws_Topic_Refused
	has_prefix := false
	if rule != .Newest && split > 0 && entries[split - 1].last_seq >= upto_seq {
		rest_prefix = Ws_Topic_Refused{seq = upto_seq, last_seq = entries[split - 1].last_seq}
		entries[split - 1].last_seq = upto_seq - 1
		has_prefix = true
	}
	rest := make([dynamic]Ws_Topic_Refused, 0, 0, info.allocator)
	rest_failed := -1
	if has_prefix {
		if _, aerr := append(&rest, rest_prefix); aerr != nil {
			rest_failed = split
		}
	}
	if rest_failed < 0 {
		for i in split ..< len(entries) {
			if _, aerr := append(&rest, entries[i]); aerr != nil {
				rest_failed = i
				break
			}
		}
	}
	if rest_failed >= 0 {
		for i in rest_failed ..< len(entries) {
			entry := entries[i]
			if entry.frame != nil {
				ws_frame_release(entry.frame)
			}
			if len(entry.key) > 0 {
				delete(entry.key, info.allocator)
			}
		}
	}
	for slot in part.loop.slots {
		if !slot.active || slot.conn == nil || slot.conn.user_data == nil {
			continue
		}
		ws_view := cast(^Ws(u8))slot.conn.user_data
		member := ws_topic_member_find_in_conn(ws_view._topic_head, part)
		if member == nil {
			continue
		}
		if rule == .Newest {
			for refused in entries[:split] {
				if refused.seq < info.base_seq {
					continue
				}
				if refused.seq - info.base_seq + 1 <= u64(member.joined_at) {
					continue
				}
				if refused.frame != nil {
					ws_topic_pending_insert(member, refused.key, refused.frame, refused.seq)
				} else {
					ws_topic_record_missed(member, refused.seq, 1, false)
				}
			}
		} else {
			for refused in entries[:split] {
				if refused.last_seq < info.base_seq {
					continue
				}
				first_at := max(refused.seq, info.base_seq) - info.base_seq + 1
				last_at := refused.last_seq - info.base_seq + 1
				joined := u64(member.joined_at)
				if last_at <= joined {
					continue
				}
				count := last_at - max(first_at, joined + 1) + 1
				switch rule {
				case .Close:
					ws_topic_member_close_mark(member)
				case .Drop:
					if count > u64(max(u32)) {
						count = u64(max(u32))
					}
					ws_topic_record_missed(member, refused.last_seq, u32(count), false)
				case .Newest:
					ws_topic_record_missed(member, refused.last_seq, 1, false)
				}
			}
		}
	}
	for refused in entries[:split] {
		if refused.frame != nil {
			ws_frame_release(refused.frame)
		}
		if len(refused.key) > 0 {
			delete(refused.key, info.allocator)
		}
	}
	delete(entries)
	if len(rest) > 0 {
		sync.mutex_lock(&info.mutex)
		current := part.refused
		merged := rest
		for idx in 0 ..< len(current) {
			entry := current[idx]
			if entry.frame == nil && len(merged) > 0 && merged[len(merged) - 1].frame == nil &&
				merged[len(merged) - 1].last_seq + 1 == entry.seq {
				merged[len(merged) - 1].last_seq = entry.last_seq
				continue
			}
			if _, aerr := append(&merged, entry); aerr != nil {
				for j in idx ..< len(current) {
					dropped := current[j]
					if dropped.frame != nil {
						ws_frame_release(dropped.frame)
					}
					if len(dropped.key) > 0 {
						delete(dropped.key, info.allocator)
					}
				}
				break
			}
		}
		delete(current)
		part.refused = merged
		sync.mutex_unlock(&info.mutex)
	} else {
		delete(rest)
	}
}

// ws_topic_info_free releases one topic and everything it holds. No thread may use it any more.
@(private)
ws_topic_info_free :: proc(info: ^Ws_Topic_Info) {
	if info == nil {
		return
	}
	for info.ring_len > 0 {
		ws_topic_history_evict_front_locked(info)
	}
	if len(info.ring) > 0 {
		delete(info.ring, info.allocator)
	}
	if pres := ws_presence_load(info); pres != nil {
		ws_presence_store(info, nil)
		ws_presence_pres_release(pres)
	}
	for part in info.parts {
		for refused in part.refused {
			r := refused
			if r.frame != nil {
				ws_frame_release(r.frame)
			}
			if len(r.key) > 0 {
				delete(r.key, info.allocator)
			}
		}
		delete(part.refused)
		free(part, info.allocator)
	}
	delete(info.parts)
	if len(info.name) > 0 {
		delete(info.name, info.allocator)
	}
	free(info, info.allocator)
}

// ws_topics_destroy frees every ruled topic and pattern of one app state.
@(private)
ws_topics_destroy :: proc(state: ^Ws_App) {
	if state == nil {
		return
	}
	for _, info in state.topics {
		ws_topic_info_free(info)
	}
	delete(state.topics)
	state.topics = nil
	for pat in state.topic_patterns {
		if len(pat.text) > 0 {
			delete(pat.text, state.allocator)
		}
		free(pat, state.allocator)
	}
	delete(state.topic_patterns)
	state.topic_patterns = nil
	delete(state.topic_patterns_all)
	state.topic_patterns_all = nil
}

