package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
Reentrant_Begin :: struct {
	state:   ^Async_Wallet_State,
	session: ^rpc.Async_Session,
	refused: bool,
}

// reentrant_begin cancels and destroys the request from inside the host callback.
@(private)
reentrant_begin :: proc(
	user: rawptr,
	target: ^rpc.Client,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	e := (^Reentrant_Begin)(user)
	act, err := async_wallet_cancel(e.state)
	async_wallet_destroy(e.state)
	e.refused = err != nil && act.kind == .None && e.state.phase == .Sending
	id, body, berr := rpc.async_begin_builder(e.session, method, params_user, params_build, context.allocator)
	if len(body) > 0 {
		delete(body, context.allocator)
	}
	return id, berr
}

// A site that loses its permission while its transaction is on the wire must
// still get Unknown with the hash, and callbacks cannot free a live request.
@(test)
test_async_wallet_recovery_revoked_after_raw_send_keeps_hash :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	origin_buf: [ASYNC_TX_ATTEMPT_MAX_ORIGIN]u8
	record_buf: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	rec: Async_Tx_Recovery_State
	defer async_tx_recovery_destroy(&rec)
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)

	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	scratch := Async_Tx_Recovery_Scratch{origin = origin_buf[:], record = record_buf[:]}
	act, err := async_wallet_start_recovery(&c, &st, caller, "eth_sendTransaction", params, &rec, scratch, ta)
	testing.expect(t, err == nil)
	ok: bool
	act, ok = r3_fill_send_tx(t, &h, &st, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Prepare)
	hash := act.attempt.hash
	save := Async_Tx_Recovery_Save{
		prepare_generation = act.prepare_generation,
		storage_session    = 9,
		op_id              = 1,
		next_revision      = 1,
	}
	testing.expect(t, async_wallet_recovery_register_save(&c, &st, save) == nil)
	act, err = async_wallet_recovery_arm(&c, &st, Async_Tx_Recovery_Commit{
		prepare_generation = act.prepare_generation,
		storage_session    = 9,
		op_id              = 1,
		revision           = 1,
		record             = record_buf[:ASYNC_TX_ATTEMPT_FIXED_BYTES + len(ORIGIN_A)],
	})
	testing.expect(t, err == nil)
	testing.expect_value(t, act.method, "eth_sendRawTransaction")

	env := Reentrant_Begin{state = &st, session = &h.session}
	id, berr := async_wallet_begin_host(&c, &st, act, reentrant_begin, &env)
	testing.expect(t, berr == nil)
	testing.expect(t, env.refused)
	testing.expect(t, async_wallet_on_sent(&st, act, id) == nil)

	testing.expect(t, origin_permissions_revoke(&perms, ORIGIN_A))
	hash_json, herr := format_hash_json(hash, ta)
	testing.expect(t, herr == nil)
	defer delete(hash_json, ta)
	act, err = async_wallet_on_reply(&c, &st, Async_Wallet_Reply{request_id = id, result = hash_json})
	testing.expect(t, err != nil)
	error_destroy(&err, ta)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Unknown)
	testing.expect_value(t, act.tx_hash, hash)
	testing.expect(t, hash != (types.Hash{}))
	testing.expect_value(t, st.phase, Async_Wallet_Phase.Unknown)
}
