package mysql

import "core:testing"

@(test)
test_pool_defaults_lifo_and_stale_handles :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p), Error.None)
	testing.expect_value(t, p.cfg.max_size, POOL_DEFAULT_MAX_SIZE)
	testing.expect_value(t, p.cfg.min_size, 0)
	testing.expect_value(t, p.cfg.check_delay_ms, POOL_DEFAULT_CHECK_DELAY_MS)
	testing.expect_value(t, p.cfg.lifetime_ms, POOL_DEFAULT_LIFETIME_MS)
	testing.expect_value(t, p.cfg.idle_timeout_ms, POOL_DEFAULT_IDLE_TIMEOUT_MS)
	testing.expect_value(t, p.cfg.query_wait_timeout_ms, POOL_DEFAULT_QUERY_WAIT_MS)
	testing.expect_value(t, p.cfg.connect_timeout_ms, POOL_DEFAULT_CONNECT_TIMEOUT_MS)
	testing.expect_value(t, p.cfg.jitter_percent, POOL_DEFAULT_JITTER_PERCENT)
	testing.expect(t, p.cfg.reserve_pool_size == 0, "reserve off by default")

	r1, e1 := pool_checkout(&p, 1000)
	testing.expect(t, e1 == .None && r1.action == .Connect, "first connect")
	r2, e2 := pool_checkout(&p, 1000)
	testing.expect(t, e2 == .None && r2.action == .Connect, "second connect")
	testing.expect(t, r1.handle != r2.handle, "distinct handles")
	conn1, ok1 := pool_conn_id(&p, r1.handle)
	conn2, ok2 := pool_conn_id(&p, r2.handle)
	testing.expect(t, ok1 && ok2 && conn1 != conn2, "conn ids")
	testing.expect_value(t, pool_in_use_count(&p), 2)

	testing.expect_value(t, pool_return(&p, r1.handle, 2000), Error.None)
	testing.expect_value(t, pool_return(&p, r2.handle, 3000), Error.None)
	testing.expect_value(t, pool_in_use_count(&p), 2)

	r3, e3 := pool_checkout(&p, 4000)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, r3.handle, r2.handle)
	testing.expect_value(t, r3.action, Pool_Action.Reset)
	testing.expect_value(t, pool_reset_done(&p, r3.handle), Error.None)
	r4, e4 := pool_checkout(&p, 4000)
	testing.expect(t, e4 == .None && r4.handle == r1.handle && r4.action == .Reset, "lifo second")

	// Discard and stale handle checks.
	testing.expect_value(t, pool_discard(&p, r3.handle), Error.None)
	testing.expect_value(t, pool_return(&p, r3.handle, 5000), Error.Pool_Invalid_Handle)
	testing.expect_value(t, pool_reset_done(&p, r3.handle), Error.Pool_Invalid_Handle)
	_, stale_ok := pool_conn_id(&p, r3.handle)
	testing.expect_value(t, stale_ok, false)
	r5, e5 := pool_checkout(&p, 5000)
	testing.expect(t, e5 == .None && r5.action == .Connect, "replacement connect")
	testing.expect_value(t, r5.handle.index, r3.handle.index)
	testing.expect(t, r5.handle.generation != r3.handle.generation, "generation bumps")
	testing.expect_value(t, pool_return(&p, r4.handle, 5000), Error.None)
	testing.expect_value(t, pool_return(&p, r5.handle, 5000), Error.None)
}

@(test)
test_pool_waiters_fifo_and_timeout :: proc(t: ^testing.T) {
	p: Pool
	cfg := Pool_Config{
		max_size = 1,
		query_wait_timeout_ms = 5000,
		lifetime_ms = 100_000,
		idle_timeout_ms = 100_000,
		check_delay_ms = 30_000,
		jitter_seed = 99,
	}
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	base := i64(1000)
	r1, e1 := pool_checkout(&p, base)
	testing.expect(t, e1 == .None && r1.action == .Connect, "initial connect")
	r2, e2 := pool_checkout(&p, base + 10)
	testing.expect(t, e2 == .None && r2.action == .Wait, "first waiter")
	r3, e3 := pool_checkout(&p, base + 20)
	testing.expect(t, e3 == .None && r3.action == .Wait, "second waiter")
	testing.expect(t, r2.waiter != r3.waiter, "distinct waiter handles")
	w2poll, w2err := pool_waiter_poll(&p, r2.waiter, base + 30)
	testing.expect(t, w2err == .None && w2poll.action == .Wait, "still waiting")

	// Return hands connection to oldest waiter (FIFO).
	testing.expect_value(t, pool_return(&p, r1.handle, base + 40), Error.None)
	assigned2, a2err := pool_waiter_poll(&p, r2.waiter, base + 50)
	testing.expect_value(t, a2err, Error.None)
	testing.expect(t, assigned2.action == .Reset && assigned2.handle == r1.handle, "oldest gets conn")
	still3, s3err := pool_waiter_poll(&p, r3.waiter, base + 50)
	testing.expect(t, s3err == .None && still3.action == .Wait, "second still waits")
	testing.expect_value(t, pool_reset_done(&p, assigned2.handle), Error.None)
	testing.expect_value(t, pool_return(&p, assigned2.handle, base + 60), Error.None)
	assigned3, a3err := pool_waiter_poll(&p, r3.waiter, base + 70)
	testing.expect_value(t, a3err, Error.None)
	testing.expect(t, assigned3.action == .Reset && assigned3.handle == r1.handle, "second gets next")
	testing.expect_value(t, pool_reset_done(&p, assigned3.handle), Error.None)

	// Waiter timeout while the only connection is busy.
	r4, e4 := pool_checkout(&p, base + 100)
	testing.expect(t, e4 == .None && r4.action == .Wait, "waiter for timeout")
	t4, t4err := pool_waiter_poll(&p, r4.waiter, base + 100 + 4999)
	testing.expect(t, t4err == .None && t4.action == .Wait, "not timed out yet")
	_, t4err = pool_waiter_poll(&p, r4.waiter, base + 100 + 5000)
	testing.expect_value(t, t4err, Error.Pool_Wait_Timeout)
	_, inv_err := pool_waiter_poll(&p, Pool_Waiter_Handle{index = 999, generation = 1}, base)
	testing.expect_value(t, inv_err, Error.Pool_Invalid_Handle)
	testing.expect_value(t, pool_return(&p, assigned3.handle, base + 6000), Error.None)
}

