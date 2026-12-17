// Pool policy, LIFO, FIFO waiter, jitter and sweep tests.
package postgres

import "core:testing"

// --- pool ---

@(private)
release_ok :: proc(t: ^testing.T, p: ^Pool, h: Pool_Handle, now: i64) {
	ev, err := pool_release(p, h, now)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, ev == nil, "release not evicted")
}

@(test)
test_pool_lifo_stale_check_and_stats :: proc(t: ^testing.T) {
	p: Pool
	cfg := DEFAULT_POOL_CONFIG
	cfg.max_size = 3
	cfg.check_delay_ms = 30_000
	cfg.jitter_seed = 1
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	c1 := rawptr(uintptr(0x1001))
	c2 := rawptr(uintptr(0x1002))
	now := i64(1000)
	r1, e1 := pool_acquire(&p, now)
	testing.expect(t, e1 == .None && r1.action == .Connect, "connect slot 1")
	testing.expect_value(t, pool_attach(&p, r1.handle, c1, now), Error.None)
	r2, e2 := pool_acquire(&p, now)
	testing.expect(t, e2 == .None && r2.action == .Connect, "connect slot 2")
	testing.expect_value(t, pool_attach(&p, r2.handle, c2, now), Error.None)
	testing.expect_value(t, pool_stats(&p).checked_out, 2)
	ev1, er1 := pool_release(&p, r1.handle, now + 10)
	testing.expect(t, er1 == .None && ev1 == nil, "release 1")
	ev2, er2 := pool_release(&p, r2.handle, now + 20)
	testing.expect(t, er2 == .None && ev2 == nil, "release 2")
	r3, e3 := pool_acquire(&p, now + 20 + 1000)
	testing.expect(t, e3 == .None && r3.action == .Acquired && r3.connection == c2, "lifo newest")
	testing.expect_value(t, r3.need_check, false)
	// Stale handle from before re-checkout must be rejected.
	_, stale := pool_release(&p, r2.handle, now + 2000)
	testing.expect_value(t, stale, Error.Pool_Invalid_Handle)
	_, stale2 := pool_discard(&p, r2.handle)
	testing.expect_value(t, stale2, Error.Pool_Invalid_Handle)
	release_ok(t, &p, r3.handle, now + 2000)
	r4, e4 := pool_acquire(&p, now + 40000)
	testing.expect(t, e4 == .None && r4.action == .Acquired && r4.connection == c2, "reuse")
	testing.expect_value(t, r4.need_check, true)
	conn, derr := pool_discard(&p, r4.handle)
	testing.expect(t, derr == .None && conn == c2, "discard returns conn")
	r5, e5 := pool_acquire(&p, now + 41000)
	testing.expect(t, e5 == .None && r5.action == .Acquired && r5.connection == c1, "second idle")
	release_ok(t, &p, r5.handle, now + 42000)
	testing.expect_value(t, pool_stats(&p).idle, 1)
	destroyed := pool_destroy(&p)
	testing.expect_value(t, len(destroyed), 1)
	testing.expect(t, destroyed[0].connection == c1, "destroy returns conn")
}

@(test)
test_pool_lifetime_jitter_idle_and_min_size :: proc(t: ^testing.T) {
	p: Pool
	cfg := DEFAULT_POOL_CONFIG
	cfg.max_size = 4
	cfg.min_size = 1
	cfg.max_lifetime_ms = 100_000
	cfg.idle_timeout_ms = 1_000
	cfg.lifetime_jitter_pct = 25
	cfg.jitter_seed = 0xABCDEF
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	now := i64(10_000)
	handles: [3]Pool_Handle
	conns: [3]rawptr
	for i in 0 ..< 3 {
		conns[i] = rawptr(uintptr(0x2000 + i))
		r, e := pool_acquire(&p, now)
		testing.expect(t, e == .None && r.action == .Connect, "connect")
		testing.expect_value(t, pool_attach(&p, r.handle, conns[i], now), Error.None)
		handles[i] = r.handle
	}
	// Deadline is within [max_lifetime, 1.25 * max_lifetime].
	d0 := p.slots[int(u32(u64(handles[0])))].deadline_ms - p.slots[int(u32(u64(handles[0])))].created_ms
	d1 := p.slots[int(u32(u64(handles[1])))].deadline_ms - p.slots[int(u32(u64(handles[1])))].created_ms
	testing.expect(t, d0 >= 100_000 && d0 <= 125_000, "jitter range 0")
	testing.expect(t, d1 >= 100_000 && d1 <= 125_000, "jitter range 1")
	testing.expect(t, d0 != d1, "jitter differs")
	for i in 0 ..< 3 {
		ev, e := pool_release(&p, handles[i], now)
		testing.expect(t, e == .None && ev == nil, "release")
	}
	// Idle timeout evicts only above min_size.
	evicted := pool_sweep(&p, now + 2_000)
	testing.expect_value(t, len(evicted), 2)
	testing.expect_value(t, pool_stats(&p).total, 1)
	testing.expect_value(t, pool_stats(&p).idle, 1)
	// Remaining connection expires on max lifetime.
	evicted2 := pool_sweep(&p, now + 130_000)
	testing.expect_value(t, len(evicted2), 1)
	testing.expect_value(t, pool_stats(&p).total, 0)

	// No jitter gives exact lifetime.
	cfg.lifetime_jitter_pct = 0
	cfg.max_lifetime_ms = 5_000
	cfg.idle_timeout_ms = 0
	cfg.min_size = 0
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	r, e := pool_acquire(&p, 100)
	testing.expect(t, e == .None && r.action == .Connect, "no jitter connect")
	testing.expect_value(t, pool_attach(&p, r.handle, conns[0], 100), Error.None)
	release_ok(t, &p, r.handle, 100)
	idx := int(u32(u64(r.handle)))
	testing.expect_value(t, p.slots[idx].deadline_ms - p.slots[idx].created_ms, i64(5_000))
	evicted3 := pool_sweep(&p, 5_100)
	testing.expect_value(t, len(evicted3), 1)
}

