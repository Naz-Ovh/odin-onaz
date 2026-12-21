package client

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(test)
test_recovery_revocation_invalidates_unconsumed_send :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	_, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok)
	send, err := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	testing.expect(t, err == nil && send.kind == .Send)
	testing.expect(t, origin_permissions_revoke(&env.perms, REC_TEST_ORIGIN))
	_, denied := async_tx_recovery_on_reply(&env.c, &env.r, env.caller, {})
	testing.expect(t, denied != nil)
	error_destroy(&denied, context.allocator)
	testing.expect(t, origin_permissions_grant(&env.perms, REC_TEST_ORIGIN, must_addr(ANVIL0_HEX)) == nil)
	id, body, stale := async_tx_begin(&env.s, send, &env.h.session, env.h.allocator)
	testing.expect(t, stale != nil && id == 0 && len(body) == 0)
	error_destroy(&stale, context.allocator)
	testing.expect(t, slot.present && slot.length > 0)
}

@(test)
test_async_tx_recovery_suspend_before_arm_and_cancel :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok && ev.kind == .Prepare && ev.action.kind == .None)

	// Boundary: save committed and registered, then Cancel before arm.
	_, cancel_err := async_tx_cancel(&env.s)
	testing.expect(t, cancel_err == nil)
	testing.expect(t, slot.present && slot.length > 0)
	_, clerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, types.Hash{})
	testing.expect(t, clerr != nil)
	error_destroy(&clerr, context.allocator)
	attempt, uerr := async_tx_recovery_unknown(&env.c, env.caller, 1, slot.bytes[:slot.length])
	testing.expect(t, uerr == nil && attempt.hash == ev.attempt.hash)
	cleanup, cerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, attempt.hash)
	testing.expect(t, cerr == nil)
	testing.expect(t, rec_test_slot_tombstone(&slot, cleanup))
	testing.expect(t, slot.present && slot.length == 0)
	_ = commit

	// Boundary: armed but suspended before begin; Cancel leaves slot unresolved.
	env2: Rec_Test_Env
	defer rec_test_env_destroy(&env2)
	testing.expect(t, rec_test_env_new(t, &env2))
	slot2: Rec_Test_Slot
	ev2, commit2, ok2 := rec_test_prepare_slot(&env2, &slot2)
	testing.expect(t, ok2)
	armed2, aerr := async_tx_recovery_arm(&env2.c, &env2.r, env2.caller, commit2)
	testing.expect(t, aerr == nil && armed2.kind == .Send)
	_, cancel2 := async_tx_cancel(&env2.s)
	testing.expect(t, cancel2 == nil)
	testing.expect(t, slot2.present && slot2.length > 0)
	_, clerr2 := async_tx_recovery_cleanup(&env2.c, env2.caller, 1, slot2.bytes[:slot2.length],
		slot2.revision, types.Hash{})
	testing.expect(t, clerr2 != nil)
	error_destroy(&clerr2, context.allocator)
	attempt2, uerr2 := async_tx_recovery_unknown(&env2.c, env2.caller, 1, slot2.bytes[:slot2.length])
	testing.expect(t, uerr2 == nil && attempt2.hash == ev2.attempt.hash)
}

@(test)
test_async_tx_recovery_after_on_sent_cancel_stays_unknown :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok)
	_, ok = rec_test_arm_submit(t, &env, commit)
	testing.expect(t, ok)
	// Boundary: started and awaiting reply, then Cancel after handoff.
	_, cancel_err := async_tx_cancel(&env.s)
	testing.expect(t, cancel_err == nil)
	testing.expect(t, slot.present && slot.length > 0)
	_, clerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, types.Hash{})
	testing.expect(t, clerr != nil)
	error_destroy(&clerr, context.allocator)
	attempt, uerr := async_tx_recovery_unknown(&env.c, env.caller, 1, slot.bytes[:slot.length])
	testing.expect(t, uerr == nil && attempt.hash == ev.attempt.hash)
	// Wrong result hash cannot tombstone; matching verified result can.
	wrong_hash := must_hash(SEND_TX_HASH)
	testing.expect(t, wrong_hash != attempt.hash)
	_, wrong_err := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, wrong_hash)
	testing.expect(t, wrong_err != nil)
	error_destroy(&wrong_err, context.allocator)
	testing.expect(t, slot.present && slot.length > 0)
	cleanup, cerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, attempt.hash)
	testing.expect(t, cerr == nil)
	testing.expect(t, rec_test_slot_tombstone(&slot, cleanup))
}

