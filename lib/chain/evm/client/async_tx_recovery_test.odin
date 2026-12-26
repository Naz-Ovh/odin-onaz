package client

import "core:bytes"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
REC_TEST_ORIGIN :: "https://a.example"

@(private)
REC_TEST_SESSION :: u64(7)

// Host single-slot model: absent/empty can be CAS-filled; occupied conflicts;
// cleanup writes a zero-byte tombstone advancing the revision.
@(private)
Rec_Test_Slot :: struct {
	present:  bool,
	revision: u64,
	op_seq:   u64,
	length:   int,
	bytes:    [ASYNC_TX_ATTEMPT_MAX_BYTES]u8,
}

@(private)
Rec_Test_Env :: struct {
	c:            Client,
	h:            Async_Test_Host,
	s:            Async_Tx_State,
	r:            Async_Tx_Recovery_State,
	perms:        Origin_Permissions,
	caller:       Wallet_Caller,
	origin_buf:   [ASYNC_TX_ATTEMPT_MAX_ORIGIN]u8,
	record_buf:   [ASYNC_TX_ATTEMPT_MAX_BYTES]u8,
	verify_id:    u64,
	send_id:      u64,
	has_host:     bool,
	has_perms:    bool,
	has_client:   bool,
	has_tx:       bool,
	has_recovery: bool,
}

@(private)
rec_test_attempt :: proc(origin := REC_TEST_ORIGIN) -> Async_Tx_Attempt {
	return Async_Tx_Attempt{
		version  = ASYNC_TX_ATTEMPT_VERSION,
		hash     = must_hash(SEND_TX_HASH),
		chain_id = 1,
		signer   = must_addr(ANVIL0_HEX),
		nonce    = 7,
		origin   = origin,
	}
}

@(private)
rec_test_reply_result :: proc(
	h: ^Async_Test_Host,
	c: ^Client,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	id: u64,
	result_json: string,
) -> (Async_Tx_Recovery_Event, Error) {
	b := strings.builder_make(h.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	id_buf: [24]u8
	digits, _ := strconv.write_uint(id_buf[:], id, 10)
	strings.write_string(&b, string(digits))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result_json)
	strings.write_byte(&b, '}')
	res, cerr := rpc.async_complete(&h.session, id, strings.to_string(b), h.allocator)
	reply := Async_Tx_Reply{request_id = id, result = res, err = cerr}
	ev, terr := async_tx_recovery_on_reply(c, r, caller, reply)
	if len(res) > 0 {
		delete(res, h.allocator)
	}
	if cerr != nil {
		async_test_destroy_rpc_error(&cerr, h.allocator)
	}
	return ev, terr
}

@(private)
rec_test_hash_json :: proc(h: types.Hash, buf: ^[68]u8) -> string {
	hex_buf: [66]u8
	hex := types.hash_to_hex_buf(h, &hex_buf)
	buf[0] = '"'
	copy(buf[1:67], hex)
	buf[67] = '"'
	return string(buf[:68])
}

@(private)
rec_test_slot_fill :: proc(slot: ^Rec_Test_Slot, record: []u8) -> (u64, u64, bool) {
	if len(record) == 0 || len(record) > len(slot.bytes) {
		return 0, 0, false
	}
	if slot.present && slot.length > 0 {
		return 0, 0, false
	}
	slot.present = true
	slot.revision += 1
	slot.op_seq += 1
	slot.length = len(record)
	copy(slot.bytes[:len(record)], record)
	return slot.revision, slot.op_seq, true
}

@(private)
rec_test_slot_tombstone :: proc(slot: ^Rec_Test_Slot, token: Async_Tx_Recovery_Cleanup) -> bool {
	if !slot.present {
		return true
	}
	if slot.length == 0 {
		return token.revision < max(u64) && slot.revision == token.revision + 1
	}
	if slot.revision != token.revision || slot.revision == max(u64) {
		return false
	}
	if slot.length != len(token.record) {
		return false
	}
	for i in 0 ..< len(token.record) {
		if slot.bytes[i] != token.record[i] {
			return false
		}
	}
	slot.length = 0
	slot.revision += 1
	return true
}