@(test)
test_pool_fifo_waiter_timeout_and_reserve :: proc(t: ^testing.T) {
	p: Pool
	cfg := DEFAULT_POOL_CONFIG
	cfg.max_size = 1
	cfg.wait_timeout_ms = 1_000
	cfg.reserve_timeout_ms = 50
	cfg.reserve_size = 1
	cfg.jitter_seed = 3
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	conn1 := rawptr(uintptr(0x3001))
	conn2 := rawptr(uintptr(0x3002))
	r1, e1 := pool_acquire(&p, 100)
	testing.expect(t, e1 == .None && r1.action == .Connect, "acquire 1")
	testing.expect_value(t, pool_attach(&p, r1.handle, conn1, 100), Error.None)
	w2, ew2 := pool_acquire(&p, 110)
	testing.expect(t, ew2 == .None && w2.action == .Wait, "waiter 2")
	w3, ew3 := pool_acquire(&p, 120)
	testing.expect(t, ew3 == .None && w3.action == .Wait, "waiter 3")
	// Third waiter is not served before the front waiter.
	w3p, e3p := pool_acquire(&p, 130, w3.waiter)
	testing.expect(t, e3p == .None && w3p.action == .Wait, "fifo third waits")
	release_ok(t, &p, r1.handle, 130)
	w3p2, _ := pool_acquire(&p, 140, w3.waiter)
	testing.expect(t, w3p2.action == .Wait, "fifo third still waits")
	w2p, e2p := pool_acquire(&p, 140, w2.waiter)
	testing.expect(t, e2p == .None && w2p.action == .Acquired && w2p.connection == conn1, "front gets conn")
	release_ok(t, &p, w2p.handle, 150)
	w3p3, e3p3 := pool_acquire(&p, 160, w3.waiter)
	testing.expect(t, e3p3 == .None && w3p3.action == .Acquired && w3p3.connection == conn1, "third gets conn")
	release_ok(t, &p, w3p3.handle, 170)

	// Wait timeout.
	rb, eb := pool_acquire(&p, 1_000)
	testing.expect(t, eb == .None && rb.action == .Acquired, "reuse idle")
	wt, ewt := pool_acquire(&p, 1_010)
	testing.expect(t, ewt == .None && wt.action == .Wait, "timeout waiter")
	_, tex := pool_acquire(&p, 2_100, wt.waiter)
	testing.expect_value(t, tex, Error.Pool_Wait_Timeout)
	testing.expect_value(t, pool_stats(&p).waiting, 0)

	// Reserve opens an extra connection after reserve_timeout.
	wr, ewr := pool_acquire(&p, 3_000)
	testing.expect(t, ewr == .None && wr.action == .Wait, "reserve waiter")
	wr2, ewr2 := pool_acquire(&p, 3_020, wr.waiter)
	testing.expect(t, ewr2 == .None && wr2.action == .Wait, "reserve not yet")
	wr3, ewr3 := pool_acquire(&p, 3_060, wr.waiter)
	testing.expect(t, ewr3 == .None && wr3.action == .Connect, "reserve connect")
	testing.expect_value(t, pool_attach(&p, wr3.handle, conn2, 3_060), Error.None)
	testing.expect_value(t, pool_stats(&p).total, 2)
	_, _ = pool_release(&p, rb.handle, 3_070)
	_, _ = pool_release(&p, wr3.handle, 3_070)
	testing.expect_value(t, len(pool_sweep(&p, 3_080)), 0)
}