@(test)
test_pool_jitter_lifetime_and_idle_reap :: proc(t: ^testing.T) {
	// Lifetime jitter is within 75%..100% of configured lifetime.
	p: Pool
	cfg := Pool_Config{
		max_size = 8,
		lifetime_ms = 1000,
		idle_timeout_ms = 10_000_000,
		query_wait_timeout_ms = 10_000,
		jitter_percent = 25,
		jitter_seed = 42,
	}
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	handles: [3]Pool_Handle = ---
	for i in 0 ..< 3 {
		r, err := pool_checkout(&p, 0)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, r.action, Pool_Action.Connect)
		handles[i] = r.handle
		exp, ok := pool_slot_expires_ms(&p, r.handle)
		testing.expect(t, ok, "expires present")
		testing.expect(t, exp >= 750 && exp <= 1000, "jitter range")
	}
	e0, _ := pool_slot_expires_ms(&p, handles[0])
	e1, _ := pool_slot_expires_ms(&p, handles[1])
	e2, _ := pool_slot_expires_ms(&p, handles[2])
	testing.expect(t, e0 != e1 || e1 != e2, "jitter varies")
	for h in handles {
		testing.expect_value(t, pool_return(&p, h, 100), Error.None)
	}
	closed, rerr := pool_reap(&p, 1000)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, closed, 3)
	testing.expect_value(t, pool_in_use_count(&p), 0)
	seen: [3]u64 = {}
	for i in 0 ..< 3 {
		cid, ok := pool_take_closed(&p)
		testing.expect(t, ok && cid != 0, "closed id recorded")
		seen[i] = cid
	}
	testing.expect(t, seen[0] != seen[1] && seen[1] != seen[2], "unique closed ids")
	_, empty_ok := pool_take_closed(&p)
	testing.expect_value(t, empty_ok, false)
	// Stale handles after reap.
	testing.expect_value(t, pool_return(&p, handles[0], 2000), Error.Pool_Invalid_Handle)

	// Idle timeout keeps min_size idle connections.
	cfg2 := Pool_Config{
		max_size = 4,
		min_size = 1,
		lifetime_ms = 10_000_000,
		idle_timeout_ms = 500,
		query_wait_timeout_ms = 10_000,
		jitter_seed = 7,
	}
	testing.expect_value(t, pool_init(&p, cfg2), Error.None)
	returned: [3]Pool_Handle = ---
	for i in 0 ..< 3 {
		r, err := pool_checkout(&p, 0)
		testing.expect(t, err == .None && r.action == .Connect, "idle connect")
		returned[i] = r.handle
	}
	for h in returned {
		testing.expect_value(t, pool_return(&p, h, 10), Error.None)
	}
	closed, rerr = pool_reap(&p, 600)
	testing.expect(t, rerr == .None && closed == 2, "idle reap keeps min_size")
	testing.expect_value(t, pool_in_use_count(&p), 1)
	kept, ke := pool_checkout(&p, 700)
	testing.expect(t, ke == .None && kept.action == .Reset, "kept idle checked out")
	testing.expect_value(t, pool_reset_done(&p, kept.handle), Error.None)
	testing.expect_value(t, pool_return(&p, kept.handle, 710), Error.None)
	closed, rerr = pool_reap(&p, 2000)
	testing.expect(t, rerr == .None && closed == 0, "min_size protected from idle timeout")
	testing.expect_value(t, pool_in_use_count(&p), 1)
}

@(test)
test_pool_uninitialized_and_waiter_queue_full :: proc(t: ^testing.T) {
	zero: Pool
	_, e := pool_checkout(&zero, 0)
	testing.expect_value(t, e, Error.Invalid_State)
	testing.expect_value(t, pool_return(&zero, Pool_Handle{index = 0, generation = 1}, 0), Error.Invalid_State)
	testing.expect_value(t, pool_reset_done(&zero, Pool_Handle{index = 0, generation = 1}), Error.Invalid_State)
	p: Pool
	testing.expect_value(t, pool_init(&p, Pool_Config{max_size = 1}), Error.None)
	r, ok := pool_checkout(&p, 0)
	testing.expect(t, ok == .None && r.action == .Connect, "busy slot")
	// Fill every waiter slot; the next checkout gets Pool_Full.
	for _ in 0 ..< POOL_MAX_SLOTS {
		_, we := pool_checkout(&p, 1)
		testing.expect_value(t, we, Error.None)
	}
	_, full_err := pool_checkout(&p, 2)
	testing.expect_value(t, full_err, Error.Pool_Full)
	testing.expect_value(t, pool_return(&p, r.handle, 3), Error.None)
}
