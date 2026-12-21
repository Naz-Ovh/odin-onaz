package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"

@(private)
NONCE_TEST_ORIGIN_A :: "https://nonce-a.example"

@(private)
NONCE_TEST_ORIGIN_B :: "https://nonce-b.example"

@(private)
NONCE_TEST_ORIGIN_C :: "https://nonce-c.example"

@(private)
NONCE_TEST_HASH_A :: "0x2222222222222222222222222222222222222222222222222222222222222222"

@(private)
NONCE_TEST_HASH_B :: "0x3333333333333333333333333333333333333333333333333333333333333333"

@(private)
Nonce_Test_Env :: struct {
	c:        Client,
	perms:    Origin_Permissions,
	caller_a: Wallet_Caller,
	caller_b: Wallet_Caller,
	slots:    [72]Nonce_Slot,
	accounts: [2]Nonce_Account_Floor,
	coord:    Nonce_Coordinator,
}

@(private)
nonce_test_env_init :: proc(
	t: ^testing.T,
	env: ^Nonce_Test_Env,
	slot_count: int = 4,
	account_count: int = 2,
) -> bool {
	env.c = make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	env.c.chain_id = u64(1)
	env.perms = origin_permissions_init()
	if err := origin_permissions_grant(&env.perms, NONCE_TEST_ORIGIN_A, must_addr(ANVIL0_HEX)); err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	if err := origin_permissions_grant(&env.perms, NONCE_TEST_ORIGIN_B, must_addr(ANVIL0_HEX)); err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	env.caller_a = Wallet_Caller{origin = NONCE_TEST_ORIGIN_A, permissions = &env.perms}
	env.caller_b = Wallet_Caller{origin = NONCE_TEST_ORIGIN_B, permissions = &env.perms}
	if err := nonce_coord_init(&env.coord, env.slots[:slot_count], env.accounts[:account_count]); err != nil {
		error_destroy(&err, context.allocator)
		return false
	}
	return true
}

@(private)
nonce_test_env_destroy :: proc(env: ^Nonce_Test_Env) {
	client_destroy(&env.c)
	origin_permissions_destroy(&env.perms)
}

@(private)
nonce_test_attempt :: proc(
	nonce: u64,
	hash_hex: string,
	origin := NONCE_TEST_ORIGIN_A,
	chain_id := u64(1),
) -> Async_Tx_Attempt {
	return Async_Tx_Attempt{
		version  = ASYNC_TX_ATTEMPT_VERSION,
		hash     = must_hash(hash_hex),
		chain_id = chain_id,
		signer   = must_addr(ANVIL0_HEX),
		nonce    = nonce,
		origin   = origin,
	}
}

@(private)
nonce_test_record :: proc(attempt: Async_Tx_Attempt, buf: []u8) -> ([]u8, bool) {
	record, err := async_tx_attempt_encode(attempt, buf)
	if err != nil {
		error_destroy(&err, context.allocator)
		return nil, false
	}
	return record, true
}

@(private)
nonce_test_expect_unauthorized :: proc(t: ^testing.T, err: Error) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), EIP1193_UNAUTHORIZED)
		e := err
		error_destroy(&e, context.allocator)
	}
}

@(private)
nonce_test_expect_chain :: proc(t: ^testing.T, err: Error) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), EIP1193_INVALID_PARAMS)
		e := err
		error_destroy(&e, context.allocator)
	}
}

@(private)
nonce_test_expect_invalid :: proc(t: ^testing.T, err: Error) {
	testing.expect(t, is_client_error(err, .Invalid_Params))
	e := err
	error_destroy(&e, context.allocator)
}

