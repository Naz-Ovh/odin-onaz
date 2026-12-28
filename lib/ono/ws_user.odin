package ono

import "core:mem"
import "core:strings"
import "core:sync"

// WS_USER_ID_MAX_BYTES bounds one user id of ws_user_identify: 1 to this many bytes.
WS_USER_ID_MAX_BYTES :: 128

// WS_USER_SHARD_COUNT is the number of locked shards of the app user table.
@(private)
WS_USER_SHARD_COUNT :: 64

// WS_USER_SHARD_MASK selects the shard of one user id.
@(private)
WS_USER_SHARD_MASK :: WS_USER_SHARD_COUNT - 1

// Ws_User_Loop_Count is the connection count of one user on one loop, guarded by the shard lock.
@(private)
Ws_User_Loop_Count :: struct {
	loop:  ^Ws_Loop,
	count: int,
}

// Ws_User_Entry is one user of the app table: the key is owned once here and shared by pointer with
// every loop list and in-flight publication. refs counts the table registration holder plus one
// holder per in-flight publication; the last release frees the entry. total and loops are guarded
// by the shard lock; the key text never changes.
@(private)
Ws_User_Entry :: struct {
	key:       string,
	allocator: mem.Allocator,
	state:     ^Ws_App,
	shard:     int,
	refs:      int, // Atomic.
	total:     int,
	loops:     [dynamic]Ws_User_Loop_Count,
}

// Ws_User_Shard is one locked part of the app user table.
@(private)
Ws_User_Shard :: struct {
	mutex: sync.Mutex,
	users: map[string]^Ws_User_Entry,
}

// Ws_User_Table is the app user table, made at the first identify and freed at app destroy.
@(private)
Ws_User_Table :: struct {
	allocator: mem.Allocator,
	shards:    [WS_USER_SHARD_COUNT]Ws_User_Shard,
}

// Ws_User_Pub is one user publication in flight: one shared frame, one entry reference and one
// inline job per loop that held the user when the publication was copied.
@(private)
Ws_User_Pub :: struct {
	refs:      int,
	allocator: mem.Allocator,
	frame:     ^Ws_Frame_Data,
	entry:     ^Ws_User_Entry,
	jobs:      []Ws_Job,
	_block:    []u8,
}

// ws_user_hash is the FNV-1a hash of one user id, used to pick its shard.
@(private)
ws_user_hash :: #force_inline proc(user_id: string) -> u64 {
	h := u64(14695981039346656037)
	for i in 0 ..< len(user_id) {
		h ~= u64(user_id[i])
		h *= 1099511628211
	}
	return h
}

// ws_user_valid_id tells whether user_id fits the engine limit of one identified user.
@(private)
ws_user_valid_id :: #force_inline proc(user_id: string) -> bool {
	return len(user_id) >= 1 && len(user_id) <= WS_USER_ID_MAX_BYTES
}

// ws_users_load reads the user table of state from any thread. Acquire pairs with the Release store
// of ws_users_ensure, so a reader that sees the table also sees its fields.
@(private)
ws_users_load :: #force_inline proc "contextless" (state: ^Ws_App) -> ^Ws_User_Table {
	return sync.atomic_load_explicit(&state.users, .Acquire)
}

// ws_users_ensure returns the user table of state, making it on first use.
@(private, require_results)
ws_users_ensure :: proc(state: ^Ws_App) -> ^Ws_User_Table {
	if state == nil {
		return nil
	}
	if table := ws_users_load(state); table != nil {
		return table
	}
	sync.mutex_lock(&state.mutex)
	table := ws_users_load(state)
	if table == nil {
		fresh, ferr := new(Ws_User_Table, state.allocator)
		if ferr == nil && fresh != nil {
			fresh.allocator = state.allocator
			// Release publishes the finished table to the lock-free readers of ws_users_load.
			sync.atomic_store_explicit(&state.users, fresh, .Release)
			table = fresh
		}
	}
	sync.mutex_unlock(&state.mutex)
	return table
}

// ws_user_entry_acquire takes one reference of an entry. The caller holds a live reference already.
@(private)
ws_user_entry_acquire :: proc(entry: ^Ws_User_Entry) {
	if entry != nil {
		sync.atomic_add_explicit(&entry.refs, 1, .Relaxed)
	}
}

