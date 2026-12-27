package ono

import "core:mem"
import "core:sync"
import "onaz:net/loop"

// LIVE_LOOP_QUEUE_BYTES limits what other threads may hand to one loop before it takes it.
LIVE_LOOP_QUEUE_BYTES :: 4 * 1024 * 1024

// LIVE_LOOP_QUEUE_ITEMS is the queue length of a loop at which channel_join refuses.
LIVE_LOOP_QUEUE_ITEMS :: 1 << 20

// LIVE_QUEUE_KEEP is the number of queue entries whose memory a loop keeps between two runs.
@(private)
LIVE_QUEUE_KEEP :: 1024

// Live_Item_Kind is one kind of work that waits for the loop of a stream.
@(private)
Live_Item_Kind :: enum u8 {
	Write, // Bytes for one stream.
	Replay, // One event of the history for the stream of the Join before it.
	Send, // One event for every member of a channel part.
	Join, // A stream joins a channel part.
	End, // live_end.
	Drop, // A stream that is too slow is closed.
	Drop_Part, // Its channel was destroyed.
	Shutdown, // Every stream ends.
}

// Live_Item is one entry of the queue of a loop. msg holds one reference.
@(private)
Live_Item :: struct {
	kind:       Live_Item_Kind,
	slot:       u32,
	generation: u64,
	msg:        ^Live_Msg,
	part:       ^Channel_Part,
}

// Live_Loop is the control block of the streams of one loop. It lives as long as the app, so a
// Live value stays safe after the server stopped. mu guards what other threads touch: the slot
// list, the queue and the flags; the rest belongs to the loop thread.
@(private)
Live_Loop :: struct {
	mu:              sync.Mutex,
	active:          bool,
	stopping:        bool,
	posted:          bool,
	busy:            bool, // The loop is working on streams; new work waits in the queue.
	skip_replay:     bool, // The last Join was refused.
	multi_joined:    int, // Streams that are, or were, in more than one channel.
	lp:              ^loop.Loop,
	allocator:       mem.Allocator,
	slots:           [dynamic]^Live_Slot, // Nil entries are holes that a new slot fills again.
	holes:           [dynamic]u32,
	open:            int,
	next_generation: u64,
	inbox:           [dynamic]Live_Item,
	spare:           [dynamic]Live_Item,
	inbox_bytes:     int,
	post:            loop.Post,
	timer:           loop.Timer,
	tick:            u32, // Seconds, while the timer runs.
	timed:           int, // Slots in the wheel.
	wheel:           [LIVE_WHEEL]^Live_Slot,
	firing:          ^Live_Slot, // The slot of the wheel that the tick is working through.
	orphans:         [dynamic]^Channel_Part, // Parts of channels destroyed after the loop ended.
}

// live_current is the control block of the loop that this thread runs, or nil.
@(private, thread_local)
live_current: ^Live_Loop

// live_loop_create makes one control block and keeps it in the app list.
@(private, require_results)
live_loop_create :: proc(list: ^[dynamic]^Live_Loop, mu: ^sync.Mutex, allocator: mem.Allocator) -> (^Live_Loop, bool) {
	ll, err := new(Live_Loop, allocator)
	if err != nil {
		return nil, false
	}
	ll.allocator = allocator
	ll.slots = make([dynamic]^Live_Slot, 0, 0, allocator)
	ll.holes = make([dynamic]u32, 0, 0, allocator)
	ll.inbox = make([dynamic]Live_Item, 0, 0, allocator)
	ll.spare = make([dynamic]Live_Item, 0, 0, allocator)
	ll.orphans = make([dynamic]^Channel_Part, 0, 0, allocator)
	sync.mutex_lock(mu)
	_, aerr := append(list, ll)
	sync.mutex_unlock(mu)
	if aerr != nil {
		free(ll, allocator)
		return nil, false
	}
	return ll, true
}

// live_loop_start opens the control block on the thread that runs the loop.
@(private)
live_loop_start :: proc(ll: ^Live_Loop, lp: ^loop.Loop) {
	sync.mutex_lock(&ll.mu)
	ll.lp = lp
	ll.active = true
	sync.mutex_unlock(&ll.mu)
	live_current = ll
}

// live_loop_shutdown asks the loop to end its streams and to open no more. Any thread.
@(private)
live_loop_shutdown :: proc(ll: ^Live_Loop) {
	if ll == nil {
		return
	}
	sync.mutex_lock(&ll.mu)
	if ll.active {
		ll.stopping = true
		// Without memory the streams end at the limit of shutdown.
		_ = live_append_locked(ll, Live_Item{kind = .Shutdown})
	}
	sync.mutex_unlock(&ll.mu)
}

// live_loop_close ends what is left of a loop that runs no more: on_close runs for every stream
// and nothing is written. It runs on the loop thread, before the server is destroyed.
@(private)
live_loop_close :: proc(ll: ^Live_Loop) {
	sync.mutex_lock(&ll.mu)
	ll.stopping = true
	active := ll.active
	sync.mutex_unlock(&ll.mu)
	if !active {
		return
	}
	ll.busy = true
	live_run_queued(ll)
	for i := len(ll.slots) - 1; i >= 0; i -= 1 {
		if i < len(ll.slots) && ll.slots[i] != nil {
			live_detach_release(ll, ll.slots[i])
		}
	}
	loop.timer_stop(ll.lp, &ll.timer)
	sync.mutex_lock(&ll.mu)
	ll.active = false
	sync.mutex_unlock(&ll.mu)
	// What arrived meanwhile names streams that are gone.
	live_run_queued(ll)
	ll.busy = false
	ll.lp = nil
	ll.posted = false
	delete(ll.inbox)
	delete(ll.spare)
	delete(ll.slots)
	delete(ll.holes)
	ll.inbox, ll.spare, ll.slots, ll.holes = {}, {}, {}, {}
	live_current = nil
}

