package ono

import "base:runtime"
import "core:mem"
import "core:sync"
import "onaz:net/http/server"
import "onaz:net/loop"
import ono_request "onaz:ono/request"

// LATE_SWEEP_MAX_FREE bounds one sweep so idle slot cleanup stays short.
@(private)
LATE_SWEEP_MAX_FREE :: 256

// LATE_POOL_LIST_KEEP is the ownership list capacity that is not worth giving back.
@(private)
LATE_POOL_LIST_KEEP :: 64

// Req_User_Kind tags what req.user_data points to, so an abort reaches the right owner.
@(private)
Req_User_Kind :: enum u8 {
	None,
	Pending,
	Late,
	Blocking,
	Upload,
	Held_Upload,
}

// Late_Run_Proc is the type-erased form of the late_run callback.
@(private)
Late_Run_Proc :: proc(c: rawptr, data: rawptr) -> Res

// Late_Error_Proc is the outer-app error handler bridge of a mounted late answer.
@(private)
Late_Error_Proc :: proc(slot: ^Late_Slot, err: Http_Error) -> Res

// Late_Outer_Info keeps the outer app context parts for the outer error handler.
@(private)
Late_Outer_Info :: struct {
	app:       rawptr,
	root:      rawptr,
	env:       rawptr,
	prefix:    string,
	path:      string,
	full_path: string,
}

// Arena_Box is one loop arena that can move between the loop and a waiting request.
// arena stays at a fixed address, so every allocator made from it stays valid after the move.
@(private)
Arena_Box :: struct {
	arena:     Req_Arena,
	next_free: ^Arena_Box,
	released:  u64,
}

// Late_Slot_State is where a late answer slot is in its life.
@(private)
Late_Slot_State :: enum u8 {
	Free,
	Waiting,
	Posted,
	Running,
	Held,
}

// Late_Slot holds one request that will be answered later. The context bytes are type erased:
// Ctx(S) has the same layout for every State type, and late_run casts it back to Ctx(S).
@(private)
Late_Slot :: struct {
	kind:        Req_User_Kind,
	async_counted: bool, // The slot counts in async_count of the loop; set by late_slot_acquire.
	next_free:   ^Late_Slot,
	index:       int,
	released:    u64,
	generation:  u64,
	state:       Late_Slot_State,
	ctrl:        ^Late_Loop,
	landed:      bool, // The request moved into the slot.
	ctx_saved:   bool, // A mounted inner context is in ctx.
	cancelled:   bool, // The request was answered another way.
	aborted:     bool, // The request ended before its post ran.
	stopped:     bool, // The end came from stop, not from the client leaving.
	after_armed: bool, // The late_run_after timer is waiting.
	ctx:         Ctx(Empty),
	saved_chain: runtime.Raw_Slice,
	saved_cursor: int,
	saved_frame: rawptr,
	reloc:       Reloc,
	outer_info:  ^Late_Outer_Info,
	inner_ctx:   ^Ctx(Empty), // A mounted context that deferred in a late callback, until it returns.
	outer_error: Late_Error_Proc,
	arena_box:   ^Arena_Box,
	arena_alloc: runtime.Allocator,
	body:        [dynamic]u8,
	run_proc:    Late_Run_Proc,
	run_data:    rawptr,
	timer:       loop.Timer,
	after_timer: loop.Timer,
	post:        loop.Post,
	raw_req:     ^server.Request,
	block:       ^Block_State, // The blocking handler state, nil for a late answer.
	timeout_status:  u16,
	timeout_message: string,
	// Optional hooks of built-in middleware whose answer is driven by a callback on the loop.
	cancel:        proc(data: rawptr),
	cancel_data:   rawptr,
	writable:      proc(data: rawptr),
	writable_data: rawptr,
	hold:          int, // Callbacks that can close the client socket run while this is above zero.
	finish_done:   bool, // A direct finish completed and waits for its last hold to drop.
	held_res:        ^Res, // The held answer, owned by the slot arena.
	held_next:       ^Hook_Node, // The answer hooks after the one that held.
	held_done:       bool, // The held answer already heard on_finish; a blocking handler may still run.
	body_discard_pending: bool, // Leftover upload input is discarded after the answer is sent.
	body_discard_handle:  server.Response_Handle, // A copy of the handle to discard with, valid after a held answer.
}

