package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import wc "onaz:net/ws/codec"

// ws_room_history_reserve takes n bytes from the shared app history budget.
@(private)
ws_room_history_reserve :: proc(state: ^Ws_App, n: int, cap: int) -> bool {
	if state == nil || n <= 0 {
		return true
	}
	need := u64(n)
	limit := u64(cap)
	if cap <= 0 || need > limit {
		return false
	}
	for {
		cur := sync.atomic_load_explicit(&state.room_history_bytes, .Relaxed)
		if cur > limit - need {
			return false
		}
		_, ok := sync.atomic_compare_exchange_weak_explicit(
			&state.room_history_bytes, cur, cur + need, .Relaxed, .Relaxed,
		)
		if ok {
			return true
		}
	}
}

@(private)
ws_room_history_release :: proc(state: ^Ws_App, n: int) {
	if state != nil && n > 0 {
		sync.atomic_sub_explicit(&state.room_history_bytes, u64(n), .Relaxed)
	}
}

@(private)
ws_room_history_evict_oldest_locked :: proc(room: ^Ws_Room_Info) {
	if room == nil || len(room.entries) == 0 {
		return
	}
	old := room.entries[0]
	if len(old.text) > 0 {
		room.bytes -= len(old.text)
		ws_room_history_release(room.state, len(old.text))
		delete(old.text, room.allocator)
	}
	copy(room.entries[:len(room.entries) - 1], room.entries[1:])
	resize(&room.entries, len(room.entries) - 1)
}

// ws_room_history_add_locked appends one message and drops the oldest until the room and app
// byte limits and the count limit fit. A message that cannot fit in the app budget is not kept.
@(private)
ws_room_history_add_locked :: proc(room: ^Ws_Room_Info, text: string, seq: u64) {
	if room == nil || room.history_max <= 0 || len(text) > WS_ROOM_HISTORY_MAX_BYTES {
		return
	}
	n := len(text)
	for len(room.entries) > 0 && (len(room.entries) >= room.history_max ||
		room.bytes + n > WS_ROOM_HISTORY_MAX_BYTES) {
		ws_room_history_evict_oldest_locked(room)
	}
	if n > 0 {
		for !ws_room_history_reserve(room.state, n, room.max_history_bytes) {
			if len(room.entries) == 0 {
				return
			}
			ws_room_history_evict_oldest_locked(room)
		}
	}
	copied, cerr := strings.clone(text, room.allocator)
	if cerr != nil {
		ws_room_history_release(room.state, n)
		return
	}
	if _, err := append(&room.entries, Ws_Room_Entry{seq = seq, text = copied}); err != nil {
		delete(copied, room.allocator)
		ws_room_history_release(room.state, n)
		return
	}
	room.bytes += n
}

// ws_rooms_destroy frees every room and its history when the app ends.
@(private)
ws_rooms_destroy :: proc(state: ^Ws_App) {
	if state == nil {
		return
	}
	for _, room in state.rooms {
		ws_room_free(room)
	}
	delete(state.rooms)
	state.rooms = nil
	sync.atomic_store_explicit(&state.room_history_bytes, 0, .Relaxed)
}

@(private)
ws_room_free :: proc(room: ^Ws_Room_Info) {
	if room == nil {
		return
	}
	if room.bytes > 0 {
		ws_room_history_release(room.state, room.bytes)
	}
	for entry in room.entries {
		if len(entry.text) > 0 {
			delete(entry.text, room.allocator)
		}
	}
	delete(room.entries)
	if len(room.topic) > 0 {
		delete(room.topic, room.allocator)
	}
	free(room, room.allocator)
}

// ws_room_history_wire_bytes_locked returns the frame bytes of the history messages.
@(private)
ws_room_history_wire_bytes_locked :: proc(room: ^Ws_Room_Info) -> int {
	total := 0
	for entry in room.entries {
		total += wc.header_len_of(len(entry.text), false) + len(entry.text)
	}
	return total
}

// WS_ROOM_EVICT_SCAN_MIN_INTERVAL is the least time between two forced scans for empty rooms.
@(private)
WS_ROOM_EVICT_SCAN_MIN_INTERVAL :: time.Second

// ws_room_is_releasable reports whether room may be freed at once: no members, no holders and no
// in-flight publications. The caller holds state.rooms_mu, which guards holders.
@(private)
ws_room_is_releasable :: proc(room: ^Ws_Room_Info) -> bool {
	if room == nil || room.holders != 0 {
		return false
	}
	sync.mutex_lock(&room.mutex)
	defer sync.mutex_unlock(&room.mutex)
	return room.members == 0 && sync.atomic_load_explicit(&room.flights, .Acquire) == 0
}

// ws_rooms_evict_empty frees every releasable room at once, in any order, and records the scan
// time so a flood of new rooms scans at most once a second. The caller holds state.rooms_mu and
// gets it back held; the rooms are freed outside the lock.
@(private)
ws_rooms_evict_empty :: proc(state: ^Ws_App, now: time.Tick) {
	state.room_evict_scan = now
	state.room_evict_valid = true
	removed := make([dynamic]^Ws_Room_Info, 0, 0, state.allocator)
	for _, room in state.rooms {
		if ws_room_is_releasable(room) {
			if _, aerr := append(&removed, room); aerr != nil {
				continue
			}
		}
	}
	for room in removed {
		delete_key(&state.rooms, room.topic)
	}
	sync.mutex_unlock(&state.rooms_mu)
	for room in removed {
		ws_room_free(room)
	}
	delete(removed)
	sync.mutex_lock(&state.rooms_mu)
}

// ws_rooms_sweep frees empty rooms that stayed past keep_seconds. Runs from the loop sweep.
@(private)
ws_rooms_sweep :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	now := time.tick_now()
	for state in l.apps {
		ws_rooms_sweep_state(state, now, l.allocator)
	}
}

@(private)
ws_rooms_sweep_state :: proc(state: ^Ws_App, now: time.Tick, allocator: mem.Allocator) {
	if state == nil {
		return
	}
	// Zero capacity: the list allocates only when a room is freed, so an idle sweep allocates nothing.
	removed := make([dynamic]^Ws_Room_Info, 0, 0, allocator)
	sync.mutex_lock(&state.rooms_mu)
	for _, room in state.rooms {
		if room == nil {
			continue
		}
		sync.mutex_lock(&room.mutex)
		expired := room.members == 0 && room.holders == 0 && room.empty_valid &&
			room.keep_seconds > 0 && sync.atomic_load_explicit(&room.flights, .Acquire) == 0 &&
			time.tick_since(room.empty_since) >= time.Duration(room.keep_seconds) * time.Second
		sync.mutex_unlock(&room.mutex)
		if expired {
			if _, aerr := append(&removed, room); aerr != nil {
				continue
			}
		}
	}
	for room in removed {
		delete_key(&state.rooms, room.topic)
	}
	sync.mutex_unlock(&state.rooms_mu)
	for room in removed {
		ws_room_free(room)
	}
	delete(removed)
}
