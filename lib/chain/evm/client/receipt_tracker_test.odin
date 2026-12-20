package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
rt_hash :: proc(v: u8) -> types.Hash {
	h: types.Hash
	h[0] = v
	h[31] = v
	return h
}

@(private)
rt_snapshot :: proc(tx, block_hash: types.Hash, block: u64) -> Receipt_Snapshot {
	return Receipt_Snapshot{
		tx_hash      = tx,
		block_number = block,
		block_hash   = block_hash,
	}
}

@(private)
rt_config :: proc(
	tx: types.Hash,
	confirmations, poll_ms, deadline_ms: u64,
	head_source := Receipt_Head_Source.Request,
) -> Receipt_Tracker_Config {
	return Receipt_Tracker_Config{
		tx_hash          = tx,
		confirmations    = confirmations,
		poll_interval_ms = poll_ms,
		deadline_ms      = deadline_ms,
		head_source      = head_source,
	}
}

@(private)
rt_receipt :: proc(id, now: u64, receipt: Maybe(Receipt_Snapshot)) -> Receipt_Event {
	return Receipt_Event{request_id = id, now_ms = now, receipt = receipt}
}

@(private)
rt_head :: proc(id, now, number: u64) -> Head_Event {
	return Head_Event{request_id = id, now_ms = now, number = number}
}

@(private)
rt_expect_request :: proc(
	t: ^testing.T,
	action: Receipt_Action,
	kind: Receipt_Action_Kind,
	id, wait_until: u64,
) {
	testing.expect_value(t, action.kind, kind)
	testing.expect_value(t, action.request_id, id)
	testing.expect_value(t, action.wait_until_ms, wait_until)
}

@(private)
rt_expect_wait :: proc(t: ^testing.T, action: Receipt_Action, until: u64) {
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Wait)
	testing.expect_value(t, action.wait_until_ms, until)
}

@(test)
test_receipt_tracker_zero_value_and_layout :: proc(t: ^testing.T) {
	// Bounded constant state: one hash, one candidate hash and scalar fields.
	testing.expect(t, size_of(Receipt_Tracker) <= 160)
	testing.expect(t, size_of(Receipt_Action) <= 64)
	testing.expect(t, size_of(Receipt_Snapshot) == size_of(types.Hash) * 2 + size_of(u64))

	tr: Receipt_Tracker
	testing.expect_value(t, receipt_tracker_on_tick(&tr, 10).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, nil)).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_on_new_head(&tr, rt_head(0, 10, 5)).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_cancel(&tr).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_start(nil, rt_config(rt_hash(1), 1, 10, 100), 0).kind,
		Receipt_Action_Kind.None)
}

@(test)
test_receipt_tracker_confirms_after_recheck :: proc(t: ^testing.T) {
	tx := rt_hash(1)
	block_hash := rt_hash(2)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)

	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 42)))
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)

	// Duplicate response for the first request is stale while request 2 is
	// outstanding: no new request, no confirmation.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 12, rt_snapshot(tx, block_hash, 42)))
	rt_expect_wait(t, action, 1000)

	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 20, rt_snapshot(tx, block_hash, 42)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
	testing.expect_value(t, action.block_number, u64(42))
	testing.expect_value(t, action.block_hash, block_hash)

	testing.expect_value(t, receipt_tracker_on_tick(&tr, 30).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_cancel(&tr).kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_on_receipt(&tr, rt_receipt(2, 40, nil)).kind,
		Receipt_Action_Kind.None)
}

@(test)
test_receipt_tracker_outstanding_and_missing_retry :: proc(t: ^testing.T) {
	tx := rt_hash(10)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)

	// Timer fires while request 1 is outstanding: keep waiting, never repeat.
	action = receipt_tracker_on_tick(&tr, 100)
	rt_expect_wait(t, action, 1000)
	testing.expect_value(t, tr.outstanding_id, u64(1))

	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 150, nil))
	rt_expect_wait(t, action, 250)
	testing.expect_value(t, tr.outstanding_id, u64(0))

	// Early timer does not issue the retry.
	action = receipt_tracker_on_tick(&tr, 200)
	rt_expect_wait(t, action, 250)
	testing.expect_value(t, tr.outstanding_id, u64(0))

	action = receipt_tracker_on_tick(&tr, 250)
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)

	// Stale observed response for request 1 cannot be adopted or confirmed.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 260, rt_snapshot(tx, rt_hash(11), 5)))
	rt_expect_wait(t, action, 1000)
	testing.expect_value(t, tr.has_candidate, false)

	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 300, nil))
	rt_expect_wait(t, action, 400)
	action = receipt_tracker_on_tick(&tr, 400)
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)

	// A request that never answers ends at the deadline, not in a retry loop.
	action = receipt_tracker_on_tick(&tr, 1000)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 1001, rt_snapshot(tx, rt_hash(11), 5)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.None)
}

