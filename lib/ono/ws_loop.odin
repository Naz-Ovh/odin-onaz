package ono

import "core:mem"
import "core:sync"
import "onaz:net/loop"
import ws_server "onaz:net/ws/server"

// Ws_Job_Kind is the work that another thread queues for a loop.
@(private)
Ws_Job_Kind :: enum u8 {
	Send_Text,
	Send_Binary,
	Close,
	Publish,
	Topic_Publish,
	User_Publish,
	Presence_Publish,
	Close_All,
	Space_Batch,
	Space_Call,
}

// Ws_Job is one owned piece of work for a loop. data points into buf for sends and closes.
@(private)
Ws_Job :: struct {
	next:       ^Ws_Job,
	kind:       Ws_Job_Kind,
	slot:       i32,
	generation: u32,
	code:       u16,
	bytes:      int, // What this job counts toward WS_QUEUE_MAX_BYTES.
	buf:        []u8,
	data:       []u8,
	pub:        rawptr, // The publication of this job, read through the kind of the job.
	skip:       rawptr,
	loop:       ^Ws_Loop, // The loop an inline publication job belongs to.
	inline:     bool, // The job lives inside its publication block and is not freed alone.
}

// Ws_Slot is one connection slot for handles from other threads.
@(private)
Ws_Slot :: struct {
	active:     bool,
	generation: u32,
	conn:       ^ws_server.Conn,
}

// Ws_Route_Count is the open connection count of one route on one loop.
@(private)
Ws_Route_Count :: struct {
	route: rawptr,
	count: int,
}

// Ws_Loop is the stable per-loop WebSocket control block of an app. The app owns it until
// app_destroy, so a handle stays safe after stop; only the loop thread touches lp, ws and worker.
@(private)
Ws_Loop :: struct {
	allocator:       mem.Allocator,
	app:             ^Ws_App,
	apps:            []^Ws_App,
	lp:              ^loop.Loop,
	ws:              ^ws_server.Server,
	worker:          rawptr,
	mutex:           sync.Mutex,
	active:          bool,
	queue_head:      ^Ws_Job,
	queue_tail:      ^Ws_Job,
	queue_bytes:     int,
	post:            loop.Post,
	post_pending:    bool,
	post_wrapped:    bool,
	prev_post:       loop.Hook,
	slots:           [dynamic]Ws_Slot,
	free_slots:      [dynamic]int,
	next_generation: u32,
	counts:          [dynamic]Ws_Route_Count,
	pending_ws:      rawptr, // The Ws of an adopt call before open or close ran; loop thread only.
	dead_head:       rawptr, // Closed Ws states waiting for the end of the loop turn; loop thread only.
	arena_free:      ^Arena_Box,
	topic_slow:      [dynamic]^Ws_Topic_Member, // Slow ruled members of this loop; loop thread only.
	topic_dead_head: ^Ws_Topic_Member, // Unlinked ruled members freed at the turn end; loop thread only.
	topic_refused_parts: [dynamic]^Ws_Topic_Part, // Parts with refused publications waiting; guarded by mutex.
	topic_refused_dirty: u32, // Atomic: non-zero while topic_refused_parts may be non-empty.
	users:             ^Ws_Loop_Users, // Identified users of this loop, made at its first identify; loop thread only.
	presence_armed:    ^Ws_Presence_Info, // Presence states whose flush timer this loop armed.
	spaces:            ^Ws_Loop_Spaces, // Space state of this loop, made at its first space join; Release store, Acquire load.
	sweeps:          u64,
	scratch:         Req_Arena,
	scratch_ready:   bool,
	json_cache:      ^Json_Loop, // The HTTP loop's njson plans; nil until the worker starts.
}

