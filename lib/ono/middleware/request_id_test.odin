package middleware

import "core:testing"

@(test)
test_request_id_states_have_their_own_cache_line :: proc(t: ^testing.T) {
	a := request_id_make(nil, context.allocator)
	b := request_id_make(nil, context.allocator)
	if !testing.expect(t, a != nil && b != nil, "state allocate") {
		return
	}
	defer {
		request_id_destroy(nil, a, context.allocator)
		request_id_destroy(nil, b, context.allocator)
	}
	testing.expect_value(t, uintptr(a) % 64, uintptr(0))
	testing.expect_value(t, uintptr(b) % 64, uintptr(0))
	diff := int(uintptr(b)) - int(uintptr(a))
	if diff < 0 {
		diff = -diff
	}
	testing.expect(t, diff >= 64, "two loop states share a cache line")
}