@(test)
test_nonce_coord_reserve_bind_release_lifecycle :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 4, 2))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	// Empty/uninitialized coordinators and nil clients fail closed.
	zero: Nonce_Coordinator
	_, zerr := nonce_coord_reserve(&zero, c, env.caller_a, 1, 0)
	nonce_test_expect_invalid(t, zerr)
	_, nerr := nonce_coord_reserve(coord, nil, env.caller_a, 1, 0)
	testing.expect(t, is_client_error(nerr, .Null_Client))
	error_destroy(&nerr, context.allocator)

	res1, err := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, err == nil && res1.nonce == 5)
	res2, err2 := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, err2 == nil && res2.nonce == 6)

	// Explicit pre-sign release frees only the unbound reservation; the next
	// reserve fills that gap while generation prevents stale ref reuse.
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, res2.ref) == nil)
	stale := res2.ref
	refill, rerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, rerr == nil && refill.nonce == 6)
	testing.expect(t, refill.ref.generation != stale.generation)
	release_stale := nonce_coord_release(coord, c, env.caller_a, stale)
	nonce_test_expect_invalid(t, release_stale)

	// Bind exact matching attempt; idempotent exact repeat succeeds, different
	// hash conflicts, and bound slots can never be released.
	attempt1 := nonce_test_attempt(5, NONCE_TEST_HASH_A)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref, attempt1) == nil)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref, attempt1) == nil)
	attempt_conflict := nonce_test_attempt(5, NONCE_TEST_HASH_B)
	nonce_test_expect_invalid(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref, attempt_conflict))
	nonce_test_expect_invalid(t, nonce_coord_release(coord, c, env.caller_a, res1.ref))
	nonce_test_expect_invalid(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref,
		nonce_test_attempt(5, NONCE_TEST_HASH_A, NONCE_TEST_ORIGIN_B)))
	nonce_test_expect_invalid(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref,
		nonce_test_attempt(5, NONCE_TEST_HASH_A, NONCE_TEST_ORIGIN_A, 2)))

	// Wrong caller/origin, revoked grant and stale chain are rejected and do
	// not expose or release another origin's slot.
	nonce_test_expect_unauthorized(t, nonce_coord_bind(coord, c, env.caller_b, res1.ref, attempt1))
	nonce_test_expect_unauthorized(t, nonce_coord_release(coord, c, env.caller_b, refill.ref))
	testing.expect(t, origin_permissions_revoke(&env.perms, NONCE_TEST_ORIGIN_A))
	nonce_test_expect_unauthorized(t, nonce_coord_release(coord, c, env.caller_a, refill.ref))
	testing.expect(t, origin_permissions_grant(&env.perms, NONCE_TEST_ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	c.chain_id = u64(2)
	nonce_test_expect_chain(t, nonce_coord_release(coord, c, env.caller_a, refill.ref))
	nonce_test_expect_chain(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref, attempt1))
	c.chain_id = u64(1)
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, refill.ref) == nil)

	// Retire only after verified finalized nonce strictly above slot nonce;
	// stale refs fail and reusing the slot assigns a new generation.
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, res1.ref, 5))
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, res1.ref, 4))
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, res1.ref, 6) == nil)
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, res1.ref, 7))
	nonce_test_expect_invalid(t, nonce_coord_bind(coord, c, env.caller_a, res1.ref, attempt1))
	reused, reuse_err := nonce_coord_reserve(coord, c, env.caller_a, 1, 6)
	testing.expect(t, reuse_err == nil && reused.nonce == 6 && reused.ref.generation != res1.ref.generation)
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, reused.ref, 7) == nil)
}

