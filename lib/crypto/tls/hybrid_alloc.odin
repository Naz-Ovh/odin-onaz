package onaz_tls

import "base:runtime"

// client_hybrid_state_alloc allocates one caller-owned hybrid state.
@(require_results)
client_hybrid_state_alloc :: proc(allocator := context.allocator) -> (state: ^X25519MLKEM768_State, err: runtime.Allocator_Error) {
	allocated, aerr := new(X25519MLKEM768_State, allocator)
	if aerr != nil {
		return nil, aerr
	}
	allocated^ = {}
	return allocated, nil
}

// client_hybrid_state_free detaches c and wipes/frees a state from client_hybrid_state_alloc.
client_hybrid_state_free :: proc(c: ^Client, state: ^X25519MLKEM768_State, allocator := context.allocator) {
	if c != nil {
		c.cfg.hybrid = nil
	}
	if state == nil {
		return
	}
	x25519mlkem768_clear(state)
	free(state, allocator)
}