@(test)
test_receipt_tracker_depth_head_requests_and_recheck :: proc(t: ^testing.T) {
	tx := rt_hash(20)
	block_hash := rt_hash(21)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 3, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)

	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 2, 1000)

	// No duplicate head request while request 2 is outstanding.
	action = receipt_tracker_on_tick(&tr, 100)
	rt_expect_wait(t, action, 1000)

	action = receipt_tracker_on_new_head(&tr, rt_head(2, 110, 101))
	rt_expect_wait(t, action, 210)

	// Stale head response is ignored.
	action = receipt_tracker_on_new_head(&tr, rt_head(1, 150, 200))
	rt_expect_wait(t, action, 210)
	testing.expect_value(t, tr.head_number, u64(101))

	action = receipt_tracker_on_tick(&tr, 210)
	rt_expect_request(t, action, .Request_Head, 3, 1000)

	action = receipt_tracker_on_new_head(&tr, rt_head(3, 220, 102))
	rt_expect_request(t, action, .Request_Receipt, 4, 1000)

	action = receipt_tracker_on_receipt(&tr, rt_receipt(4, 230, rt_snapshot(tx, block_hash, 100)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
	testing.expect_value(t, action.block_number, u64(100))
	testing.expect_value(t, action.block_hash, block_hash)
}

@(test)
test_receipt_tracker_reorg_before_confirmation :: proc(t: ^testing.T) {
	tx := rt_hash(30)
	hash_a := rt_hash(31)
	hash_b := rt_hash(32)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, hash_a, 10)))
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)

	// Reorg changed the receipt block hash: never confirm the old candidate.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 20, rt_snapshot(tx, hash_b, 10)))
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 30, rt_snapshot(tx, hash_b, 10)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
	testing.expect_value(t, action.block_hash, hash_b)

	// Recheck returns null: drop the candidate and poll again.
	tr2: Receipt_Tracker
	action = receipt_tracker_start(&tr2, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr2, rt_receipt(1, 10, rt_snapshot(tx, hash_a, 10)))
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)
	action = receipt_tracker_on_receipt(&tr2, rt_receipt(2, 20, nil))
	rt_expect_wait(t, action, 120)
	action = receipt_tracker_on_tick(&tr2, 120)
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)
}

@(test)
test_receipt_tracker_head_reorg_and_depth_loss :: proc(t: ^testing.T) {
	tx := rt_hash(40)
	block_hash := rt_hash(41)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 3, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 2, 1000)

	// Head below the receipt block signals a reorg. The head response is
	// invalidated and the stale response for request 2 is ignored.
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 20, 50))
	rt_expect_wait(t, action, 120)
	action = receipt_tracker_on_new_head(&tr, rt_head(2, 30, 200))
	rt_expect_wait(t, action, 120)
	action = receipt_tracker_on_tick(&tr, 120)
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)

	// Receipt seen again, head reaches depth, then a shorter head arrives
	// while the recheck is outstanding: must not confirm at insufficient depth.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 130, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 4, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(4, 140, 102))
	rt_expect_request(t, action, .Request_Receipt, 5, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 150, 100))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(5, 160, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 6, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(6, 170, 102))
	rt_expect_request(t, action, .Request_Receipt, 7, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(7, 180, rt_snapshot(tx, block_hash, 100)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
}

@(test)
test_receipt_tracker_push_head_source :: proc(t: ^testing.T) {
	tx := rt_hash(50)
	block_hash := rt_hash(51)
	tr: Receipt_Tracker
	action := receipt_tracker_start(
		&tr,
		rt_config(tx, 2, 100, 1000, Receipt_Head_Source.Push),
		0,
	)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 10)))
	rt_expect_wait(t, action, 1000)

	action = receipt_tracker_on_new_head(&tr, rt_head(0, 20, 10))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 30, 11))
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 40, rt_snapshot(tx, block_hash, 10)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
}

