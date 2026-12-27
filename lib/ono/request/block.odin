package request

import "core:net"
import "core:sync"

// Block_Guard is the lock and loop-done flag that a blocking request shares with the loop.
Block_Guard :: struct {
	mu:          sync.Mutex,
	loop_done:   bool,
	address:     net.Address, // Client address worked out on the loop, for blocking handlers.
	has_address: bool,
}

// block_lock locks a blocking request and reports true, or reports false for a normal request.
block_lock :: proc(r: ^Request) -> (guard: ^Block_Guard, locked: bool) {
	if r == nil || r._block == nil {
		return nil, false
	}
	guard = r._block
	sync.mutex_lock(&guard.mu)
	return guard, true
}