@(test)
test_nonce_coord_shared_storage_and_origin_isolation :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 2, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	res_a, aerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 10)
	testing.expect(t, aerr == nil && res_a.nonce == 10)
	res_b, berr := nonce_coord_reserve(coord, c, env.caller_b, 1, 10)
	testing.expect(t, berr == nil && res_b.nonce == 11)
	testing.expect(t, res_a.nonce != res_b.nonce)

	// Full storage fails closed and leaves both reservations usable.
	_, full_err := nonce_coord_reserve(coord, c, env.caller_a, 1, 10)
	nonce_test_expect_invalid(t, full_err)
	attempt_b := nonce_test_attempt(11, NONCE_TEST_HASH_B, NONCE_TEST_ORIGIN_B)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_b, res_b.ref, attempt_b) == nil)

	// Release is origin-scoped; after A releases unbound 10, B may fill 10.
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, res_a.ref) == nil)
	reclaim, rerr := nonce_coord_reserve(coord, c, env.caller_b, 1, 10)
	testing.expect(t, rerr == nil && reclaim.nonce == 10)
	testing.expect(t, reclaim.ref.generation != res_a.ref.generation)

	// Revocation only affects that origin's operations; B remains usable.
	testing.expect(t, origin_permissions_revoke(&env.perms, NONCE_TEST_ORIGIN_A))
	_, revoked_err := nonce_coord_reserve(coord, c, env.caller_a, 1, 20)
	nonce_test_expect_unauthorized(t, revoked_err)
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_b, res_b.ref, 12) == nil)

	// Wrong origin with no grant is rejected before allocation.
	caller_c := Wallet_Caller{origin = NONCE_TEST_ORIGIN_C, permissions = &env.perms}
	_, c_err := nonce_coord_reserve(coord, c, caller_c, 1, 20)
	nonce_test_expect_unauthorized(t, c_err)
}

@(test)
test_nonce_coord_floor_retirement_and_reuse :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 2, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	res, err := nonce_coord_reserve(coord, c, env.caller_a, 1, 20)
	testing.expect(t, err == nil && res.nonce == 20)
	attempt := nonce_test_attempt(20, NONCE_TEST_HASH_A)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, res.ref, attempt) == nil)
	nonce_test_expect_invalid(t, nonce_coord_release(coord, c, env.caller_a, res.ref))
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, res.ref, 20))

	// Verified finalized advance retires bound 20 and retains floor 21.
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, res.ref, 21) == nil)
	reused, rerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 1)
	testing.expect(t, rerr == nil && reused.nonce == 21)
	testing.expect(t, reused.ref.generation != res.ref.generation)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, reused.ref,
		nonce_test_attempt(21, NONCE_TEST_HASH_B)) == nil)

	// A stale finalized observation cannot lower the retained floor.
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, reused.ref, 22) == nil)
	after, aerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, aerr == nil && after.nonce == 22)
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, after.ref, 22))
	nonce_test_expect_invalid(t, nonce_coord_retire(coord, c, env.caller_a, after.ref, 21))
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, after.ref) == nil)
}

@(test)
test_nonce_coord_eip2681_and_generation_bounds :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 2, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	// Pending nonce at the account cap and above-valid tx nonce fail closed.
	_, over_pending := nonce_coord_reserve(coord, c, env.caller_a, 1, NONCE_COORD_MAX_NONCE + 1)
	testing.expect(t, is_decode_error(over_pending, .Overflow))
	error_destroy(&over_pending, context.allocator)
	_, cap_pending := nonce_coord_reserve(coord, c, env.caller_a, 1, max(u64))
	testing.expect(t, is_decode_error(cap_pending, .Overflow))
	error_destroy(&cap_pending, context.allocator)

	top, terr := nonce_coord_reserve(coord, c, env.caller_a, 1, NONCE_COORD_MAX_NONCE)
	testing.expect(t, terr == nil && top.nonce == NONCE_COORD_MAX_NONCE)
	// Occupied max nonce cannot be advanced past EIP-2681's valid boundary.
	_, advance := nonce_coord_reserve(coord, c, env.caller_a, 1, NONCE_COORD_MAX_NONCE)
	testing.expect(t, is_decode_error(advance, .Overflow))
	error_destroy(&advance, context.allocator)
	top_attempt := nonce_test_attempt(NONCE_COORD_MAX_NONCE, NONCE_TEST_HASH_A)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, top.ref, top_attempt) == nil)
	// Finalized account nonce may reach max(u64); retained floor blocks reuse.
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, top.ref, max(u64)) == nil)
	_, capped := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, is_decode_error(capped, .Overflow))
	error_destroy(&capped, context.allocator)

	// Nonwrapping generation saturates to a closed state, never wraps to 1.
	gen_env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &gen_env, 1, 1))
	defer nonce_test_env_destroy(&gen_env)
	gen_coord := &gen_env.coord
	gen_coord.next_generation = max(u64)
	last, lerr := nonce_coord_reserve(gen_coord, &gen_env.c, gen_env.caller_a, 1, 7)
	testing.expect(t, lerr == nil && last.nonce == 7 && last.ref.generation == max(u64))
	testing.expect_value(t, gen_coord.next_generation, u64(0))
	testing.expect(t, nonce_coord_release(gen_coord, &gen_env.c, gen_env.caller_a, last.ref) == nil)
	_, exhausted := nonce_coord_reserve(gen_coord, &gen_env.c, gen_env.caller_a, 1, 7)
	testing.expect(t, is_decode_error(exhausted, .Overflow))
	error_destroy(&exhausted, context.allocator)
	testing.expect_value(t, gen_coord.slots[0].state, nonce_slot_state.Free)
}