@(test)
test_receipt_tracker_cancel_and_restart_ids :: proc(t: ^testing.T) {
	tx := rt_hash(60)
	block_hash := rt_hash(61)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_cancel(&tr)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Cancelled)

	// Late response and repeated cancel are ignored.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 1)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.None)
	testing.expect_value(t, receipt_tracker_cancel(&tr).kind, Receipt_Action_Kind.None)

	// Restart keeps request ids monotonic, so the old response stays stale.
	action = receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 20, rt_snapshot(tx, block_hash, 1)))
	rt_expect_wait(t, action, 1000)
	testing.expect_value(t, tr.has_candidate, false)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 30, rt_snapshot(tx, block_hash, 1)))
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 40, rt_snapshot(tx, block_hash, 1)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)

	// Start while active leaves state untouched.
	tr2: Receipt_Tracker
	action = receipt_tracker_start(&tr2, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_start(&tr2, rt_config(rt_hash(99), 1, 10, 20), 5)
	rt_expect_wait(t, action, 1000)
	testing.expect_value(t, tr2.tx_hash, tx)
	testing.expect_value(t, tr2.next_request_id, u64(2))
}

@(test)
test_receipt_tracker_deadline_and_checked_arithmetic :: proc(t: ^testing.T) {
	tx := rt_hash(70)
	block_hash := rt_hash(71)

	// Deadline already reached at start.
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 50), 50)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)

	// Response at the exact deadline times out.
	action = receipt_tracker_start(&tr, rt_config(tx, 1, 100, 100), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 100)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 100, rt_snapshot(tx, block_hash, 1)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)

	// Next poll is clamped to the deadline, then times out.
	action = receipt_tracker_start(&tr, rt_config(tx, 1, 100, 250), 0)
	rt_expect_request(t, action, .Request_Receipt, 2, 250)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 200, nil))
	rt_expect_wait(t, action, 250)
	action = receipt_tracker_on_tick(&tr, 250)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)

	// Zero timestamps and timer overflow are handled without wrapping.
	deadline, deadline_ok := receipt_tracker_make_deadline(max(u64) - 5, 10)
	testing.expect(t, !deadline_ok)
	testing.expect_value(t, deadline, max(u64))
	deadline, deadline_ok = receipt_tracker_make_deadline(10, 5)
	testing.expect(t, deadline_ok)
	testing.expect_value(t, deadline, u64(15))

	near_max := max(u64) - 20
	action = receipt_tracker_start(&tr, rt_config(tx, 1, 100, max(u64)), near_max)
	rt_expect_request(t, action, .Request_Receipt, 3, max(u64))
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, near_max + 5, nil))
	rt_expect_wait(t, action, max(u64))
	action = receipt_tracker_on_tick(&tr, max(u64))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)

	// Confirmations 0 normalizes to 1; poll 0 normalizes to default.
	action = receipt_tracker_start(&tr, rt_config(tx, 0, 0, 5000), 0)
	rt_expect_request(t, action, .Request_Receipt, 4, 5000)
	testing.expect_value(t, tr.confirmations, u64(1))
	testing.expect_value(t, tr.poll_interval_ms, DEFAULT_RECEIPT_POLL_INTERVAL_MS)
}

@(test)
test_receipt_tracker_rpc_snapshot_and_wrong_tx :: proc(t: ^testing.T) {
	tx := rt_hash(80)
	block_hash := rt_hash(81)
	rec := rpc.Receipt{
		transaction_hash = tx,
		block_number     = 12,
		block_hash       = block_hash,
	}
	snapshot, ok := receipt_snapshot_from_rpc(rec).?
	testing.expect(t, ok)
	testing.expect_value(t, snapshot.tx_hash, tx)
	testing.expect_value(t, snapshot.block_number, u64(12))
	testing.expect_value(t, snapshot.block_hash, block_hash)

	no_fields := rpc.Receipt{transaction_hash = tx}
	_, missing_ok := receipt_snapshot_from_rpc(no_fields).?
	testing.expect(t, !missing_ok)

	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	// A receipt for another transaction is rejected like a missing receipt.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(rt_hash(99), block_hash, 12)))
	rt_expect_wait(t, action, 110)
	testing.expect_value(t, tr.has_candidate, false)
}