// Late_Loop is the stable per-loop control block that Late values refer to. It lives as long
// as the app, so a Late value copied to another thread stays safe after the server stopped.
@(private)
Late_Loop :: struct {
	iface:        ono_request.Hold_Iface, // First field: Answer_Hold.loop points here.
	mu:           sync.Mutex,
	active:       bool,
	stopping:     bool,
	worker:       rawptr,
	lp:           ^loop.Loop,
	options:      ^App_Options,
	allocator:    mem.Allocator,
	current_slot:    rawptr, // The slot of the request the loop is running now; loop thread only.
	slots:           [dynamic]^Late_Slot, // Nil entries are holes that a new slot fills again.
	holes:           [dynamic]int,
	free:            ^Late_Slot,
	active_count:    int, // Slots in use, without those of async handlers.
	async_count:     int, // Slots in use by async handlers, which have a limit of their own.
	next_generation: u64,
	arena_free:      ^Arena_Box,
	sweeps:          u64,
	block_ctrl:      ^Block_Loop, // The blocking handlers of this loop, made on first use.
}

#assert(offset_of(Late_Loop, iface) == 0)

// late_loop_create makes one stable control block and keeps it in the app list.
@(private, require_results)
late_loop_create :: proc(list: ^[dynamic]^Late_Loop, mu: ^sync.Mutex, allocator: mem.Allocator) -> (^Late_Loop, bool) {
	ll, err := new(Late_Loop, allocator)
	if err != nil {
		return nil, false
	}
	late_loop_init(ll, allocator)
	sync.mutex_lock(mu)
	_, aerr := append(list, ll)
	sync.mutex_unlock(mu)
	if aerr != nil {
		free(ll, allocator)
		return nil, false
	}
	return ll, true
}

// late_loop_init prepares the stable control block of one loop.
@(private)
late_loop_init :: proc(ll: ^Late_Loop, allocator: mem.Allocator) {
	ll.allocator = allocator
	ll.active = false
	ll.iface.release = answer_release_impl
	ll.iface.set_cancel = set_cancel_impl
	ll.iface.held_request = held_request_impl
}

// late_loop_start opens the control block once the loop exists.
@(private)
late_loop_start :: proc(ll: ^Late_Loop, worker: rawptr, lp: ^loop.Loop, options: ^App_Options) {
	if ll == nil {
		return
	}
	sync.mutex_lock(&ll.mu)
	ll.worker = worker
	ll.lp = lp
	ll.options = options
	ll.active = true
	sync.mutex_unlock(&ll.mu)
}

// late_loop_mark_stopping tells abort callbacks that a stop, not a client, ends the requests.
@(private)
late_loop_mark_stopping :: proc(ll: ^Late_Loop) {
	if ll == nil {
		return
	}
	sync.mutex_lock(&ll.mu)
	ll.stopping = true
	ctrl := ll.block_ctrl
	// Holding ll.mu keeps cleanup from detaching and freeing ctrl while the flags are set.
	if ctrl != nil {
		blocking_mark_cancelled(ctrl)
	}
	sync.mutex_unlock(&ll.mu)
}

// late_loop_close stops new cross-thread work before the loop and its slots are released.
@(private)
late_loop_close :: proc(ll: ^Late_Loop) {
	if ll == nil {
		return
	}
	sync.mutex_lock(&ll.mu)
	ll.active = false
	ll.worker = nil
	ll.lp = nil
	sync.mutex_unlock(&ll.mu)
}

// late_loop_destroy frees the stable control block when the app ends.
@(private)
late_loop_destroy :: proc(ll: ^Late_Loop) {
	if ll == nil {
		return
	}
	late_loop_free_all(ll)
	free(ll, ll.allocator)
}