@(test)
test_nonce_coord_import_unknown_exact_conflict :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 3, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c
	buf_a: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	buf_conflict: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	buf_b: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	buf_adv: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8

	attempt_a := nonce_test_attempt(7, NONCE_TEST_HASH_A)
	record_a, ok := nonce_test_record(attempt_a, buf_a[:])
	testing.expect(t, ok)
	imported, ierr := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_a)
	testing.expect(t, ierr == nil && imported.nonce == 7)
	// Imported unknown is Bound; release is rejected.
	nonce_test_expect_invalid(t, nonce_coord_release(coord, c, env.caller_a, imported.ref))
	// Exact repeat is idempotent and keeps the same ref/generation.
	again, aerr := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_a)
	testing.expect(t, aerr == nil && again.ref == imported.ref && again.nonce == 7)

	// Same nonce + different hash conflicts without mutation.
	attempt_conflict := nonce_test_attempt(7, NONCE_TEST_HASH_B)
	record_conflict, cok := nonce_test_record(attempt_conflict, buf_conflict[:])
	testing.expect(t, cok)
	_, cerr := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_conflict)
	nonce_test_expect_invalid(t, cerr)
	// Same nonce/hash for another origin conflicts; no cross-origin exposure.
	attempt_origin_b := nonce_test_attempt(7, NONCE_TEST_HASH_A, NONCE_TEST_ORIGIN_B)
	record_b, bok := nonce_test_record(attempt_origin_b, buf_b[:])
	testing.expect(t, bok)
	_, oerr := nonce_coord_import_unknown(coord, c, env.caller_b, 1, record_b)
	nonce_test_expect_invalid(t, oerr)

	// Import before new reservations: pending 7 skips to 8 across origins.
	next_b, nerr := nonce_coord_reserve(coord, c, env.caller_b, 1, 7)
	testing.expect(t, nerr == nil && next_b.nonce == 8)

	// Imported attempt cannot be retired below finalized advance; once floor
	// is 8 the stale record is rejected and never resurrects nonce 7.
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_a, imported.ref, 8) == nil)
	_, stale_import := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_a)
	nonce_test_expect_invalid(t, stale_import)

	// Conflict with a live Reserved slot leaves it Reservable/releasable.
	resv_env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &resv_env, 1, 1))
	defer nonce_test_env_destroy(&resv_env)
	res, rerr := nonce_coord_reserve(&resv_env.coord, &resv_env.c, resv_env.caller_a, 1, 5)
	testing.expect(t, rerr == nil && res.nonce == 5)
	attempt_res := nonce_test_attempt(5, NONCE_TEST_HASH_A)
	record_res, rok := nonce_test_record(attempt_res, buf_a[:])
	testing.expect(t, rok)
	_, clash := nonce_coord_import_unknown(&resv_env.coord, &resv_env.c, resv_env.caller_a, 1, record_res)
	nonce_test_expect_invalid(t, clash)
	testing.expect(t, nonce_coord_release(&resv_env.coord, &resv_env.c, resv_env.caller_a, res.ref) == nil)

	// Wrong chain, origin and invalid/non-boundary record fail closed.
	_, wrong_chain := nonce_coord_import_unknown(coord, c, env.caller_a, 2, record_a)
	nonce_test_expect_chain(t, wrong_chain)
	_, wrong_origin := nonce_coord_import_unknown(coord, c, env.caller_b, 1, record_a)
	nonce_test_expect_unauthorized(t, wrong_origin)
	c.chain_id = nil
	_, nil_chain := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_a)
	nonce_test_expect_chain(t, nil_chain)
	c.chain_id = u64(1)
	adv_attempt := nonce_test_attempt(max(u64), NONCE_TEST_HASH_B)
	record_adv, adv_ok := nonce_test_record(adv_attempt, buf_adv[:])
	testing.expect(t, adv_ok)
	_, adv_err := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_adv)
	testing.expect(t, is_decode_error(adv_err, .Overflow))
	error_destroy(&adv_err, context.allocator)
	_, malformed := nonce_coord_import_unknown(coord, c, env.caller_a, 1, record_a[:10])
	testing.expect(t, malformed != nil)
	error_destroy(&malformed, context.allocator)
}

