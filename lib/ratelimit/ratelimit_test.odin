#+build !freestanding
#+build !js

package ratelimit

import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"

@(test)
test_rate_constructors :: proc(t: ^testing.T) {
	r, ok := rate_per_second(2, 3)
	testing.expect(t, ok)
	testing.expect_value(t, r.emission_interval_ns, i64(500_000_000))
	testing.expect_value(t, r.burst_offset_ns, i64(1_500_000_000))
	testing.expect_value(t, rate_capacity(r), u64(4))

	rm, mok := rate_per_minute(60, 0)
	testing.expect(t, mok)
	testing.expect_value(t, rm.emission_interval_ns, i64(1_000_000_000))
	testing.expect_value(t, rm.burst_offset_ns, i64(0))

	rp, pok := rate_per_period(3, 3_000_000_000, 1)
	testing.expect(t, pok)
	testing.expect_value(t, rp.emission_interval_ns, i64(1_000_000_000))
	testing.expect_value(t, rp.burst_offset_ns, i64(1_000_000_000))

	_, z0 := rate_per_period(0, 1_000_000_000)
	testing.expect(t, !z0)
	_, z1 := rate_per_period(1, 0)
	testing.expect(t, !z1)
	_, z2 := rate_per_period(2_000_000_000, 1_000_000_000)
	testing.expect(t, !z2)
	_, z3 := rate_per_period(1, 1_000_000_000, max(u64))
	testing.expect(t, !z3)
}

@(test)
test_gcra_burst_and_exact_headers :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 2)
	testing.expect(t, ok)
	lim := gcra_init(rate)
	first := gcra_allow(&lim, 0)
	testing.expect(t, first.allowed)
	testing.expect_value(t, first.remaining, u64(2))
	testing.expect_value(t, first.retry_after_ns, i64(0))
	testing.expect_value(t, first.reset_after_ns, i64(1_000_000_000))
	second := gcra_allow(&lim, 0)
	testing.expect(t, second.allowed)
	testing.expect_value(t, second.remaining, u64(1))
	third := gcra_allow(&lim, 0)
	testing.expect(t, third.allowed)
	testing.expect_value(t, third.remaining, u64(0))
	testing.expect_value(t, third.reset_after_ns, i64(3_000_000_000))

	fourth := gcra_allow(&lim, 0)
	testing.expect(t, !fourth.allowed)
	testing.expect_value(t, fourth.remaining, u64(0))
	testing.expect_value(t, fourth.retry_after_ns, i64(1_000_000_000))
	testing.expect_value(t, fourth.reset_after_ns, i64(3_000_000_000))

	early := gcra_allow(&lim, 999_999_999)
	testing.expect(t, !early.allowed)
	testing.expect_value(t, early.retry_after_ns, i64(1))
	at_retry := gcra_allow(&lim, 1_000_000_000)
	testing.expect(t, at_retry.allowed)
	testing.expect_value(t, at_retry.remaining, u64(0))
	testing.expect_value(t, at_retry.reset_after_ns, i64(3_000_000_000))
}

@(test)
test_gcra_allow_n_peek_reset :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 2)
	testing.expect(t, ok)
	lim := gcra_init(rate)

	peek := gcra_peek(&lim, 0)
	testing.expect(t, peek.allowed)
	testing.expect_value(t, peek.remaining, u64(2))
	testing.expect_value(t, peek.reset_after_ns, i64(1_000_000_000))
	testing.expect_value(t, lim.tat_ns, i64(0))

	zero := gcra_allow_n(&lim, 0, 0)
	testing.expect(t, zero.allowed)
	testing.expect_value(t, zero.remaining, u64(3))
	testing.expect_value(t, lim.tat_ns, i64(0))

	two := gcra_allow_n(&lim, 2, 0)
	testing.expect(t, two.allowed)
	testing.expect_value(t, two.remaining, u64(1))
	testing.expect_value(t, two.reset_after_ns, i64(2_000_000_000))
	one := gcra_allow_n(&lim, 1, 0)
	testing.expect(t, one.allowed)
	testing.expect_value(t, one.remaining, u64(0))

	reject := gcra_allow_n(&lim, 1, 0)
	testing.expect(t, !reject.allowed)
	testing.expect_value(t, reject.retry_after_ns, i64(1_000_000_000))

	impossible := gcra_allow_n(&lim, 4, 10_000_000_000)
	testing.expect(t, !impossible.allowed)
	testing.expect_value(t, impossible.retry_after_ns, i64(0))

	gcra_reset(&lim)
	three := gcra_allow_n(&lim, 3, 0)
	testing.expect(t, three.allowed)
	testing.expect_value(t, three.remaining, u64(0))
}