@(test)
test_async_tx_recovery_marker_no_heap_and_bound_signer :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	old_alloc := context.allocator
	defer context.allocator = old_alloc

	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, async_test_host_init(&env.h))
	env.has_host = true
	env.c = async_test_client()
	env.has_client = true
	env.perms = origin_permissions_init()
	env.has_perms = true
	testing.expect(t, origin_permissions_grant(&env.perms, REC_TEST_ORIGIN, must_addr(ANVIL0_HEX)) == nil)
	env.caller = Wallet_Caller{origin = REC_TEST_ORIGIN, permissions = &env.perms}
	scratch := Async_Tx_Recovery_Scratch{origin = env.origin_buf[:], record = env.record_buf[:]}
	context.allocator = tracked
	mem.tracking_allocator_reset(&track)
	ierr := async_tx_recovery_init(&env.c, &env.s, &env.r, env.caller, scratch)
	init_allocs := track.total_allocation_count
	context.allocator = old_alloc
	testing.expect(t, ierr == nil && init_allocs == 0)
	env.has_recovery = true
	env.has_tx = true
	testing.expect(t, rec_test_start_verify(t, &env))

	ev, err := rec_test_prepare(&env)
	testing.expect(t, err == nil && ev.kind == .Prepare)
	slot: Rec_Test_Slot
	revision, op_id, fill_ok := rec_test_slot_fill(&slot, ev.record)
	testing.expect(t, fill_ok)
	save := Async_Tx_Recovery_Save{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		next_revision      = revision,
	}
	context.allocator = tracked
	mem.tracking_allocator_reset(&track)
	rerr := async_tx_recovery_register_save(&env.c, &env.r, env.caller, save)
	register_allocs := track.total_allocation_count
	context.allocator = old_alloc
	testing.expect(t, rerr == nil && register_allocs == 0)
	commit := Async_Tx_Recovery_Commit{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		revision           = revision,
		record             = slot.bytes[:slot.length],
	}
	context.allocator = tracked
	mem.tracking_allocator_reset(&track)
	armed, aerr := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	arm_allocs := track.total_allocation_count
	context.allocator = old_alloc
	testing.expect(t, aerr == nil && armed.kind == .Send && arm_allocs == 0)

	context.allocator = tracked
	mem.tracking_allocator_reset(&track)
	attempt, uerr := async_tx_recovery_unknown(&env.c, env.caller, 1, slot.bytes[:slot.length])
	lookup_allocs := track.total_allocation_count
	cleanup, cerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, attempt.hash)
	cleanup_allocs := track.total_allocation_count - lookup_allocs
	context.allocator = old_alloc
	testing.expect(t, uerr == nil && cerr == nil && cleanup.revision == slot.revision)
	testing.expect(t, lookup_allocs == 0 && cleanup_allocs == 0)
	testing.expect(t, rec_test_slot_tombstone(&slot, cleanup))

	// Signer in client must still match the signer bound at init.
	async_test_replace_signer(t, &env.c, ASYNC_TX_ANVIL1_KEY)
	_, mismatch := async_tx_recovery_unknown(&env.c, env.caller, 1, slot.bytes[:slot.length])
	testing.expect(t, mismatch != nil)
	error_destroy(&mismatch, context.allocator)
}