@(test)
test_nonce_coord_bind_rejects_below_floor_cross_origin :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 4, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	// Cross-origin: A reserves 5, B reserves 6; retiring B advances floor
	// to 7, so A's unbound slot 5 can no longer bind the old attempt.
	res_a, aerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, aerr == nil && res_a.nonce == 5)
	res_b, berr := nonce_coord_reserve(coord, c, env.caller_b, 1, 5)
	testing.expect(t, berr == nil && res_b.nonce == 6)
	testing.expect(t, nonce_coord_retire(coord, c, env.caller_b, res_b.ref, 7) == nil)
	nonce_test_expect_unauthorized(t, nonce_coord_bind(coord, c, env.caller_b, res_a.ref,
		nonce_test_attempt(5, NONCE_TEST_HASH_A)))
	nonce_test_expect_invalid(t, nonce_coord_bind(coord, c, env.caller_a, res_a.ref,
		nonce_test_attempt(5, NONCE_TEST_HASH_A)))
	// Explicit pre-sign release still works, and the retained floor prevents
	// reusing nonce 5 afterward.
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, res_a.ref) == nil)
	after, afr := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, afr == nil && after.nonce == 7)

	// Same origin: retiring the higher slot also blocks binding the lower.
	same: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &same, 2, 1))
	defer nonce_test_env_destroy(&same)
	lo, loerr := nonce_coord_reserve(&same.coord, &same.c, same.caller_a, 1, 10)
	testing.expect(t, loerr == nil && lo.nonce == 10)
	hi, hierr := nonce_coord_reserve(&same.coord, &same.c, same.caller_a, 1, 10)
	testing.expect(t, hierr == nil && hi.nonce == 11)
	testing.expect(t, nonce_coord_retire(&same.coord, &same.c, same.caller_a, hi.ref, 12) == nil)
	nonce_test_expect_invalid(t, nonce_coord_bind(&same.coord, &same.c, same.caller_a, lo.ref,
		nonce_test_attempt(10, NONCE_TEST_HASH_A)))
}