@(test)
test_gcra_clock_backwards_and_saturation :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 0)
	testing.expect(t, ok)
	lim := gcra_init(rate)
	a := gcra_allow(&lim, 1_000_000_000)
	testing.expect(t, a.allowed)
	testing.expect_value(t, lim.tat_ns, i64(2_000_000_000))

	back := gcra_allow(&lim, 0)
	testing.expect(t, !back.allowed)
	testing.expect_value(t, back.retry_after_ns, i64(2_000_000_000))
	testing.expect_value(t, lim.tat_ns, i64(2_000_000_000))

	again := gcra_allow(&lim, 2_000_000_000)
	testing.expect(t, again.allowed)

	huge := gcra_allow(&lim, max(i64) - 10)
	testing.expect(t, huge.allowed)
	testing.expect(t, lim.tat_ns >= 0)
	over := gcra_allow(&lim, max(i64))
	testing.expect(t, over.allowed)
	testing.expect(t, over.retry_after_ns >= 0)
	testing.expect(t, over.reset_after_ns >= 0)
	testing.expect_value(t, lim.tat_ns, max(i64))

	bad := gcra_init(Rate{})
	testing.expect(t, !gcra_allow(&bad, 0).allowed)
	testing.expect(t, !gcra_peek(&bad, 0).allowed)
}

@(test)
test_atomic_gcra_basic :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 2)
	testing.expect(t, ok)
	lim := atomic_gcra_init(rate)
	testing.expect(t, atomic_gcra_allow(&lim, 0).allowed)
	testing.expect(t, atomic_gcra_allow(&lim, 0).allowed)
	peek := atomic_gcra_peek(&lim, 0)
	testing.expect(t, peek.allowed)
	testing.expect_value(t, peek.remaining, u64(0))
	dec := atomic_gcra_allow_n(&lim, 1, 0)
	testing.expect(t, dec.allowed)
	reject := atomic_gcra_allow(&lim, 0)
	testing.expect(t, !reject.allowed)
	testing.expect_value(t, reject.retry_after_ns, i64(1_000_000_000))
	atomic_gcra_reset(&lim)
	testing.expect_value(t, sync.atomic_load_explicit(&lim.tat_ns, .Relaxed), i64(0))
	testing.expect(t, atomic_gcra_allow(&lim, 0).allowed)
}

Atomic_Test_Ctx :: struct {
	lim:     ^Atomic_Gcra,
	allowed: u64,
	now_ns:  i64,
}

@(private)
atomic_contention_worker :: proc(data: rawptr) {
	ctx := (^Atomic_Test_Ctx)(data)
	for {
		dec := atomic_gcra_allow(ctx.lim, ctx.now_ns)
		if !dec.allowed {
			return
		}
		// Ordering: Relaxed counter needs only atomicity for exact total.
		_ = sync.atomic_add(&ctx.allowed, u64(1))
	}
}