@(private)
rec_test_env_destroy :: proc(env: ^Rec_Test_Env) {
	if env.has_recovery {
		async_tx_recovery_destroy(&env.r)
	}
	if env.has_tx {
		async_tx_destroy(&env.s)
	}
	if env.has_client {
		client_destroy(&env.c)
	}
	if env.has_perms {
		origin_permissions_destroy(&env.perms)
	}
	if env.has_host {
		async_test_host_destroy(&env.h)
	}
}

@(private)
rec_test_start_verify :: proc(t: ^testing.T, env: ^Rec_Test_Env) -> bool {
	act, err := async_tx_start(&env.c, &env.s, async_test_full_req(must_addr(ANVIL1_HEX)), context.allocator)
	if err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	if act.kind != .Approve {
		return false
	}
	act, err = async_tx_approve(&env.c, &env.s, act.approval_token, true)
	if err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	async_test_expect_send(t, act, "eth_chainId")
	env.verify_id = async_test_submit(t, &env.h, &env.s, act)
	return env.verify_id != 0
}

@(private)
rec_test_env_new :: proc(t: ^testing.T, env: ^Rec_Test_Env) -> bool {
	testing.expect(t, async_test_host_init(&env.h))
	env.has_host = true
	env.c = async_test_client()
	env.has_client = true
	env.perms = origin_permissions_init()
	env.has_perms = true
	if err := origin_permissions_grant(&env.perms, REC_TEST_ORIGIN, must_addr(ANVIL0_HEX)); err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	env.caller = Wallet_Caller{origin = REC_TEST_ORIGIN, permissions = &env.perms}
	scratch := Async_Tx_Recovery_Scratch{origin = env.origin_buf[:], record = env.record_buf[:]}
	if err := async_tx_recovery_init(&env.c, &env.s, &env.r, env.caller, scratch); err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	env.has_recovery = true
	env.has_tx = true
	return rec_test_start_verify(t, env)
}

@(private)
rec_test_prepare :: proc(env: ^Rec_Test_Env) -> (Async_Tx_Recovery_Event, Error) {
	ev, err := rec_test_reply_result(&env.h, &env.c, &env.r, env.caller, env.verify_id, `"0x1"`)
	if err != nil {
		return {}, err
	}
	if ev.kind != .Prepare {
		return ev, Error(Client_Error.Internal)
	}
	return ev, nil
}

@(private)
rec_test_fill_register :: proc(
	env: ^Rec_Test_Env,
	slot: ^Rec_Test_Slot,
	ev: Async_Tx_Recovery_Event,
) -> (Async_Tx_Recovery_Commit, bool) {
	revision, op_id, ok := rec_test_slot_fill(slot, ev.record)
	if !ok {
		return {}, false
	}
	save := Async_Tx_Recovery_Save{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		next_revision      = revision,
	}
	if err := async_tx_recovery_register_save(&env.c, &env.r, env.caller, save); err != nil {
		error_destroy(&err, context.allocator)
		return {}, false
	}
	return Async_Tx_Recovery_Commit{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		revision           = revision,
		record             = slot.bytes[:slot.length],
	}, true
}

@(private)
rec_test_prepare_slot :: proc(
	env: ^Rec_Test_Env,
	slot: ^Rec_Test_Slot,
) -> (Async_Tx_Recovery_Event, Async_Tx_Recovery_Commit, bool) {
	ev, err := rec_test_prepare(env)
	if err != nil {
		error_destroy(&err, context.allocator)
		return {}, {}, false
	}
	commit, ok := rec_test_fill_register(env, slot, ev)
	return ev, commit, ok
}

@(private)
rec_test_arm_submit :: proc(t: ^testing.T, env: ^Rec_Test_Env, commit: Async_Tx_Recovery_Commit) -> (Async_Tx_Action, bool) {
	act, err := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	if err != nil {
		error_destroy(&err, context.allocator)
		return {}, false
	}
	if act.kind != .Send || act.method != "eth_sendRawTransaction" {
		return {}, false
	}
	env.send_id = async_test_submit(t, &env.h, &env.s, act)
	return act, env.send_id != 0
}

