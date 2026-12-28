package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import "onaz:net/loop"

// Ws_Space_Rec_Kind is the kind of one record in an outbox buffer.
@(private)
Ws_Space_Rec_Kind :: enum u8 {
	Msg,
	Join,
	Leave,
	Send_All,
	Send_One,
	Close_Member,
	Close_Part,
}

// Ws_Space_Record is the fixed head of one outbox record; inline bytes follow it for Msg and Close.
@(private)
Ws_Space_Record :: struct {
	kind:     Ws_Space_Rec_Kind,
	msg_kind: Ws_Kind,
	code:     u16,
	len:      u32, // Inline bytes after this record.
	before:   u64, // next_id at send time; members with this id or higher skip the record.
	except:   u64, // Send_All only: the one member to skip, 0 for none.
	pend_next: i32, // Send_All only during a batch run: next pending record offset + 1 in words, 0 for none.
	skippable: bool, // Send_All/Send_One only: a slow member misses this message instead of the slow rule.
	space:    ^Ws_Space,
	member:   ^Ws_Space_Member,
	part:     ^Ws_Space_Part,
	frame:    ^Ws_Frame_Data,
}

// Ws_Space_Outbox collects the records of one loop for one target loop in one contiguous buffer.
// One box per peer loop is kept for good; only its buffer is handed over and given back.
@(private)
Ws_Space_Outbox :: struct {
	target:  ^Ws_Loop,
	buf:     [dynamic]u64, // Records in words, so every record header is 8-byte aligned.
	last_words: int, // Words of the last batch; a fresh buffer starts this large.
	bytes:   int, // Counted bytes, frame bytes included; leaves and closes pass the limit.
	blocked: bool, // A handover failed; the retry timer or the next turn tries again.
}

// Ws_Space_Batch is one handed-over outbox buffer with its job inline, in one allocation.
@(private)
Ws_Space_Batch :: struct {
	job:       Ws_Job,
	allocator: mem.Allocator,
	source:    ^Ws_Loop,
	buf:       [dynamic]u64,
}

// Ws_Space_Call is one space_call job for an owner loop.
@(private)
Ws_Space_Call :: struct {
	allocator: mem.Allocator,
	space:     ^Ws_Space,
	run:       rawptr,
	data:      rawptr,
}

// Internal: the per-loop state of one space route on its owner loop.
Ws_Space_Owner_Route :: struct {
	route:         ^Ws_Space_Route,
	owner_loop:    ^Ws_Loop,
	tick_timer:    loop.Timer,
	tick_head:     ^Ws_Space,
	tick_walk:     ^Ws_Space,
	all_head:      ^Ws_Space,
	next_tick:     time.Tick,
	idle_head:     ^Ws_Space, // FIFO queue of empty spaces of this route.
	idle_tail:     ^Ws_Space,
	idle_timer:    loop.Timer,
	scratch:       Req_Arena,
	scratch_ready: bool,
}

// Internal: the per-loop space state, made at the first space join of a loop.
Ws_Loop_Spaces :: struct {
	lp:            ^loop.Loop, // The loop of this state; kept because stop nils Ws_Loop.lp before the reset.
	routes:        [dynamic]^Ws_Space_Owner_Route,
	outboxes:      [dynamic]^Ws_Space_Outbox,
	parts:         map[^Ws_Space]^Ws_Space_Part, // Parts of this loop, by space; that loop only.
	leaves_head:   ^Ws_Space_Member, // Leaves that fit no outbox yet; that loop only.
	leaves_tail:   ^Ws_Space_Member,
	leaves_blocked: bool, // A fallback leave failed this turn; the next turn retries.
	retry_timer:   loop.Timer, // Wakes this loop to retry blocked handovers; data is the Ws_Loop.
}

// Ws_Space_Shard is one locked part of the app space registry.
@(private)
Ws_Space_Shard :: struct {
	mutex:  sync.Mutex,
	spaces: map[string]^Ws_Space,
}