@(test)
test_atomic_gcra_thread_contention :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 99)
	testing.expect(t, ok)
	lim := atomic_gcra_init(rate)
	ctx := Atomic_Test_Ctx{lim = &lim, allowed = 0, now_ns = 0}
	threads: [4]^thread.Thread
	for i in 0 ..< len(threads) {
		threads[i] = thread.create_and_start_with_data(rawptr(&ctx), atomic_contention_worker)
		testing.expect(t, threads[i] != nil)
	}
	for i in 0 ..< len(threads) {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}
	// Ordering: Relaxed load after join observes all worker increments.
	total := sync.atomic_load_explicit(&ctx.allowed, .Relaxed)
	testing.expect_value(t, total, u64(100))
	// Ordering: Relaxed load after join observes the final tat_ns.
	tat := sync.atomic_load_explicit(&lim.tat_ns, .Relaxed)
	testing.expect_value(t, tat, i64(100_000_000_000))
	testing.expect(t, !atomic_gcra_allow(&lim, 0).allowed)
}

@(test)
test_token_bucket_refill :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 2)
	testing.expect(t, ok)
	b := bucket_init(rate)
	testing.expect_value(t, bucket_available(&b, 0), u64(3))
	drain := bucket_allow_n(&b, 3, 0)
	testing.expect(t, drain.allowed)
	testing.expect_value(t, drain.remaining, u64(0))
	testing.expect_value(t, drain.reset_after_ns, i64(3_000_000_000))

	early := bucket_allow(&b, 500_000_000)
	testing.expect(t, !early.allowed)
	testing.expect_value(t, early.retry_after_ns, i64(500_000_000))
	testing.expect_value(t, early.remaining, u64(0))
	testing.expect_value(t, early.reset_after_ns, i64(2_500_000_000))

	back := bucket_available(&b, 100_000_000)
	testing.expect_value(t, back, u64(0))

	at_one := bucket_allow(&b, 1_000_000_000)
	testing.expect(t, at_one.allowed)
	testing.expect_value(t, at_one.remaining, u64(0))
	testing.expect_value(t, at_one.reset_after_ns, i64(3_000_000_000))

	full := bucket_available(&b, 4_000_000_000)
	testing.expect_value(t, full, u64(3))
	partial := bucket_allow_n(&b, 1, 4_000_000_000)
	testing.expect(t, partial.allowed)
	testing.expect_value(t, partial.remaining, u64(2))
	testing.expect_value(t, bucket_available(&b, 4_000_000_000), u64(2))

	impossible := bucket_allow_n(&b, 4, 4_000_000_000)
	testing.expect(t, !impossible.allowed)
	testing.expect_value(t, impossible.retry_after_ns, i64(0))
	zero := bucket_allow_n(&b, 0, 4_000_000_000)
	testing.expect(t, zero.allowed)
	testing.expect_value(t, zero.remaining, u64(2))

	bucket_reset(&b)
	testing.expect_value(t, bucket_available(&b, 4_000_000_000), u64(3))
	zero_bucket: Token_Bucket
	testing.expect(t, !bucket_allow(&zero_bucket, 0).allowed)
	testing.expect_value(t, bucket_available(&zero_bucket, 0), u64(0))
}

@(test)
test_keyed_basic_and_sweep :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 0)
	testing.expect(t, ok)
	kl: Keyed_Limiter
	testing.expect(t, keyed_init(&kl, rate, 3))
	testing.expect_value(t, len(kl.slots), 4)
	testing.expect(t, !keyed_init(&kl, rate, 3))
	defer keyed_destroy(&kl)

	a1 := keyed_allow(&kl, "a", 0)
	testing.expect(t, a1.allowed)
	a2 := keyed_allow(&kl, "a", 0)
	testing.expect(t, !a2.allowed)
	testing.expect_value(t, a2.retry_after_ns, i64(1_000_000_000))
	b1 := keyed_allow(&kl, "b", 0)
	testing.expect(t, b1.allowed)
	testing.expect_value(t, keyed_active_count(&kl), 2)

	c := keyed_allow_n(&kl, "c", 1, 0)
	testing.expect(t, c.allowed)
	testing.expect_value(t, keyed_active_count(&kl), 3)

	sw := keyed_sweep_expired(&kl, 0)
	testing.expect_value(t, sw, 0)
	sw2 := keyed_sweep_expired(&kl, 1_000_000_000)
	testing.expect_value(t, sw2, 3)
	testing.expect_value(t, keyed_active_count(&kl), 0)
	testing.expect(t, keyed_allow(&kl, "a", 1_000_000_000).allowed)
	keyed_destroy(&kl)
	testing.expect_value(t, keyed_active_count(&kl), 0)
	keyed_destroy(&kl)

	bad: Keyed_Limiter
	testing.expect(t, !keyed_init(&bad, Rate{}, 4))
	testing.expect(t, !keyed_init(&bad, rate, 0))
	testing.expect(t, !keyed_allow(&bad, "x", 0).allowed)
	testing.expect(t, !keyed_init(nil, rate, 4))
}