// ws_loop_create makes the control block of one worker loop and keeps it in the app.
@(private, require_results)
ws_loop_create :: proc(root_ws: ^Ws_App, allocator: mem.Allocator) -> (^Ws_Loop, bool) {
	l, err := new(Ws_Loop, allocator)
	if err != nil || l == nil {
		return nil, false
	}
	l^ = Ws_Loop{allocator = allocator, app = root_ws}
	apps, aerr := make([]^Ws_App, len(root_ws.all), allocator)
	if aerr != nil {
		free(l, allocator)
		return nil, false
	}
	copy(apps, root_ws.all[:])
	l.apps = apps
	l.slots = make([dynamic]Ws_Slot, 0, 0, allocator)
	l.free_slots = make([dynamic]int, 0, 0, allocator)
	l.counts = make([dynamic]Ws_Route_Count, 0, 0, allocator)
	l.topic_slow = make([dynamic]^Ws_Topic_Member, 0, 0, allocator)
	l.topic_refused_parts = make([dynamic]^Ws_Topic_Part, 0, 0, allocator)
	sync.mutex_lock(&root_ws.mutex)
	_, lerr := append(&root_ws.loops, l)
	sync.mutex_unlock(&root_ws.mutex)
	if lerr != nil {
		delete(l.slots)
		delete(l.free_slots)
		delete(l.counts)
		delete(l.topic_slow)
		delete(l.topic_refused_parts)
		delete(l.apps, allocator)
		free(l, allocator)
		return nil, false
	}
	return l, true
}

// ws_loop_destroy frees a control block after its loop ended; app_destroy calls it.
@(private)
ws_loop_destroy :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	ws_loop_reset(l)
	delete(l.apps, l.allocator)
	free(l, l.allocator)
}

// ws_loop_add_active registers l in every app of its tree.
@(private)
ws_loop_add_active :: proc(l: ^Ws_Loop) -> bool {
	for i in 0 ..< len(l.apps) {
		app := l.apps[i]
		sync.mutex_lock(&app.mutex)
		_, err := append(&app.active, l)
		sync.mutex_unlock(&app.mutex)
		if err != nil {
			for j in 0 ..< i {
				ws_loop_remove_from_app(l.apps[j], l)
			}
			return false
		}
	}
	return true
}

// ws_loop_remove_active removes l from every app of its tree.
@(private)
ws_loop_remove_active :: proc(l: ^Ws_Loop) {
	for app in l.apps {
		ws_loop_remove_from_app(app, l)
	}
}

@(private)
ws_loop_remove_from_app :: proc(app: ^Ws_App, l: ^Ws_Loop) {
	sync.mutex_lock(&app.mutex)
	for i in 0 ..< len(app.active) {
		if app.active[i] == l {
			app.active[i] = app.active[len(app.active) - 1]
			resize(&app.active, len(app.active) - 1)
			break
		}
	}
	sync.mutex_unlock(&app.mutex)
}

// ws_worker_start makes the WebSocket server of one worker loop when the app has a ws route.
@(private)
ws_worker_start :: proc(w: ^Loop_Worker($S)) -> loop.Error {
	l := w.ws
	if l == nil {
		return .None
	}
	opts := ws_server.Server_Options{
		permessage_deflate = l.app.compress,
		shared_compressor = l.app.compress,
	}
	ws_srv, serr := ws_server.server_init(&w.server.lp, opts, l.allocator)
	if serr != .None {
		if serr == .Out_Of_Memory {
			return .Allocation
		}
		return .System
	}
	lp := &w.server.lp
	if lp.post != nil && lp.post != ws_loop_post_hook {
		l.prev_post = lp.post
		lp.post = ws_loop_post_hook
		l.post_wrapped = true
	}
	sync.mutex_lock(&l.mutex)
	l.lp = lp
	l.ws = ws_srv
	l.worker = rawptr(w)
	l.json_cache = &w.json_cache
	l.active = true
	sync.mutex_unlock(&l.mutex)
	if !ws_loop_add_active(l) {
		ws_worker_stop(w)
		return .Allocation
	}
	return .None
}

// ws_worker_stop releases the WebSocket server and the per-loop state of one worker. The control
// block stays in its app until app_destroy.
@(private)
ws_worker_stop :: proc(w: ^Loop_Worker($S)) {
	l := w.ws
	if l == nil {
		return
	}
	ws_loop_remove_active(l)
	if l.post_wrapped && l.lp != nil && l.lp.post == ws_loop_post_hook {
		l.lp.post = l.prev_post
	}
	l.post_wrapped = false
	l.prev_post = nil
	sync.mutex_lock(&l.mutex)
	l.active = false
	head := l.queue_head
	l.queue_head, l.queue_tail, l.queue_bytes, l.post_pending = nil, nil, 0, false
	l.pending_ws = nil
	srv := l.ws
	l.ws, l.lp, l.worker = nil, nil, nil
	sync.mutex_unlock(&l.mutex)
	ws_jobs_free(l, head)
	if srv != nil {
		ws_server.server_destroy(srv)
	}
	ws_loop_reset(l)
}