// Internal: the app space table, made at the first space route.
Ws_Space_Registry :: struct {
	allocator: mem.Allocator,
	shards:    [WS_SPACE_SHARD_COUNT]Ws_Space_Shard,
}

// ws_space_hash is the FNV-1a hash of one space key, used to pick its shard.
@(private)
ws_space_hash :: #force_inline proc(key: string) -> u64 {
	h := u64(14695981039346656037)
	for i in 0 ..< len(key) {
		h ~= u64(key[i])
		h *= 1099511628211
	}
	return h
}

// ws_space_registry_load reads the registry of state. Acquire pairs with the Release store of
// ws_space_registry_ensure, so a reader that sees the table also sees its fields.
@(private)
ws_space_registry_load :: #force_inline proc(state: ^Ws_App) -> ^Ws_Space_Registry {
	return sync.atomic_load_explicit(&state.space_registry, .Acquire)
}

// ws_space_registry_ensure returns the registry of state, making it on first use.
@(private, require_results)
ws_space_registry_ensure :: proc(state: ^Ws_App) -> ^Ws_Space_Registry {
	if state == nil {
		return nil
	}
	if table := ws_space_registry_load(state); table != nil {
		return table
	}
	sync.mutex_lock(&state.mutex)
	table := ws_space_registry_load(state)
	if table == nil {
		fresh, ferr := new(Ws_Space_Registry, state.allocator)
		if ferr == nil && fresh != nil {
			fresh.allocator = state.allocator
			// Release publishes the finished registry to the lock-free readers above.
			sync.atomic_store_explicit(&state.space_registry, fresh, .Release)
			table = fresh
		}
	}
	sync.mutex_unlock(&state.mutex)
	return table
}

// ws_space_acquire takes one reference of a space. The caller holds a live reference already.
@(private)
ws_space_acquire :: #force_inline proc(sp: ^Ws_Space) {
	sync.atomic_add_explicit(&sp.refs, 1, .Relaxed)
}

// ws_space_release drops one reference, freeing the space at the last one. Acq_Rel orders the
// freeing thread after every earlier reader of the space.
@(private)
ws_space_release :: proc(sp: ^Ws_Space) {
	if sync.atomic_add_explicit(&sp.refs, -1, .Acq_Rel) != 1 {
		return
	}
	route := sp.route
	alloc := sp.allocator
	key := sp.key
	params := sp.params
	live := sp.live
	if route.free_live != nil && live != nil {
		route.free_live(live, alloc)
	}
	for param in params {
		if len(param.key) > 0 {
			delete(param.key, alloc)
		}
		if len(param.value) > 0 {
			delete(param.value, alloc)
		}
	}
	if len(params) > 0 {
		delete(params, alloc)
	}
	delete(sp.members)
	delete(sp.parts)
	if len(key) > 0 {
		delete(key, alloc)
	}
	free(sp, alloc)
}

// ws_space_ended_t tells whether the owner marked the space as ending.
@(private)
ws_space_ended_t :: #force_inline proc(sp: ^Ws_Space) -> bool {
	// Acquire pairs with the Release store that marks the end, so a reader that sees the end
	// also sees everything the owner wrote before it, and a live read keeps the older fields.
	return sync.atomic_load_explicit(&sp.ended, .Acquire) != 0
}

// ws_space_member_acquire takes one reference of a member.
@(private)
ws_space_member_acquire :: #force_inline proc(m: ^Ws_Space_Member) {
	sync.atomic_add_explicit(&m.refs, 1, .Relaxed)
}