@(test)
test_keyed_eviction_and_shift :: proc(t: ^testing.T) {
	rate, ok := rate_per_second(1, 0)
	testing.expect(t, ok)
	kl: Keyed_Limiter
	testing.expect(t, keyed_init(&kl, rate, 2))
	defer keyed_destroy(&kl)

	testing.expect(t, keyed_allow(&kl, "k1", 0).allowed)
	testing.expect(t, keyed_allow(&kl, "k2", 100).allowed)
	testing.expect(t, keyed_allow(&kl, "k3", 100).allowed)
	testing.expect_value(t, keyed_active_count(&kl), 2)
	reject := keyed_allow(&kl, "k2", 100)
	testing.expect(t, !reject.allowed)
	testing.expect_value(t, reject.retry_after_ns, i64(1_000_000_000))
	testing.expect(t, keyed_allow(&kl, "k1", 100).allowed)

	// Sweep removes expired keys while preserving surviving state through shifts.
	kl2: Keyed_Limiter
	testing.expect(t, keyed_init(&kl2, rate, 4))
	defer keyed_destroy(&kl2)
	names := [4]string{"alpha", "beta", "gamma", "delta"}
	for name in names {
		testing.expect(t, keyed_allow(&kl2, name, 0).allowed)
	}
	testing.expect(t, keyed_allow(&kl2, "beta", 1_000_000_000).allowed)
	removed := keyed_sweep_expired(&kl2, 1_000_000_000)
	testing.expect_value(t, removed, 3)
	testing.expect_value(t, keyed_active_count(&kl2), 1)
	kept := keyed_allow(&kl2, "beta", 1_000_000_000)
	testing.expect(t, !kept.allowed)
	testing.expect_value(t, kept.retry_after_ns, i64(1_000_000_000))
	testing.expect(t, keyed_allow(&kl2, "alpha", 1_000_000_000).allowed)
}

@(private)
write_index_key :: proc(buf: ^[16]u8, value: int) -> string {
	n := len(buf)
	v := value
	if v == 0 {
		n -= 1
		buf[n] = '0'
		return string(buf[n:])
	}
	for v > 0 {
		n -= 1
		buf[n] = u8('0' + (v % 10))
		v /= 10
	}
	return string(buf[n:])
}

@(test)
test_keyed_capacity_10000_and_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old_allocator

	rate, ok := rate_per_second(1, 0)
	testing.expect(t, ok)
	kl: Keyed_Limiter
	testing.expect(t, keyed_init(&kl, rate, 256))
	defer keyed_destroy(&kl)
	g := gcra_init(rate)
	ag := atomic_gcra_init(rate)
	b := bucket_init(rate)

	before := track.total_allocation_count
	key_buf: [16]u8
	for i in 0 ..< 10_000 {
		key := write_index_key(&key_buf, i)
		_ = keyed_allow(&kl, key, 0)
		_ = gcra_allow(&g, i64(i) * 1_000_000)
		_ = atomic_gcra_allow(&ag, i64(i) * 1_000_000)
		_ = bucket_allow(&b, i64(i) * 1_000_000)
	}
	after := track.total_allocation_count
	context.allocator = old_allocator
	testing.expect_value(t, after - before, i64(0))
	testing.expect_value(t, keyed_active_count(&kl), 256)
	testing.expect(t, len(kl.slots) == 256)
}
