package ratelimit

import "core:testing"

@(test)
test_recent_evicts_oldest_and_reuses_probe_slots :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1)
	testing.expect(t, ok)
	l: Recent_Limiter
	testing.expect(t, recent_init(&l, rate, 3, context.allocator))
	defer delete(l.entries)
	defer delete(l.table)
	hashes := [?]u64{1, 9, 17}
	for hash in hashes {
		testing.expect(t, recent_allow(&l, hash, 1).allowed)
	}
	testing.expect(t, !recent_allow(&l, 1, 1).allowed)
	testing.expect(t, recent_allow(&l, 25, 1).allowed)
	testing.expect(t, !recent_allow(&l, 1, 1).allowed)
	testing.expect(t, !recent_allow(&l, 17, 1).allowed)
	testing.expect(t, recent_allow(&l, 9, 1).allowed)
	testing.expect_value(t, l.count, 3)
}