@(test)
test_receipt_tracker_zero_allocations :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	old_allocator := context.allocator
	context.allocator = tracked

	tx := rt_hash(90)
	block_hash := rt_hash(91)
	tr: Receipt_Tracker
	confirmed_count := 0
	for iter in 0 ..< 64 {
		now := u64(iter) * 1000
		deadline := now + 500
		action := receipt_tracker_start(&tr, rt_config(tx, 3, 50, deadline), now)
		receipt_id := action.request_id
		action = receipt_tracker_on_receipt(
			&tr,
			rt_receipt(receipt_id, now + 10, rt_snapshot(tx, block_hash, 100)),
		)
		head_id := action.request_id
		action = receipt_tracker_on_new_head(&tr, rt_head(head_id, now + 20, 101))
		action = receipt_tracker_on_tick(&tr, action.wait_until_ms)
		head_id = action.request_id
		action = receipt_tracker_on_new_head(&tr, rt_head(head_id, now + 30, 102))
		receipt_id = action.request_id
		action = receipt_tracker_on_receipt(
			&tr,
			rt_receipt(receipt_id, now + 40, rt_snapshot(tx, block_hash, 100)),
		)
		if action.kind == .Confirmed {
			confirmed_count += 1
		}
		// Cancel and ignore one late stale response per iteration.
		_ = receipt_tracker_cancel(&tr)
		_ = receipt_tracker_on_receipt(
			&tr,
			rt_receipt(receipt_id, now + 50, rt_snapshot(tx, block_hash, 100)),
		)
	}
	allocations := track.total_allocation_count
	allocated_bytes := track.total_memory_allocated
	current_bytes := track.current_memory_allocated
	context.allocator = old_allocator

	testing.expect_value(t, confirmed_count, 64)
	testing.expect_value(t, allocations, i64(0))
	testing.expect_value(t, allocated_bytes, i64(0))
	testing.expect_value(t, current_bytes, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_receipt_tracker_pushed_head_supersedes_head_request :: proc(t: ^testing.T) {
	tx := rt_hash(95)
	block_hash := rt_hash(96)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 2, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 10)))
	rt_expect_request(t, action, .Request_Head, 2, 1000)

	// Pushed head reaches depth while request 2 is outstanding: move to
	// recheck and ignore the late head response as stale.
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 20, 11))
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(2, 30, 12))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 40, rt_snapshot(tx, block_hash, 10)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
}

@(test)
test_receipt_tracker_request_id_exhaustion :: proc(t: ^testing.T) {
	tx := rt_hash(97)
	tr: Receipt_Tracker
	tr.next_request_id = max(u64)
	action := receipt_tracker_start(&tr, rt_config(tx, 1, 100, 1000), 0)
	rt_expect_request(t, action, .Request_Receipt, max(u64), 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(max(u64), 10, nil))
	rt_expect_wait(t, action, 110)
	// Never wrap around to id 1 and collide with an old response.
	action = receipt_tracker_on_tick(&tr, 110)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)
	testing.expect_value(t, tr.next_request_id, u64(0))
}