@(test)
test_nonce_coord_pick_nonce_windows_and_high_u64 :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 68, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c
	refs: [66]Nonce_Ref

	// Fill every nonce 0..63 so the next pick crosses a 64-bit window edge.
	for i in 0 ..< 64 {
		res, err := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
		testing.expect(t, err == nil && res.nonce == u64(i))
		refs[i] = res.ref
	}
	next, nerr := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, nerr == nil && next.nonce == 64)
	refs[64] = next.ref
	// Holes at 63 (window 0 end) and 64 (window 1 start) are both found as
	// the lowest free nonce and reused across the boundary.
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, refs[63]) == nil)
	hole63, h63err := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, h63err == nil && hole63.nonce == 63)
	refs[63] = hole63.ref
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, refs[64]) == nil)
	hole64, h64err := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, h64err == nil && hole64.nonce == 64)
	refs[64] = hole64.ref
	hole65, h65err := nonce_coord_reserve(coord, c, env.caller_a, 1, 0)
	testing.expect(t, h65err == nil && hole65.nonce == 65)

	// Last 64-nonce window ending at EIP-2681 max: holes stay lowest-free and
	// full occupancy overflows instead of wrapping.
	high: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &high, 65, 1))
	defer nonce_test_env_destroy(&high)
	start := NONCE_COORD_MAX_NONCE - 63
	high_refs: [64]Nonce_Ref
	for i in 0 ..< 64 {
		res, err := nonce_coord_reserve(&high.coord, &high.c, high.caller_a, 1, start)
		testing.expect(t, err == nil && res.nonce == start + u64(i))
		high_refs[i] = res.ref
	}
	testing.expect(t, nonce_coord_release(&high.coord, &high.c, high.caller_a, high_refs[0]) == nil)
	low_hole, lhe := nonce_coord_reserve(&high.coord, &high.c, high.caller_a, 1, start)
	testing.expect(t, lhe == nil && low_hole.nonce == start)
	high_refs[0] = low_hole.ref
	testing.expect(t, nonce_coord_release(&high.coord, &high.c, high.caller_a, high_refs[63]) == nil)
	top_hole, the := nonce_coord_reserve(&high.coord, &high.c, high.caller_a, 1, start)
	testing.expect(t, the == nil && top_hole.nonce == NONCE_COORD_MAX_NONCE)
	high_refs[63] = top_hole.ref
	_, full_hi := nonce_coord_reserve(&high.coord, &high.c, high.caller_a, 1, start)
	testing.expect(t, is_decode_error(full_hi, .Overflow))
	error_destroy(&full_hi, context.allocator)
	_, full_top := nonce_coord_reserve(&high.coord, &high.c, high.caller_a, 1, NONCE_COORD_MAX_NONCE)
	testing.expect(t, is_decode_error(full_top, .Overflow))
	error_destroy(&full_top, context.allocator)
}

@(test)
test_nonce_coord_release_prunes_zero_floor_with_live_neighbors :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 2, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c

	// Releasing one of two live adjacent slots on the same account keeps the
	// zero floor; only the last release prunes it.
	r5, e5 := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, e5 == nil && r5.nonce == 5)
	r6, e6 := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, e6 == nil && r6.nonce == 6)
	testing.expect(t, nonce_coord_find_floor(coord, 1, addr) >= 0)
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, r5.ref) == nil)
	testing.expect(t, nonce_coord_find_floor(coord, 1, addr) >= 0)
	r5b, e5b := nonce_coord_reserve(coord, c, env.caller_a, 1, 5)
	testing.expect(t, e5b == nil && r5b.nonce == 5)
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, r5b.ref) == nil)
	testing.expect(t, nonce_coord_find_floor(coord, 1, addr) >= 0)
	testing.expect(t, nonce_coord_release(coord, c, env.caller_a, r6.ref) == nil)
	testing.expect(t, nonce_coord_find_floor(coord, 1, addr) == -1)
	testing.expect(t, !coord.accounts[0].used)

	// A second live account floor must survive release of the adjacent one.
	adj: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &adj, 2, 2))
	defer nonce_test_env_destroy(&adj)
	one, oe1 := nonce_coord_reserve(&adj.coord, &adj.c, adj.caller_a, 1, 5)
	testing.expect(t, oe1 == nil)
	adj.c.chain_id = u64(2)
	two, oe2 := nonce_coord_reserve(&adj.coord, &adj.c, adj.caller_a, 2, 5)
	testing.expect(t, oe2 == nil)
	testing.expect(t, nonce_coord_find_floor(&adj.coord, 1, addr) >= 0)
	testing.expect(t, nonce_coord_find_floor(&adj.coord, 2, addr) >= 0)
	adj.c.chain_id = u64(1)
	testing.expect(t, nonce_coord_release(&adj.coord, &adj.c, adj.caller_a, one.ref) == nil)
	testing.expect(t, nonce_coord_find_floor(&adj.coord, 1, addr) == -1)
	testing.expect(t, nonce_coord_find_floor(&adj.coord, 2, addr) >= 0)
	adj.c.chain_id = u64(2)
	testing.expect(t, nonce_coord_release(&adj.coord, &adj.c, adj.caller_a, two.ref) == nil)
}