// ws_space_member_release drops one reference, freeing the member at the last one.
@(private)
ws_space_member_release :: proc(m: ^Ws_Space_Member) {
	if sync.atomic_add_explicit(&m.refs, -1, .Acq_Rel) != 1 {
		return
	}
	route := m.route
	alloc := m.allocator
	sp := m.space
	part := m.part
	user := m.user
	route.destroy_member(route.data, rawptr(m), alloc)
	if len(user) > 0 {
		delete(user, alloc)
	}
	free(m, alloc)
	if part != nil {
		ws_space_part_release(part)
	}
	if sp != nil {
		ws_space_release(sp)
	}
}

// ws_space_member_id_load reads the id of a member. Relaxed is enough: the owner stores the id
// before the open callback, and the member loop only reads it for records handed over through
// the job queue lock after that, which publishes the store (the atomic only keeps the plain
// typed read of the same field from racing the store formally).
@(private)
ws_space_member_id_load :: #force_inline proc(m: ^Ws_Space_Member) -> u64 {
	return sync.atomic_load_explicit(&m.mid, .Relaxed)
}

// ws_space_member_id_store writes the id of a member with a Relaxed store; see the load.
@(private)
ws_space_member_id_store :: #force_inline proc(m: ^Ws_Space_Member, id: u64) {
	sync.atomic_store_explicit(&m.mid, id, .Relaxed)
}

// ws_space_member_flag tells whether one member flag is set.
@(private)
ws_space_member_flag :: #force_inline proc(m: ^Ws_Space_Member, flag: u32) -> bool {
	// Acquire pairs with the Acq_Rel or that set the flag on another loop.
	return sync.atomic_load_explicit(&m.state, .Acquire) & flag != 0
}

// ws_space_member_mark sets one member flag for readers on other loops.
@(private)
ws_space_member_mark :: #force_inline proc(m: ^Ws_Space_Member, flag: u32) {
	// Acq_Rel publishes the writes before the flag with it.
	_ = sync.atomic_or_explicit(&m.state, flag, .Acq_Rel)
}

// ws_space_part_acquire takes one reference of a part.
@(private)
ws_space_part_acquire :: #force_inline proc(part: ^Ws_Space_Part) {
	sync.atomic_add_explicit(&part.refs, 1, .Relaxed)
}

// ws_space_part_release drops one reference, freeing the part at the last one.
@(private)
ws_space_part_release :: proc(part: ^Ws_Space_Part) {
	if sync.atomic_add_explicit(&part.refs, -1, .Acq_Rel) != 1 {
		return
	}
	sp := part.space
	free(part, sp.allocator)
	ws_space_release(sp)
}

// ws_space_registry_lookup returns the space of key with one reference taken, or nil.
@(private)
ws_space_registry_lookup :: proc(state: ^Ws_App, key: string) -> ^Ws_Space {
	table := ws_space_registry_load(state)
	if table == nil {
		return nil
	}
	shard := &table.shards[int(ws_space_hash(key) & WS_SPACE_SHARD_MASK)]
	sync.mutex_lock(&shard.mutex)
	sp := shard.spaces[key]
	if sp != nil {
		ws_space_acquire(sp)
	}
	sync.mutex_unlock(&shard.mutex)
	return sp
}

// Ws_Space_Claim_Result is the outcome of claiming a new space in the registry.
@(private)
Ws_Space_Claim_Result :: enum u8 {
	Claimed,
	Exists,
	Full,
	Out_Of_Memory,
}

// ws_space_registry_claim inserts a fresh space, or returns the existing one with a reference.
@(private)
ws_space_registry_claim :: proc(sp: ^Ws_Space) -> (existing: ^Ws_Space, result: Ws_Space_Claim_Result) {
	table := ws_space_registry_load(sp.route.state)
	if table == nil {
		return nil, .Out_Of_Memory
	}
	shard := &table.shards[sp.shard]
	sync.mutex_lock(&shard.mutex)
	defer sync.mutex_unlock(&shard.mutex)
	if shard.spaces == nil {
		shard.spaces = make(map[string]^Ws_Space, 0, table.allocator)
	}
	if found := shard.spaces[sp.key]; found != nil {
		ws_space_acquire(found)
		return found, .Exists
	}
	route := sp.route
	now_alive := sync.atomic_add_explicit(&route.alive, 1, .Acq_Rel)
	if now_alive >= u32(route.max_spaces) {
		sync.atomic_add_explicit(&route.alive, ~u32(0), .Acq_Rel)
		return nil, .Full
	}
	ws_space_acquire(sp)
	shard.spaces[sp.key] = sp
	if shard.spaces[sp.key] != sp {
		sync.atomic_add_explicit(&route.alive, ~u32(0), .Acq_Rel)
		ws_space_release(sp)
		return nil, .Out_Of_Memory
	}
	return sp, .Claimed
}