@(test)
test_async_tx_recovery_codec_validation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	old_alloc := context.allocator
	defer context.allocator = old_alloc

	a := rec_test_attempt()
	buf: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	context.allocator = tracked
	mem.tracking_allocator_reset(&track)
	encoded, err := async_tx_attempt_encode(a, buf[:])
	encode_allocs := track.total_allocation_count
	decoded, derr := async_tx_attempt_decode(encoded)
	codec_allocs := track.total_allocation_count
	context.allocator = old_alloc
	testing.expect(t, err == nil && derr == nil)
	testing.expect(t, encode_allocs == 0 && codec_allocs == 0)
	testing.expect_value(t, len(encoded), ASYNC_TX_ATTEMPT_FIXED_BYTES+len(REC_TEST_ORIGIN))
	testing.expect(t, encoded[0] == 'O' && encoded[1] == 'Z' && encoded[2] == 'A' && encoded[3] == 'T')
	testing.expect(t, async_tx_recovery_attempt_equal(decoded, a))

	short: [8]u8
	_, e := async_tx_attempt_encode(a, short[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	bad: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	copy(bad[:], encoded)
	bad[0] = 'X'
	_, e = async_tx_attempt_decode(bad[:len(encoded)])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	copy(bad[:], encoded)
	bad[4] = 9
	_, e = async_tx_attempt_decode(bad[:len(encoded)])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	_, e = async_tx_attempt_decode(encoded[:len(encoded)-1])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	_, e = async_tx_attempt_decode(encoded[:ASYNC_TX_ATTEMPT_FIXED_BYTES])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)

	invalid := a
	invalid.origin = "null"
	_, e = async_tx_attempt_encode(invalid, buf[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	invalid = a
	invalid.signer = {}
	_, e = async_tx_attempt_encode(invalid, buf[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	invalid = a
	invalid.hash = {}
	_, e = async_tx_attempt_encode(invalid, buf[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)
	invalid = a
	invalid.chain_id = 0
	_, e = async_tx_attempt_encode(invalid, buf[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)

	// Encode rejects destination overlapping source origin bytes.
	overlap_buf: [256]u8
	for i in 0 ..< len(overlap_buf) {
		overlap_buf[i] = 'a'
	}
	overlap_attempt := a
	overlap_attempt.origin = string(overlap_buf[:10])
	_, e = async_tx_attempt_encode(overlap_attempt, overlap_buf[:])
	testing.expect(t, e != nil)
	error_destroy(&e, context.allocator)

	long_buf: [ASYNC_TX_ATTEMPT_MAX_ORIGIN]u8
	for i in 0 ..< len(long_buf) {
		long_buf[i] = 'a'
	}
	long_attempt := a
	long_attempt.origin = string(long_buf[:])
	encoded, e = async_tx_attempt_encode(long_attempt, buf[:])
	testing.expect(t, e == nil)
	testing.expect_value(t, len(encoded), ASYNC_TX_ATTEMPT_MAX_BYTES)
	decoded, derr = async_tx_attempt_decode(encoded)
	testing.expect(t, derr == nil)
	testing.expect_value(t, len(decoded.origin), ASYNC_TX_ATTEMPT_MAX_ORIGIN)
	testing.expect(t, size_of(Async_Tx_Recovery_State) <= 288)
}

@(test)
test_async_tx_recovery_gate_submit_tombstone_and_idempotency :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok && ev.kind == .Prepare && ev.action.kind == .None)
	testing.expect_value(t, ev.attempt.chain_id, u64(1))
	testing.expect_value(t, ev.attempt.signer, must_addr(ANVIL0_HEX))
	testing.expect_value(t, ev.attempt.nonce, u64(7))
	testing.expect_value(t, ev.attempt.origin, REC_TEST_ORIGIN)
	testing.expect(t, ev.prepare_generation == 1)

	// Wrong generation/session/op/revision/proof cannot expose raw send.
	bad := commit
	bad.prepare_generation += 1
	act, aerr := async_tx_recovery_arm(&env.c, &env.r, env.caller, bad)
	testing.expect(t, aerr != nil && act.kind == .None)
	error_destroy(&aerr, context.allocator)
	bad = commit
	bad.storage_session += 1
	_, aerr = async_tx_recovery_arm(&env.c, &env.r, env.caller, bad)
	testing.expect(t, aerr != nil)
	error_destroy(&aerr, context.allocator)
	bad = commit
	bad.revision += 1
	_, aerr = async_tx_recovery_arm(&env.c, &env.r, env.caller, bad)
	testing.expect(t, aerr != nil)
	error_destroy(&aerr, context.allocator)
	bad = commit
	bad.record = slot.bytes[:slot.length-1]
	_, aerr = async_tx_recovery_arm(&env.c, &env.r, env.caller, bad)
	testing.expect(t, aerr != nil)
	error_destroy(&aerr, context.allocator)
	testing.expect_value(t, env.r.phase, async_tx_recovery_phase.Save_Registered)

	// Successful arm consumes registration; duplicate callback cannot resend.
	act, ok = rec_test_arm_submit(t, &env, commit)
	testing.expect(t, ok && act.generation == env.r.armed_generation)
	dup, dup_err := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	testing.expect(t, dup_err != nil && dup.kind == .None)
	error_destroy(&dup_err, context.allocator)

	// Hash mismatch stays unknown, slot unresolved and not tombstoned.
	wrong_hash := must_hash(SEND_TX_HASH)
	testing.expect(t, wrong_hash != ev.attempt.hash)
	hash_buf: [68]u8
	ev2, rerr := rec_test_reply_result(&env.h, &env.c, &env.r, env.caller, env.send_id,
		rec_test_hash_json(wrong_hash, &hash_buf))
	testing.expect(t, rerr == nil)
	testing.expect_value(t, ev2.kind, Async_Tx_Recovery_Event_Kind.Unknown)
	testing.expect_value(t, ev2.action.kind, Async_Tx_Action_Kind.None)
	testing.expect(t, slot.present && slot.length > 0)
	_, cerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, slot.bytes[:slot.length],
		slot.revision, wrong_hash)
	testing.expect(t, cerr != nil)
	error_destroy(&cerr, context.allocator)
}

@(test)
test_async_tx_recovery_matching_result_tombstone_and_conflict :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok)
	_, ok = rec_test_arm_submit(t, &env, commit)
	testing.expect(t, ok)
	hash_buf: [68]u8
	submitted, err := rec_test_reply_result(&env.h, &env.c, &env.r, env.caller,
		env.send_id, rec_test_hash_json(ev.attempt.hash, &hash_buf))
	testing.expect(t, err == nil)
	testing.expect_value(t, submitted.kind, Async_Tx_Recovery_Event_Kind.Submitted)
	testing.expect_value(t, submitted.action.kind, Async_Tx_Action_Kind.Submitted)
	testing.expect_value(t, submitted.action.tx_hash, ev.attempt.hash)

	late, lerr := rec_test_reply_result(&env.h, &env.c, &env.r, env.caller,
		env.send_id, rec_test_hash_json(ev.attempt.hash, &hash_buf))
	testing.expect(t, lerr == nil)
	testing.expect_value(t, late.kind, Async_Tx_Recovery_Event_Kind.None)
	testing.expect(t, slot.present && slot.length > 0)

	// Occupied slot refuses replacement even with identical bytes.
	_, _, conflict := rec_test_slot_fill(&slot, ev.record)
	testing.expect(t, !conflict)
	testing.expect_value(t, slot.revision, commit.revision)

	cleanup, cerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, ev.record,
		commit.revision, submitted.action.tx_hash)
	testing.expect(t, cerr == nil)
	testing.expect(t, rec_test_slot_tombstone(&slot, cleanup))
	testing.expect(t, slot.present && slot.length == 0 && slot.revision == commit.revision + 1)
	testing.expect(t, rec_test_slot_tombstone(&slot, cleanup))
	testing.expect_value(t, slot.revision, commit.revision + 1)

	// Refill advances revision; stale tombstone token cannot clear the new fill.
	next_rev, _, refill_ok := rec_test_slot_fill(&slot, ev.record)
	testing.expect(t, refill_ok && next_rev > commit.revision)
	testing.expect(t, !rec_test_slot_tombstone(&slot, cleanup))
	testing.expect(t, slot.length > 0)
}

