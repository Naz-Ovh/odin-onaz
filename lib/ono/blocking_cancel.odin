package ono

import "core:sync"

// blocking_run_cancel_callbacks runs the on_cancel callbacks on the loop thread.
@(private)
blocking_run_cancel_callbacks :: proc(slot: ^Late_Slot, head: ^Cancel_Node) {
	for node := head; node != nil; {
		next := node.next
		if node.run != nil {
			node.run(&slot.ctx.request, node.data)
		}
		node = next
	}
}

// cancelled tells a blocking or async handler that the client left, the time limit passed, or the server stops.
// Fails: none. It is false outside a blocking or async handler.
// Thread: call it from the handler, in a work loop. See: on_cancel, blocking, async
cancelled :: proc(r: ^Request) -> bool {
	if r == nil || r._block == nil {
		return false
	}
	block := container_of(r._block, Block_State, "guard")
	// Acquire pairs with the Release store in the loop cancellation paths.
	return sync.atomic_load_explicit(&block.cancel_flag, .Acquire) != 0
}

// on_cancel registers run to run on the loop thread when this blocking or async request is cancelled.
// Fails: false outside a blocking or async handler, when already cancelled, or when the arena has no memory.
// Memory: data must stay valid until run runs (the handler arena). Thread: register from the handler.
// See: cancelled, blocking, async
on_cancel :: proc(r: ^Request, run: proc(r: ^Request, data: rawptr), data: rawptr = nil) -> bool {
	if r == nil || run == nil || r._block == nil {
		return false
	}
	block := container_of(r._block, Block_State, "guard")
	sync.mutex_lock(&block.guard.mu)
	defer sync.mutex_unlock(&block.guard.mu)
	if block.cancel_requested || block.guard.loop_done {
		return false
	}
	node, err := new(Cancel_Node, block.arena_alloc)
	if err != nil {
		return false
	}
	node.run = run
	node.data = data
	node.next = nil
	if block.on_cancel_tail != nil {
		block.on_cancel_tail.next = node
	} else {
		block.on_cancel_head = node
	}
	block.on_cancel_tail = node
	return true
}