// late_arena_create makes one arena box with the usual growing arena settings.
@(private, require_results)
late_arena_create :: proc(allocator: mem.Allocator) -> (^Arena_Box, bool) {
	box, err := new(Arena_Box, allocator)
	if err != nil {
		return nil, false
	}
	box^ = {}
	if !req_arena_init(&box.arena, allocator) {
		free(box, allocator)
		return nil, false
	}
	return box, true
}

// late_arena_take returns an idle arena box or makes a new one. Loop thread only.
@(private, require_results)
late_arena_take :: proc(ll: ^Late_Loop) -> (^Arena_Box, bool) {
	if ll.arena_free != nil {
		box := ll.arena_free
		ll.arena_free = box.next_free
		box.next_free = nil
		return box, true
	}
	return late_arena_create(ll.allocator)
}

// late_arena_put returns a used arena box after its contents are dropped. Loop thread only.
@(private)
late_arena_put :: proc(ll: ^Late_Loop, box: ^Arena_Box) {
	if ll == nil || box == nil {
		return
	}
	req_arena_free_all(&box.arena)
	box.released = ll.sweeps
	box.next_free = ll.arena_free
	ll.arena_free = box
}

// late_next_generation_locked returns the next unique generation. ll.mu must be held.
@(private)
late_next_generation_locked :: proc(ll: ^Late_Loop) -> u64 {
	ll.next_generation += 1
	if ll.next_generation == 0 {
		ll.next_generation = 1
	}
	return ll.next_generation
}

// late_slot_clear puts every transient field of a slot back to its starting value.
@(private)
late_slot_clear :: proc(slot: ^Late_Slot) {
	slot.kind = .Late
	slot.landed = false
	slot.ctx_saved = false
	slot.cancelled = false
	slot.aborted = false
	slot.stopped = false
	slot.after_armed = false
	slot.arena_box = nil
	slot.arena_alloc = {}
	slot.run_proc = nil
	slot.run_data = nil
	slot.raw_req = nil
	slot.reloc = {}
	slot.outer_info = nil
	slot.inner_ctx = nil
	slot.outer_error = nil
	slot.saved_chain = {}
	slot.saved_cursor = 0
	slot.saved_frame = nil
	slot.timer = {}
	slot.after_timer = {}
	slot.post = {}
	slot.timeout_status = 0
	slot.timeout_message = ""
	slot.cancel = nil
	slot.cancel_data = nil
	slot.writable = nil
	slot.writable_data = nil
	slot.hold = 0
	slot.finish_done = false
	slot.ctx._block = nil
	slot.ctx._late_slot = nil
	slot.ctx._answer_run = nil
	slot.held_done = false
	slot.held_res = nil
	slot.held_next = nil
	slot.body_discard_pending = false
	slot.body_discard_handle = {}
}

// late_slot_new_locked allocates and registers one slot, reusing a hole first. ll.mu must be held.
@(private, require_results)
late_slot_new_locked :: proc(ll: ^Late_Loop) -> ^Late_Slot {
	slot, err := new(Late_Slot, ll.allocator)
	if err != nil {
		return nil
	}
	slot^ = {}
	slot.ctrl = ll
	idx := -1
	for len(ll.holes) > 0 {
		candidate := pop(&ll.holes)
		if candidate >= 0 && candidate < len(ll.slots) && ll.slots[candidate] == nil {
			idx = candidate
			break
		}
	}
	if idx >= 0 {
		slot.index = idx
		ll.slots[idx] = slot
	} else {
		slot.index = len(ll.slots)
		if _, aerr := append(&ll.slots, slot); aerr != nil {
			free(slot, ll.allocator)
			return nil
		}
	}
	return slot
}