@(test)
test_async_tx_recovery_destroy_reinit_stale_completion :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev1, err := rec_test_prepare(&env)
	testing.expect(t, err == nil)
	testing.expect_value(t, ev1.prepare_generation, u64(1))
	// The second prepare reuses the same scratch bytes. Keep the first save
	// independently, as a delayed storage completion would.
	first_record := env.record_buf
	ev1.record = first_record[:len(ev1.record)]
	old_save := Async_Tx_Recovery_Save{
		prepare_generation = ev1.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = 9,
		next_revision      = 1,
	}
	testing.expect(t, async_tx_recovery_register_save(&env.c, &env.r, env.caller, old_save) == nil)
	dup_reg := async_tx_recovery_register_save(&env.c, &env.r, env.caller, old_save)
	testing.expect(t, dup_reg != nil)
	error_destroy(&dup_reg, context.allocator)

	// Real destroy + reinit of the same recovery state object keeps generation monotonic.
	_, cancel_err := async_tx_cancel(&env.s)
	testing.expect(t, cancel_err == nil)
	async_tx_recovery_destroy(&env.r)
	scratch := Async_Tx_Recovery_Scratch{origin = env.origin_buf[:], record = env.record_buf[:]}
	testing.expect(t, async_tx_recovery_init(&env.c, &env.s, &env.r, env.caller, scratch) == nil)
	testing.expect(t, rec_test_start_verify(t, &env))
	ev2, err2 := rec_test_prepare(&env)
	testing.expect(t, err2 == nil)
	testing.expect_value(t, ev2.prepare_generation, u64(2))
	testing.expect(t, ev2.attempt.hash == ev1.attempt.hash)
	testing.expect(t, bytes.equal(ev1.record, ev2.record))

	// New save reuses old session/op_id/expected revision and identical record bytes.
	revision, _, fill_ok := rec_test_slot_fill(&slot, ev2.record)
	testing.expect(t, fill_ok && revision == 1)
	new_save := Async_Tx_Recovery_Save{
		prepare_generation = ev2.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = 9,
		next_revision      = 1,
	}
	testing.expect(t, async_tx_recovery_register_save(&env.c, &env.r, env.caller, new_save) == nil)

	// Stale completion from pre-destroy prepare has same record/op/rev/session.
	stale := Async_Tx_Recovery_Commit{
		prepare_generation = ev1.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = 9,
		revision           = 1,
		record             = ev1.record,
	}
	stale_act, stale_err := async_tx_recovery_arm(&env.c, &env.r, env.caller, stale)
	testing.expect(t, stale_err != nil && stale_act.kind == .None)
	error_destroy(&stale_err, context.allocator)
	testing.expect_value(t, env.r.phase, async_tx_recovery_phase.Save_Registered)

	current := stale
	current.prepare_generation = ev2.prepare_generation
	current.record = slot.bytes[:slot.length]
	armed, arm_err := async_tx_recovery_arm(&env.c, &env.r, env.caller, current)
	testing.expect(t, arm_err == nil && armed.kind == .Send)
}