// ws_slot_take gives a free slot a fresh generation. The caller holds l.mutex.
@(private)
ws_slot_take_locked :: proc(l: ^Ws_Loop, conn: ^ws_server.Conn) -> (slot: i32, generation: u32) {
	slot = -1
	if len(l.free_slots) > 0 {
		index := pop(&l.free_slots)
		slot = i32(index)
	} else {
		if _, err := append(&l.slots, Ws_Slot{}); err != nil {
			return -1, 0
		}
		slot = i32(len(l.slots) - 1)
	}
	l.next_generation += 1
	if l.next_generation == 0 {
		l.next_generation = 1
	}
	generation = l.next_generation
	l.slots[slot] = Ws_Slot{active = true, generation = generation, conn = conn}
	return slot, generation
}

// ws_loop_reap_dead frees every closed state waiting for the turn end, through its own release proc.
@(private)
ws_loop_reap_dead :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	ws_topic_dead_free_all(l)
	node := l.dead_head
	l.dead_head = nil
	for node != nil {
		link := cast(^Ws_Dead_Link)node
		next := link.next
		free_data := link.free
		if free_data != nil {
			free_data(node)
		}
		node = next
	}
}

// ws_dead_unlink removes one waiting state from the dead list, for a discard that frees it at once.
@(private)
ws_dead_unlink :: proc(l: ^Ws_Loop, node: rawptr) {
	if l == nil || node == nil {
		return
	}
	prev: rawptr
	cur := l.dead_head
	for cur != nil {
		link := cast(^Ws_Dead_Link)cur
		if cur == node {
			if prev == nil {
				l.dead_head = link.next
			} else {
				(cast(^Ws_Dead_Link)prev).next = link.next
			}
			return
		}
		prev = cur
		cur = link.next
	}
}

// ws_loop_reset releases everything a stopped loop held.
@(private)
ws_loop_reset :: proc(l: ^Ws_Loop) {
	ws_presence_loop_reset(l)
	ws_user_loop_reset(l)
	ws_space_loop_reset(l)
	ws_loop_reap_dead(l)
	box := l.arena_free
	for box != nil {
		next := box.next_free
		req_arena_destroy(&box.arena)
		free(box, l.allocator)
		box = next
	}
	l.arena_free = nil
	if l.scratch_ready {
		req_arena_destroy(&l.scratch)
		l.scratch_ready = false
	}
	l.json_cache = nil
	delete(l.slots)
	l.slots = make([dynamic]Ws_Slot, 0, 0, l.allocator)
	delete(l.free_slots)
	l.free_slots = make([dynamic]int, 0, 0, l.allocator)
	delete(l.counts)
	l.counts = make([dynamic]Ws_Route_Count, 0, 0, l.allocator)
	ws_topic_dead_free_all(l)
	delete(l.topic_slow)
	l.topic_slow = make([dynamic]^Ws_Topic_Member, 0, 0, l.allocator)
	sync.mutex_lock(&l.mutex)
	parts := l.topic_refused_parts
	l.topic_refused_parts = make([dynamic]^Ws_Topic_Part, 0, 0, l.allocator)
	for part in parts {
		part.refused_queued = false
	}
	sync.mutex_unlock(&l.mutex)
	for part in parts {
		ws_topic_part_flight_drop(part)
	}
	delete(parts)
	sync.atomic_store_explicit(&l.topic_refused_dirty, 0, .Relaxed)
	l.next_generation = 0
	l.pending_ws = nil
}

// ws_route_count returns the open connection count of one route on a loop.
@(private)
ws_route_count :: proc(l: ^Ws_Loop, route: rawptr) -> int {
	for entry in l.counts {
		if entry.route == route {
			return entry.count
		}
	}
	return 0
}

// ws_route_count_add changes the open connection count of one route on a loop.
@(private)
ws_route_count_add :: proc(l: ^Ws_Loop, route: rawptr, delta: int) {
	for &entry in l.counts {
		if entry.route == route {
			entry.count += delta
			return
		}
	}
	if delta > 0 {
		if _, err := append(&l.counts, Ws_Route_Count{route = route, count = delta}); err != nil {
			return
		}
	}
}