// late_slot_acquire takes a free slot or makes one and marks it waiting, or nil when the limit is reached.
// Async handlers are counted apart, so many waiting ones do not refuse late and blocking answers.
@(private, require_results)
late_slot_acquire :: proc(ll: ^Late_Loop, max_late: int, async_mode := false) -> ^Late_Slot {
	sync.mutex_lock(&ll.mu)
	defer sync.mutex_unlock(&ll.mu)
	limit := max_late
	if limit <= 0 {
		limit = DEFAULT_MAX_LATE
	}
	count := &ll.async_count if async_mode else &ll.active_count
	if count^ >= limit {
		return nil
	}
	slot := ll.free
	if slot != nil {
		ll.free = slot.next_free
		slot.next_free = nil
	} else {
		slot = late_slot_new_locked(ll)
	}
	if slot == nil {
		return nil
	}
	late_slot_clear(slot)
	slot.released = ll.sweeps
	slot.state = .Waiting
	slot.generation = late_next_generation_locked(ll)
	slot.async_counted = async_mode
	count^ += 1
	return slot
}

// late_detach_req clears the engine request link before the engine reuses the request record.
@(private)
late_detach_req :: proc(slot: ^Late_Slot) {
	if slot.raw_req != nil {
		slot.raw_req.user_data = nil
		slot.raw_req = nil
	}
}

// late_slot_release finishes one waiting slot and gives it back to the free list. A held slot is
// kept: its answer goes out only through answer_release, a held time limit, or an abort.
@(private)
late_slot_release :: proc(slot: ^Late_Slot) {
	if slot == nil || slot.ctrl == nil {
		return
	}
	if slot.state == .Held {
		return
	}
	ll := slot.ctrl
	if ll.lp != nil {
		if loop.timer_active(&slot.timer) {
			loop.timer_stop(ll.lp, &slot.timer)
		}
		if loop.timer_active(&slot.after_timer) {
			loop.timer_stop(ll.lp, &slot.after_timer)
		}
	}
	box := slot.arena_box
	slot.arena_box = nil
	slot.arena_alloc = {}
	if box != nil {
		late_arena_put(ll, box)
	}
	if block := slot.block; block != nil {
		if hbox := block.arena_box; hbox != nil {
			block.arena_box = nil
			late_arena_put(ll, hbox)
		}
		block.arena_alloc = {}
		block.work = {}
		block.loop = nil
		block.block_index = -1
		block.done_next = nil
		block.handler = nil
		block.ops = {}
	}
	sync.mutex_lock(&ll.mu)
	count := &ll.async_count if slot.async_counted else &ll.active_count
	late_slot_clear(slot)
	slot.state = .Free
	slot.generation = late_next_generation_locked(ll)
	if count^ > 0 {
		count^ -= 1
	}
	slot.released = ll.sweeps
	slot.next_free = ll.free
	ll.free = slot
	sync.mutex_unlock(&ll.mu)
}

// late_slot_valid_locked tells if a Late value still names a live slot. ll.mu must be held.
@(private)
late_slot_valid_locked :: proc(ll: ^Late_Loop, index: int, generation: u64) -> ^Late_Slot {
	if ll == nil || index < 0 || index >= len(ll.slots) {
		return nil
	}
	slot := ll.slots[index]
	if slot == nil || slot.generation != generation || slot.state == .Free {
		return nil
	}
	return slot
}

// late_slot_discard frees one pooled slot and leaves its index as a hole.
@(private)
late_slot_discard :: proc(ll: ^Late_Loop, slot: ^Late_Slot) {
	i := slot.index
	if i >= 0 && i < len(ll.slots) && ll.slots[i] == slot {
		ll.slots[i] = nil
		_, _ = append(&ll.holes, i)
	}
	if slot.arena_box != nil {
		req_arena_destroy(&slot.arena_box.arena)
		free(slot.arena_box, ll.allocator)
		slot.arena_box = nil
	}
	if block := slot.block; block != nil {
		if hbox := block.arena_box; hbox != nil {
			req_arena_destroy(&hbox.arena)
			free(hbox, ll.allocator)
			block.arena_box = nil
		}
		free(block, ll.allocator)
		slot.block = nil
	}
	delete(slot.body)
	free(slot, ll.allocator)
}