@(test)
test_async_tx_recovery_scope_chain_revocation_and_overlap :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, commit, ok := rec_test_prepare_slot(&env, &slot)
	testing.expect(t, ok)
	_, nerr := async_tx_recovery_unknown(&env.c, env.caller, 2, ev.record)
	testing.expect(t, nerr != nil)
	error_destroy(&nerr, context.allocator)
	_, clerr := async_tx_recovery_cleanup(&env.c, env.caller, 1, ev.record,
		commit.revision, types.Hash{})
	testing.expect(t, clerr != nil)
	error_destroy(&clerr, context.allocator)
	// Revocation blocks arm and invalidates pending generation.
	testing.expect(t, origin_permissions_revoke(&env.perms, REC_TEST_ORIGIN))
	old_pending := env.r.pending_generation
	act, aerr := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	testing.expect(t, aerr != nil && act.kind == .None)
	error_destroy(&aerr, context.allocator)
	testing.expect(t, env.r.phase == .Unknown && env.r.pending_generation == 0)
	_, _, stale := async_tx_begin(&env.s, Async_Tx_Action{kind = .Send, generation = old_pending,
		method = "eth_sendRawTransaction"}, &env.h.session, env.h.allocator)
	testing.expect(t, stale != nil)
	error_destroy(&stale, context.allocator)
	_, uerr := async_tx_recovery_unknown(&env.c, env.caller, 1, ev.record)
	testing.expect(t, uerr != nil)
	error_destroy(&uerr, context.allocator)
	// Overlapping caller scratch is rejected.
	overlap_buf: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	overlap_r: Async_Tx_Recovery_State
	overlap_s: Async_Tx_State
	scratch := Async_Tx_Recovery_Scratch{origin = overlap_buf[:1024], record = overlap_buf[:]}
	oerr := async_tx_recovery_init(&env.c, &overlap_s, &overlap_r, env.caller, scratch)
	testing.expect(t, oerr != nil)
	error_destroy(&oerr, context.allocator)
	// Signer swap rejects recovered validation.
	env2: Rec_Test_Env
	defer rec_test_env_destroy(&env2)
	testing.expect(t, rec_test_env_new(t, &env2))
	slot2: Rec_Test_Slot
	ev2, _, ok2 := rec_test_prepare_slot(&env2, &slot2)
	testing.expect(t, ok2)
	env2.c.chain_id = 2
	_, cerr := async_tx_recovery_unknown(&env2.c, env2.caller, 1, ev2.record)
	testing.expect(t, cerr != nil)
	error_destroy(&cerr, context.allocator)
	env2.c.chain_id = 1
	async_test_replace_signer(t, &env2.c, ASYNC_TX_ANVIL1_KEY)
	_, serr := async_tx_recovery_unknown(&env2.c, env2.caller, 1, ev2.record)
	testing.expect(t, serr != nil)
	error_destroy(&serr, context.allocator)
}