@(test)
test_nonce_coord_fail_closed_and_zero_alloc :: proc(t: ^testing.T) {
	env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &env, 1, 1))
	defer nonce_test_env_destroy(&env)
	coord := &env.coord
	c := &env.c
	buf: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	attempt := nonce_test_attempt(3, NONCE_TEST_HASH_A)
	record, ok := nonce_test_record(attempt, buf[:])
	testing.expect(t, ok)

	// Full floor table for a second chain/signer fails before slot mutation.
	res, err := nonce_coord_reserve(coord, c, env.caller_a, 1, 3)
	testing.expect(t, err == nil && res.nonce == 3)
	c.chain_id = u64(2)
	_, ferr := nonce_coord_reserve(coord, c, env.caller_a, 2, 3)
	nonce_test_expect_invalid(t, ferr)
	c.chain_id = u64(1)
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, res.ref, attempt) == nil)

	// Init rejects nil/empty storage; zero-value storage slices fail closed.
	init_zero := nonce_coord_init(nil, env.slots[:1], env.accounts[:1])
	nonce_test_expect_invalid(t, init_zero)
	init_empty := nonce_coord_init(&env.coord, nil, env.accounts[:1])
	nonce_test_expect_invalid(t, init_empty)
	testing.expect_value(t, env.coord.slots[0].state, nonce_slot_state.Bound)
	// Failed init did not mutate the existing binding.
	testing.expect(t, nonce_coord_bind(coord, c, env.caller_a, res.ref, attempt) == nil)

	// All coordinator operations allocate nothing even with a tracking context.
	gen_env: Nonce_Test_Env
	testing.expect(t, nonce_test_env_init(t, &gen_env, 2, 1))
	defer nonce_test_env_destroy(&gen_env)
	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base, base)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	attempt_one := nonce_test_attempt(1, NONCE_TEST_HASH_A)
	context.allocator = ta

	r1, e1 := nonce_coord_reserve(&gen_env.coord, &gen_env.c, gen_env.caller_a, 1, 1)
	eb := nonce_coord_bind(&gen_env.coord, &gen_env.c, gen_env.caller_a, r1.ref, attempt_one)
	ri, ei := nonce_coord_import_unknown(&gen_env.coord, &gen_env.c, gen_env.caller_a, 1, record)
	er := nonce_coord_retire(&gen_env.coord, &gen_env.c, gen_env.caller_a, r1.ref, 2)
	erel := nonce_coord_release(&gen_env.coord, &gen_env.c, gen_env.caller_a, ri.ref)
	context.allocator = base

	testing.expect(t, track.total_allocation_count == 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect(t, e1 == nil && eb == nil && ei == nil && er == nil)
	testing.expect(t, erel != nil)
	e := erel
	error_destroy(&e, base)
}