// live_app_destroy releases every channel and control block. No server of the app runs any more.
@(private)
live_app_destroy :: proc(a: ^App($State)) {
	if a._channels != nil {
		for ch in a._channels.records {
			channel_destroy(ch)
		}
	}
	for ll in a._live_loops {
		for part in ll.orphans {
			channel_part_free(part) // Needs its channel record.
		}
		delete(ll.orphans)
		delete(ll.inbox)
		delete(ll.spare)
		delete(ll.slots)
		delete(ll.holes)
		free(ll, ll.allocator)
	}
	delete(a._live_loops)
	a._live_loops = nil
	if a._channels != nil {
		channel_registry_free(a._channels)
		a._channels = nil
	}
}

// live_append_locked adds work for the loop and wakes it once, unless this thread is the loop.
// ll.mu is held and the loop is active.
@(private, require_results)
live_append_locked :: proc(ll: ^Live_Loop, item: Live_Item) -> bool {
	if _, err := append(&ll.inbox, item); err != nil {
		return false
	}
	if ll != live_current {
		live_post_locked(ll)
	}
	return true
}

// live_post_locked wakes the loop if no wake is on its way. ll.mu is held.
@(private)
live_post_locked :: proc(ll: ^Live_Loop) {
	if ll.posted || !ll.active {
		return
	}
	ll.post.data = ll
	ll.post.run = proc(l: ^loop.Loop, p: ^loop.Post) {
		_ = l
		ll := cast(^Live_Loop)p.data
		sync.mutex_lock(&ll.mu)
		ll.posted = false
		sync.mutex_unlock(&ll.mu)
		live_run_own(ll)
	}
	err := loop.loop_post(ll.lp, &ll.post)
	// .System is queued and runs by the next sweep of the loop.
	ll.posted = err == .None || err == .System
}

// live_post_rest wakes the own loop for work that was added while it was busy.
@(private)
live_post_rest :: proc(ll: ^Live_Loop) {
	sync.mutex_lock(&ll.mu)
	if len(ll.inbox) > 0 {
		live_post_locked(ll)
	}
	sync.mutex_unlock(&ll.mu)
}

// live_accepting tells if the loop takes new streams.
@(private)
live_accepting :: proc(ll: ^Live_Loop) -> bool {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	return ll.active && !ll.stopping
}

// live_run_own runs the waiting work at once when this thread is the loop and it is not busy.
@(private)
live_run_own :: proc(ll: ^Live_Loop) {
	if ll != live_current || ll.busy {
		return
	}
	ll.busy = true
	live_run_batch(ll)
	ll.busy = false
	live_post_rest(ll)
}

// live_run_queued runs work until the queue is empty. Only live_loop_close needs it.
@(private)
live_run_queued :: proc(ll: ^Live_Loop) {
	for live_run_batch(ll) {
	}
}

// live_run_batch takes the queue as it is now and does the work in order. ll.busy is set.
@(private)
live_run_batch :: proc(ll: ^Live_Loop) -> bool {
	sync.mutex_lock(&ll.mu)
	batch := ll.inbox
	ll.inbox = ll.spare
	ll.spare = {}
	ll.inbox_bytes = 0
	sync.mutex_unlock(&ll.mu)
	for i := 0; i < len(batch); {
		i = live_run_items(ll, batch[:], i)
	}
	any := len(batch) > 0
	if cap(batch) > LIVE_QUEUE_KEEP {
		delete(batch)
		batch = make([dynamic]Live_Item, 0, 0, ll.allocator)
	}
	clear(&batch)
	ll.spare = batch
	return any
}

// live_run_items does the item at i, or the whole run of sends that starts there, and returns the
// index of the next one.
@(private)
live_run_items :: proc(ll: ^Live_Loop, items: []Live_Item, i: int) -> int {
	item := items[i]
	id := Live_Id{loop = ll, slot = item.slot, generation = item.generation}
	switch item.kind {
	case .Send:
		end := i + 1
		for end < len(items) && items[end].kind == .Send {
			end += 1
		}
		channel_deliver_run(ll, items[i:end])
		return end
	case .Write:
		if slot := live_find(ll, id); slot != nil {
			wire := live_wire(item.msg, slot.chunked)
			sync.mutex_lock(&ll.mu)
			slot.posted -= len(wire)
			sync.mutex_unlock(&ll.mu)
			_ = live_push(ll, slot, wire, item.msg, false)
		}
		live_msg_release(item.msg)
	case .Replay:
		if slot := live_find(ll, id); slot != nil && !ll.skip_replay {
			_ = live_push(ll, slot, live_wire(item.msg, slot.chunked), item.msg, true)
		}
		live_msg_release(item.msg)
	case .Join:
		ll.skip_replay = !channel_attach(ll, item.part, live_find(ll, id))
	case .End:
		if slot := live_find(ll, id); slot != nil {
			live_begin_end(ll, slot)
		}
	case .Drop:
		if slot := live_find(ll, id); slot != nil {
			live_drop(ll, slot)
		}
	case .Drop_Part:
		channel_part_drop(item.part)
	case .Shutdown:
		for k := 0; k < len(ll.slots); k += 1 {
			if slot := ll.slots[k]; slot != nil {
				live_force_end(ll, slot)
			}
		}
	}
	return i + 1
}