@(test)
test_async_tx_recovery_scope_failure_invalidates_registration :: proc(t: ^testing.T) {
	env: Rec_Test_Env
	defer rec_test_env_destroy(&env)
	testing.expect(t, rec_test_env_new(t, &env))
	slot: Rec_Test_Slot
	ev, err := rec_test_prepare(&env)
	testing.expect(t, err == nil)
	revision, op_id, fill_ok := rec_test_slot_fill(&slot, ev.record)
	testing.expect(t, fill_ok)
	save := Async_Tx_Recovery_Save{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		next_revision      = revision,
	}
	// Revocation before registration permanently kills the preparation.
	testing.expect(t, origin_permissions_revoke(&env.perms, REC_TEST_ORIGIN))
	rerr := async_tx_recovery_register_save(&env.c, &env.r, env.caller, save)
	testing.expect(t, rerr != nil)
	error_destroy(&rerr, context.allocator)
	testing.expect_value(t, env.r.phase, async_tx_recovery_phase.Unknown)
	testing.expect(t, origin_permissions_grant(&env.perms, REC_TEST_ORIGIN, must_addr(ANVIL0_HEX)) == nil)
	rerr = async_tx_recovery_register_save(&env.c, &env.r, env.caller, save)
	testing.expect(t, rerr != nil)
	error_destroy(&rerr, context.allocator)
	commit := Async_Tx_Recovery_Commit{
		prepare_generation = ev.prepare_generation,
		storage_session    = REC_TEST_SESSION,
		op_id              = op_id,
		revision           = revision,
		record             = slot.bytes[:slot.length],
	}
	act, aerr := async_tx_recovery_arm(&env.c, &env.r, env.caller, commit)
	testing.expect(t, aerr != nil && act.kind == .None)
	error_destroy(&aerr, context.allocator)
	_, _, stale := async_tx_begin(&env.s, Async_Tx_Action{kind = .Send, generation = env.r.pending_generation,
		method = "eth_sendRawTransaction"}, &env.h.session, env.h.allocator)
	testing.expect(t, stale != nil)
	error_destroy(&stale, context.allocator)
}