// ws_user_entry_release drops one reference, freeing the entry at the last one. Acq_Rel orders the
// freeing thread after every earlier reader of the entry.
@(private)
ws_user_entry_release :: proc(entry: ^Ws_User_Entry) {
	if entry == nil {
		return
	}
	left := sync.atomic_add_explicit(&entry.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	allocator := entry.allocator
	delete(entry.loops)
	if len(entry.key) > 0 {
		delete(entry.key, allocator)
	}
	free(entry, allocator)
}

// ws_user_entry_new makes one preallocated entry with its owned key, holding the registration
// reference. The caller owns it until the entry is inserted or freed here on failure.
@(private, require_results)
ws_user_entry_new :: proc(state: ^Ws_App, table: ^Ws_User_Table, user_id: string, shard: int) -> ^Ws_User_Entry {
	allocator := table.allocator
	key, kerr := strings.clone(user_id, allocator)
	if kerr != nil {
		return nil
	}
	entry, eerr := new(Ws_User_Entry, allocator)
	if eerr != nil || entry == nil {
		delete(key, allocator)
		return nil
	}
	loops := make([dynamic]Ws_User_Loop_Count, 0, 0, allocator)
	entry^ = Ws_User_Entry{
		key       = key,
		allocator = allocator,
		state     = state,
		shard     = shard,
		refs      = 1,
		loops     = loops,
	}
	return entry
}

// ws_user_loop_slot_locked finds the count slot of loop_ptr in entry, making it when make_slot.
// The caller holds the shard lock. A failed append leaves entry unchanged.
@(private)
ws_user_loop_slot_locked :: proc(entry: ^Ws_User_Entry, loop_ptr: ^Ws_Loop, make_slot: bool) -> (slot: ^Ws_User_Loop_Count, ok: bool) {
	for i in 0 ..< len(entry.loops) {
		if entry.loops[i].loop == loop_ptr {
			return &entry.loops[i], true
		}
	}
	if !make_slot {
		return nil, false
	}
	if _, aerr := append(&entry.loops, Ws_User_Loop_Count{loop = loop_ptr}); aerr != nil {
		return nil, false
	}
	return &entry.loops[len(entry.loops) - 1], true
}

// ws_user_app_incr raises the count of user_id on loop_ptr by one under its shard lock, refusing
// past limit (0 is no limit) in the same locked step. A fresh entry is preallocated outside the
// lock and inserted under it, so a lost race frees the spare and retries with the winner.
@(private, require_results)
ws_user_app_incr :: proc(state: ^Ws_App, user_id: string, loop_ptr: ^Ws_Loop, limit: int) -> (^Ws_User_Entry, bool) {
	table := ws_users_ensure(state)
	if table == nil || loop_ptr == nil || !ws_user_valid_id(user_id) {
		return nil, false
	}
	shard_index := int(ws_user_hash(user_id) & WS_USER_SHARD_MASK)
	shard := &table.shards[shard_index]
	prealloc: ^Ws_User_Entry
	for {
		sync.mutex_lock(&shard.mutex)
		if shard.users == nil {
			shard.users = make(map[string]^Ws_User_Entry, 0, table.allocator)
		}
		if entry := shard.users[user_id]; entry != nil {
			if limit > 0 && entry.total >= limit {
				sync.mutex_unlock(&shard.mutex)
				if prealloc != nil {
					ws_user_entry_release(prealloc)
				}
				return nil, false
			}
			slot, sok := ws_user_loop_slot_locked(entry, loop_ptr, true)
			if !sok {
				sync.mutex_unlock(&shard.mutex)
				if prealloc != nil {
					ws_user_entry_release(prealloc)
				}
				return nil, false
			}
			slot.count += 1
			entry.total += 1
			sync.mutex_unlock(&shard.mutex)
			if prealloc != nil {
				ws_user_entry_release(prealloc)
			}
			return entry, true
		}
		sync.mutex_unlock(&shard.mutex)
		if prealloc == nil {
			prealloc = ws_user_entry_new(state, table, user_id, shard_index)
			if prealloc == nil {
				return nil, false
			}
		}
		sync.mutex_lock(&shard.mutex)
		if existing := shard.users[user_id]; existing == nil {
			if shard.users == nil {
				shard.users = make(map[string]^Ws_User_Entry, 0, table.allocator)
			}
			shard.users[prealloc.key] = prealloc
			if shard.users[prealloc.key] != prealloc {
				sync.mutex_unlock(&shard.mutex)
				ws_user_entry_release(prealloc)
				return nil, false
			}
			slot, sok := ws_user_loop_slot_locked(prealloc, loop_ptr, true)
			if !sok {
				delete_key(&shard.users, prealloc.key)
				sync.mutex_unlock(&shard.mutex)
				ws_user_entry_release(prealloc)
				return nil, false
			}
			slot.count += 1
			prealloc.total += 1
			sync.mutex_unlock(&shard.mutex)
			return prealloc, true
		}
		sync.mutex_unlock(&shard.mutex)
	}
}

// ws_user_app_decr lowers the count of entry on loop_ptr by one under its shard lock. At zero the
// entry leaves the table and its registration reference is released after the unlock.
@(private)
ws_user_app_decr :: proc(entry: ^Ws_User_Entry, loop_ptr: ^Ws_Loop) {
	if entry == nil || entry.state == nil {
		return
	}
	table := ws_users_load(entry.state)
	if table == nil {
		return
	}
	shard := &table.shards[entry.shard]
	removed := false
	sync.mutex_lock(&shard.mutex)
	if entry.total > 0 {
		entry.total -= 1
	}
	if slot, ok := ws_user_loop_slot_locked(entry, loop_ptr, false); ok && slot.count > 0 {
		slot.count -= 1
	}
	if entry.total == 0 {
		if current := shard.users[entry.key]; current == entry {
			delete_key(&shard.users, entry.key)
			removed = true
		}
	}
	sync.mutex_unlock(&shard.mutex)
	if removed {
		ws_user_entry_release(entry)
	}
}

// ws_user_count returns the open connections of user_id on all loops of the app. The first
// argument may be the app, a connection of a handler, or the context of an HTTP handler.
// Thread: any thread. It allocates nothing and reads zero for an unknown user.
// Use: n := ono.ws_user_count(&app, "alice")
ws_user_count :: proc(from: $P, user_id: string) -> int {
	state := ws_state(from)
	if state == nil || !ws_user_valid_id(user_id) {
		return 0
	}
	table := ws_users_load(state)
	if table == nil {
		return 0
	}
	shard := &table.shards[int(ws_user_hash(user_id) & WS_USER_SHARD_MASK)]
	sync.mutex_lock(&shard.mutex)
	count := 0
	if entry := shard.users[user_id]; entry != nil {
		count = entry.total
	}
	sync.mutex_unlock(&shard.mutex)
	return count
}

// ws_user_pub_alloc makes one user publication with one inline job per loop in loops. It takes the
// entry reference the caller copied under the shard lock and one frame reference.
@(private, require_results)
ws_user_pub_alloc :: proc(state: ^Ws_App, entry: ^Ws_User_Entry, frame: ^Ws_Frame_Data, loops: []^Ws_Loop) -> ^Ws_User_Pub {
	if state == nil || entry == nil || frame == nil || len(loops) == 0 {
		return nil
	}
	jobs_off := ws_align_up(size_of(Ws_User_Pub), align_of(Ws_Job))
	total := jobs_off + len(loops) * size_of(Ws_Job)
	block, aerr := mem.alloc_bytes(total, align_of(Ws_User_Pub), state.allocator)
	if aerr != nil || len(block) == 0 {
		return nil
	}
	base := uintptr(raw_data(block))
	pub := cast(^Ws_User_Pub)(base)
	jobs := ([^]Ws_Job)(base + uintptr(jobs_off))[:len(loops)]
	ws_frame_acquire(frame)
	pub^ = Ws_User_Pub{
		refs      = 1,
		allocator = state.allocator,
		frame     = frame,
		entry     = entry,
		jobs      = jobs,
		_block    = block,
	}
	frame_bytes := len(frame.plain) + len(frame.compressed)
	for i in 0 ..< len(loops) {
		jobs[i] = Ws_Job{
			kind     = .User_Publish,
			inline   = true,
			loop     = loops[i],
			bytes    = ws_queue_frame_job_bytes(frame_bytes),
			pub      = rawptr(pub),
		}
	}
	return pub
}

// ws_user_pub_acquire takes one reference of a user publication.
@(private)
ws_user_pub_acquire :: proc(pub: ^Ws_User_Pub) {
	if pub != nil {
		sync.atomic_add_explicit(&pub.refs, 1, .Relaxed)
	}
}

// ws_user_pub_release drops one publication reference. Acq_Rel orders the last release after every
// loop that finished with the frame, and the entry reference falls with it.
@(private)
ws_user_pub_release :: proc(data: rawptr) {
	pub := cast(^Ws_User_Pub)data
	if pub == nil {
		return
	}
	left := sync.atomic_add_explicit(&pub.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	frame := pub.frame
	entry := pub.entry
	allocator := pub.allocator
	block := pub._block
	ws_frame_release(frame)
	ws_user_entry_release(entry)
	mem.free_bytes(block, allocator)
}

// ws_user_publish_data sends data to every connection of user_id: the shard lock is held only to
// copy the loops and take the entry reference, then one shared frame is queued for each loop. It
// returns false when nobody is connected or a loop refused its job, and never waits.
@(private)
ws_user_publish_data :: proc(state: ^Ws_App, user_id: string, kind: Ws_Kind, data: []u8) -> bool {
	if state == nil || !ws_user_valid_id(user_id) {
		return false
	}
	table := ws_users_load(state)
	if table == nil {
		return false
	}
	shard := &table.shards[int(ws_user_hash(user_id) & WS_USER_SHARD_MASK)]
	stack_loops: [WS_PUB_LOOP_SNAPSHOT]^Ws_Loop
	loops: []^Ws_Loop
	loops_owned := false
	entry: ^Ws_User_Entry
	sync.mutex_lock(&shard.mutex)
	found := shard.users[user_id]
	if found == nil || found.total == 0 {
		sync.mutex_unlock(&shard.mutex)
		return false
	}
	loop_n := 0
	for slot in found.loops {
		if slot.count > 0 && slot.loop != nil {
			loop_n += 1
		}
	}
	if loop_n == 0 {
		sync.mutex_unlock(&shard.mutex)
		return false
	}
	if loop_n <= len(stack_loops) {
		loops = stack_loops[:loop_n]
	} else {
		grown, gerr := make([]^Ws_Loop, loop_n, state.allocator)
		if gerr != nil {
			sync.mutex_unlock(&shard.mutex)
			return false
		}
		loops = grown
		loops_owned = true
	}
	at := 0
	for slot in found.loops {
		if slot.count > 0 && slot.loop != nil {
			loops[at] = slot.loop
			at += 1
		}
	}
	entry = found
	ws_user_entry_acquire(entry)
	sync.mutex_unlock(&shard.mutex)
	frame, fok := ws_frame_data_new(state, state.allocator, kind, data)
	if !fok {
		ws_user_entry_release(entry)
		if loops_owned {
			delete(loops, state.allocator)
		}
		return false
	}
	pub := ws_user_pub_alloc(state, entry, frame, loops)
	ws_frame_release(frame)
	if loops_owned {
		delete(loops, state.allocator)
	}
	if pub == nil {
		ws_user_entry_release(entry)
		return false
	}
	accepted := false
	refused := false
	for i in 0 ..< len(pub.jobs) {
		job := &pub.jobs[i]
		ws_user_pub_acquire(pub)
		if ws_loop_enqueue_publish_job(job.loop, job) {
			accepted = true
		} else {
			ws_user_pub_release(rawptr(pub))
			refused = true
			sync.atomic_add(&state.publish_refusals, 1)
		}
	}
	ws_user_pub_release(rawptr(pub))
	return accepted && !refused
}

// ws_user_publish sends data to every connection of user_id on all loops, encoded once by the caller.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: false when nobody is connected as user_id or a loop refused its job. It never waits.
// Memory: data is framed in this call; nothing of it is kept. Thread: any thread.
// Use: if !ono.ws_user_publish(&app, "alice", .Text, data) { ... }
ws_user_publish :: proc(from: $P, user_id: string, kind: Ws_Kind, data: []u8) -> bool {
	return ws_user_publish_data(ws_state(from), user_id, kind, data)
}

// ws_users_destroy frees every remaining entry and the user table of one app state. It runs at app
// destroy, after the loops stopped and dropped their publications.
@(private)
ws_users_destroy :: proc(state: ^Ws_App) {
	if state == nil {
		return
	}
	table := ws_users_load(state)
	if table == nil {
		return
	}
	sync.atomic_store_explicit(&state.users, nil, .Relaxed) // Every loop has stopped: no reader is left.
	for i in 0 ..< WS_USER_SHARD_COUNT {
		shard := &table.shards[i]
		for _, entry in shard.users {
			delete(entry.loops)
			if len(entry.key) > 0 {
				delete(entry.key, table.allocator)
			}
			free(entry, table.allocator)
		}
		delete(shard.users)
	}
	free(table, table.allocator)
}