// ws_space_registry_remove takes a space out of the registry and drops the registry reference.
@(private)
ws_space_registry_remove :: proc(sp: ^Ws_Space) {
	table := ws_space_registry_load(sp.route.state)
	if table == nil {
		return
	}
	removed := false
	shard := &table.shards[sp.shard]
	sync.mutex_lock(&shard.mutex)
	if shard.spaces[sp.key] == sp {
		delete_key(&shard.spaces, sp.key)
		removed = true
	}
	sync.mutex_unlock(&shard.mutex)
	if removed {
		sync.atomic_add_explicit(&sp.route.alive, ~u32(0), .Acq_Rel)
		ws_space_release(sp)
	}
}

// ws_space_registry_destroy frees the registry of one app state at app destroy.
@(private)
ws_space_registry_destroy :: proc(state: ^Ws_App) {
	table := ws_space_registry_load(state)
	if table == nil {
		return
	}
	// Every loop has stopped: no reader is left, so the plain store is enough here.
	sync.atomic_store_explicit(&state.space_registry, nil, .Relaxed)
	for i in 0 ..< WS_SPACE_SHARD_COUNT {
		delete(table.shards[i].spaces)
	}
	free(table, table.allocator)
}

// Internal: returns the decoded path parameter of the space, through realtime.space_param.
// Fails: ("", false) when the space has no such parameter.
// Memory: owned by the space; valid while it lives. Use: realtime.space_param(sp, "id")
ws_space_param :: proc(sp: ^Ws_Space, name: string) -> (string, bool) {
	for param in sp.params {
		if param.key == name {
			return param.value, true
		}
	}
	return "", false
}

// Internal: returns the member views of the owner array, for realtime.Live_Space.members.
// Thread: owner loop only, inside a callback.
ws_space_members_slice :: proc(sp: ^Ws_Space) -> []^Ws_Space_Member {
	return sp.members[:]
}

// ws_space_clone_params copies the params of ws_view into owned clones with alloc.
@(private)
ws_space_clone_params :: proc(ws_view: ^Ws(u8), alloc: mem.Allocator) -> ([]Param, bool) {
	count := len(ws_view._params)
	if count == 0 {
		return nil, true
	}
	params, err := make([]Param, count, alloc)
	if err != nil {
		return nil, false
	}
	for i in 0 ..< count {
		src := ws_view._params[i]
		key, kerr := strings.clone(src.key, alloc)
		if kerr != nil {
			ws_space_free_params(params, alloc, i)
			return nil, false
		}
		value, verr := strings.clone(src.value, alloc)
		if verr != nil {
			if len(key) > 0 {
				delete(key, alloc)
			}
			ws_space_free_params(params, alloc, i)
			return nil, false
		}
		params[i] = Param{key = key, value = value}
	}
	return params, true
}

// ws_space_free_params frees the first count cloned params and their slice.
@(private)
ws_space_free_params :: proc(params: []Param, alloc: mem.Allocator, count: int) {
	for i in 0 ..< count {
		if len(params[i].key) > 0 {
			delete(params[i].key, alloc)
		}
		if len(params[i].value) > 0 {
			delete(params[i].value, alloc)
		}
	}
	if len(params) > 0 {
		delete(params, alloc)
	}
}