@(test)
test_receipt_tracker_recheck_change_invalidates_head :: proc(t: ^testing.T) {
	tx := rt_hash(101)
	hash_a := rt_hash(102)
	hash_b := rt_hash(103)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 2, 100, 2000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 2000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, hash_a, 100)))
	rt_expect_request(t, action, .Request_Head, 2, 2000)
	action = receipt_tracker_on_new_head(&tr, rt_head(2, 20, 101))
	rt_expect_request(t, action, .Request_Receipt, 3, 2000)

	// Changed recheck receipt invalidates the old head. The replacement
	// candidate must wait for fresh head evidence before its recheck.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 30, rt_snapshot(tx, hash_b, 100)))
	rt_expect_request(t, action, .Request_Head, 4, 2000)
	testing.expect_value(t, tr.head_known, false)
	action = receipt_tracker_on_new_head(&tr, rt_head(4, 40, 101))
	rt_expect_request(t, action, .Request_Receipt, 5, 2000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(5, 50, rt_snapshot(tx, hash_b, 100)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
	testing.expect_value(t, action.block_hash, hash_b)
}

@(test)
test_receipt_tracker_recheck_missing_invalidates_head :: proc(t: ^testing.T) {
	tx := rt_hash(104)
	block_hash := rt_hash(105)
	tr: Receipt_Tracker
	action := receipt_tracker_start(&tr, rt_config(tx, 2, 100, 2000), 0)
	rt_expect_request(t, action, .Request_Receipt, 1, 2000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 10, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 2, 2000)
	action = receipt_tracker_on_new_head(&tr, rt_head(2, 20, 101))
	rt_expect_request(t, action, .Request_Receipt, 3, 2000)

	// Missing recheck receipt invalidates the old head and polls again.
	action = receipt_tracker_on_receipt(&tr, rt_receipt(3, 30, nil))
	rt_expect_wait(t, action, 130)
	testing.expect_value(t, tr.head_known, false)
	action = receipt_tracker_on_tick(&tr, 130)
	rt_expect_request(t, action, .Request_Receipt, 4, 2000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(4, 140, rt_snapshot(tx, block_hash, 100)))
	rt_expect_request(t, action, .Request_Head, 5, 2000)
	action = receipt_tracker_on_new_head(&tr, rt_head(5, 150, 101))
	rt_expect_request(t, action, .Request_Receipt, 6, 2000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(6, 160, rt_snapshot(tx, block_hash, 100)))
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)
}

@(test)
test_receipt_tracker_push_missing_waits_for_new_head :: proc(t: ^testing.T) {
	tx := rt_hash(106)
	block_hash := rt_hash(107)
	tr: Receipt_Tracker
	action := receipt_tracker_start(
		&tr,
		rt_config(tx, 1, 10, 1000, Receipt_Head_Source.Push),
		0,
	)
	rt_expect_request(t, action, .Request_Receipt, 1, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(1, 20, nil))
	rt_expect_wait(t, action, 1000)

	// Timer ticks do not schedule periodic receipt retry polls in Push mode.
	action = receipt_tracker_on_tick(&tr, 30)
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_tick(&tr, 500)
	rt_expect_wait(t, action, 1000)
	testing.expect_value(t, tr.outstanding_id, u64(0))

	// One fresh pushed head triggers one receipt request while missing.
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 600, 42))
	rt_expect_request(t, action, .Request_Receipt, 2, 1000)
	// Another head while request 2 is outstanding does not repeat it.
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 610, 43))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_receipt(&tr, rt_receipt(2, 620, nil))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 630, 44))
	rt_expect_request(t, action, .Request_Receipt, 3, 1000)
	action = receipt_tracker_on_receipt(
		&tr,
		rt_receipt(3, 640, rt_snapshot(tx, block_hash, 44)),
	)
	rt_expect_request(t, action, .Request_Receipt, 4, 1000)
	action = receipt_tracker_on_new_head(&tr, rt_head(0, 650, 45))
	rt_expect_wait(t, action, 1000)
	action = receipt_tracker_on_receipt(
		&tr,
		rt_receipt(4, 660, rt_snapshot(tx, block_hash, 44)),
	)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Confirmed)

	// Missing receipt in Push mode still times out at the global deadline.
	tr2: Receipt_Tracker
	action = receipt_tracker_start(
		&tr2,
		rt_config(tx, 1, 10, 100, Receipt_Head_Source.Push),
		0,
	)
	rt_expect_request(t, action, .Request_Receipt, 1, 100)
	action = receipt_tracker_on_receipt(&tr2, rt_receipt(1, 10, nil))
	rt_expect_wait(t, action, 100)
	action = receipt_tracker_on_tick(&tr2, 50)
	rt_expect_wait(t, action, 100)
	action = receipt_tracker_on_tick(&tr2, 100)
	testing.expect_value(t, action.kind, Receipt_Action_Kind.Timed_Out)
}