// late_pool_sweep frees idle slots and arena boxes that stayed unused for a whole sweep.
@(private)
late_pool_sweep :: proc(ll: ^Late_Loop) {
	if ll == nil {
		return
	}
	// Arena boxes are owned by the loop thread only.
	head := ll.arena_free
	if head != nil {
		last := head
		for last.next_free != nil && last.next_free.released == ll.sweeps {
			last = last.next_free
		}
		stale := last.next_free
		for freed := 0; stale != nil && freed < LATE_SWEEP_MAX_FREE; freed += 1 {
			next := stale.next_free
			req_arena_destroy(&stale.arena)
			free(stale, ll.allocator)
			stale = next
		}
		last.next_free = stale
	}
	// Slots are read by other threads under ll.mu.
	sync.mutex_lock(&ll.mu)
	free_head := ll.free
	if free_head != nil {
		last := free_head
		for last.next_free != nil && last.next_free.released == ll.sweeps {
			last = last.next_free
		}
		stale := last.next_free
		for freed := 0; stale != nil && freed < LATE_SWEEP_MAX_FREE; freed += 1 {
			next := stale.next_free
			last.next_free = next
			late_slot_discard(ll, stale)
			stale = next
		}
	}
	if cap(ll.slots) > LATE_POOL_LIST_KEEP && len(ll.slots) < cap(ll.slots) / 4 {
		_, _ = shrink(&ll.slots, max(2 * len(ll.slots), LATE_POOL_LIST_KEEP))
	}
	sync.mutex_unlock(&ll.mu)
}

// late_pool_stop_requests stops timers and ends waiting requests with on_finish (503, or 499
// when the client had already left). It runs on the loop thread after loop_run returned.
@(private)
late_pool_stop_requests :: proc(ll: ^Late_Loop, lp: ^loop.Loop) {
	if ll == nil {
		return
	}
	for slot in ll.slots {
		if slot == nil || slot.state == .Free {
			continue
		}
		if slot.cancel != nil {
			cancel, data := slot.cancel, slot.cancel_data
			slot.cancel, slot.cancel_data = nil, nil
			cancel(data)
		}
		slot.writable, slot.writable_data = nil, nil
		if lp != nil {
			if loop.timer_active(&slot.timer) {
				loop.timer_stop(lp, &slot.timer)
			}
			if loop.timer_active(&slot.after_timer) {
				loop.timer_stop(lp, &slot.after_timer)
			}
		}
		slot.after_armed = false
		upload_cut_slot(slot)
		late_detach_req(slot)
		if slot.landed && (slot.state == .Held || !slot.cancelled && slot.state != .Running) {
			r := &slot.ctx.request
			if r._hooks != nil {
				status := u16(503)
				if slot.aborted && !slot.stopped {
					status = 499
				}
				late_hooks_finish(slot, status, 0)
			}
		}
		slot.state = .Free
		slot.landed = false
		if slot.arena_box != nil {
			req_arena_free_all(&slot.arena_box.arena)
		}
	}
}

// late_loop_free_all releases every slot, arena and list of one loop.
@(private)
late_loop_free_all :: proc(ll: ^Late_Loop) {
	if ll == nil {
		return
	}
	if ll.block_ctrl != nil {
		blocking_loop_cleanup(ll, nil)
	}
	for slot in ll.slots {
		if slot == nil {
			continue
		}
		if slot.arena_box != nil {
			req_arena_destroy(&slot.arena_box.arena)
			free(slot.arena_box, ll.allocator)
			slot.arena_box = nil
		}
		if block := slot.block; block != nil {
			if hbox := block.arena_box; hbox != nil {
				req_arena_destroy(&hbox.arena)
				free(hbox, ll.allocator)
				block.arena_box = nil
			}
			free(block, ll.allocator)
			slot.block = nil
		}
		delete(slot.body)
		free(slot, ll.allocator)
	}
	delete(ll.slots)
	ll.slots = nil
	delete(ll.holes)
	ll.holes = nil
	ll.free = nil
	for box := ll.arena_free; box != nil; {
		next := box.next_free
		req_arena_destroy(&box.arena)
		free(box, ll.allocator)
		box = next
	}
	ll.arena_free = nil
	ll.active_count = 0
	ll.async_count = 0
}
