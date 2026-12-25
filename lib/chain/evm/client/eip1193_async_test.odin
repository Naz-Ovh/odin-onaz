package client

// Core async wallet router tests: accounts, personal_sign, typed data and
// table safeguards.

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"

@(private)
Aw_Host :: struct {
	c:         ^Client,
	s:         ^Async_Wallet_State,
	session:   rpc.Async_Session,
	allocator: runtime.Allocator,
	has_host:  bool,
	last_body: []u8,
}

@(private)
aw_host_init :: proc(h: ^Aw_Host, c: ^Client, s: ^Async_Wallet_State, allocator: runtime.Allocator) -> bool {
	sess, err := rpc.async_session_init(8, allocator)
	if err != nil {
		return false
	}
	h.c = c
	h.s = s
	h.session = sess
	h.allocator = allocator
	h.has_host = true
	return true
}

@(private)
aw_host_destroy :: proc(h: ^Aw_Host) {
	if len(h.last_body) > 0 {
		delete(h.last_body, h.allocator)
	}
	if h.has_host {
		rpc.async_session_destroy(&h.session)
	}
	h^ = {}
}

@(private, require_results)
aw_submit :: proc(t: ^testing.T, h: ^Aw_Host, action: Async_Wallet_Action) -> u64 {
	testing.expect_value(t, action.kind, Async_Wallet_Action_Kind.Send)
	if action.kind != .Send {
		return 0
	}
	if len(h.last_body) > 0 {
		delete(h.last_body, h.allocator)
		h.last_body = nil
	}
	id, body, berr := async_wallet_begin(h.c, h.s, action, &h.session, h.allocator)
	testing.expect(t, berr == nil)
	if berr != nil {
		e := berr
		error_destroy(&e, h.allocator)
		return 0
	}
	h.last_body = body
	serr := async_wallet_on_sent(h.s, action, id)
	testing.expect(t, serr == nil)
	return id
}

@(private, require_results)
aw_reply_raw :: proc(
	t: ^testing.T,
	h: ^Aw_Host,
	id: u64,
	result_json: string,
) -> (Async_Wallet_Action, Error) {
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
	reply := Async_Wallet_Reply{request_id = id, result = res, err = cerr}
	act, err := async_wallet_on_reply(h.c, h.s, reply)
	if len(res) > 0 {
		delete(res, h.allocator)
	}
	if cerr != nil {
		e := cerr
		rpc.error_destroy(&e, h.allocator)
	}
	return act, err
}

@(private, require_results)
aw_reply_err :: proc(
	t: ^testing.T,
	h: ^Aw_Host,
	id: u64,
	code: i64,
	message: string,
) -> (Async_Wallet_Action, Error) {
	b := strings.builder_make(h.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	id_buf: [24]u8
	digits, _ := strconv.write_uint(id_buf[:], id, 10)
	strings.write_string(&b, string(digits))
	strings.write_string(&b, `,"error":{"code":`)
	code_buf: [24]u8
	cdigits, _ := strconv.write_int(code_buf[:], code, 10)
	strings.write_string(&b, string(cdigits))
	strings.write_string(&b, `,"message":`)
	rpc.write_json_string(&b, message)
	strings.write_string(&b, `}}`)
	res, cerr := rpc.async_complete(&h.session, id, strings.to_string(b), h.allocator)
	reply := Async_Wallet_Reply{request_id = id, result = res, err = cerr}
	act, err := async_wallet_on_reply(h.c, h.s, reply)
	if len(res) > 0 {
		delete(res, h.allocator)
	}
	if cerr != nil {
		e := cerr
		rpc.error_destroy(&e, h.allocator)
	}
	return act, err
}

@(private)
aw_expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
aw_expect_code :: proc(t: ^testing.T, err: Error, code: i64) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), code)
		e := err
		error_destroy(&e, context.allocator)
	}
}

@(private, require_results)
aw_personal_params :: proc() -> string {
	return `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
}

@(test)
test_async_wallet_accounts_and_personal_sign_parity :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	mock := rpc.Mock_Transport{}
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	sg: signer.Signer = local
	c := client_init(rpc.client_init(mock), sg, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	state := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c, &state, origin_approval_hook)

	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)

	act, err := async_wallet_start(&c, &st, caller, "eth_accounts", "[]", ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	testing.expect_value(t, act.result, "[]")
	delete(act.result, ta)

	act, err = async_wallet_start(&c, &st, caller, "eth_requestAccounts", "[]", ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	view, vok := async_wallet_approval_view(&st, act.approval_token)
	testing.expect(t, vok && view.method == "eth_requestAccounts" && view.origin == ORIGIN_A)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	testing.expect_value(t, act.result, "[" + "\"" + ANVIL0_HEX + "\"" + "]")
	delete(act.result, ta)

	params := aw_personal_params()
	act, err = async_wallet_start(&c, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	view, vok = async_wallet_approval_view(&st, act.approval_token)
	testing.expect(t, vok && view.method == "personal_sign" && len(view.message) == 5)
	act, err = async_wallet_approve(&c, &st, act.approval_token, false)
	aw_expect_code(t, err, EIP1193_USER_REJECTED)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Cancelled)

	act, err = async_wallet_start(&c, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	c.approve = nil
	c.approve_user = nil
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	client_set_approval_hook(&c, &state, origin_approval_hook)
	sync_sig, serr := wallet_handle_request_from(&c, caller, "personal_sign", params, ta)
	testing.expect(t, serr == nil)
	testing.expect_value(t, act.result, sync_sig)
	delete(act.result, ta)
	delete(sync_sig, ta)

	// No RPC after approval for personal_sign.
	act, err = async_wallet_start(&c, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	_, _ = async_wallet_approval_view(&st, act.approval_token)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	delete(act.result, ta)
}

@(test)
test_async_wallet_typed_data_chain_checks_and_no_chain_rpc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	local, _ := signer.from_hex(ANVIL0_KEY)
	sg: signer.Signer = local
	c := client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)

	// Typed data without chainId: approve then sign, no RPC.
	b := strings.builder_make(ta)
	defer strings.builder_destroy(&b)
	no_chain := `{"types":{"EIP712Domain":[{"name":"name","type":"string"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T"},"message":{"contents":"hi"}}`
	strings.write_byte(&b, '[')
	rpc.write_json_string(&b, ANVIL0_HEX)
	strings.write_byte(&b, ',')
	rpc.write_json_string(&b, no_chain)
	strings.write_byte(&b, ']')
	params := strings.to_string(b)
	act, err := async_wallet_start(&c, &st, caller, "eth_signTypedData_v4", params, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	delete(act.result, ta)

	// Typed data with chainId: pre check, approve, post check.
	chain_json := `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"chainId","type":"uint256"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T","chainId":1},"message":{"contents":"hi"}}`
	b2 := strings.builder_make(ta)
	defer strings.builder_destroy(&b2)
	strings.write_byte(&b2, '[')
	rpc.write_json_string(&b2, ANVIL0_HEX)
	strings.write_byte(&b2, ',')
	rpc.write_json_string(&b2, chain_json)
	strings.write_byte(&b2, ']')
	chain_params := strings.to_string(b2)
	act, err = async_wallet_start(&c, &st, caller, "eth_signTypedData_v4", chain_params, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_chainId")
	id := aw_submit(t, &h, act)
	act, err = aw_reply_raw(t, &h, id, `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_chainId")
	id = aw_submit(t, &h, act)
	// Post-approval live chain changed: reject without signing.
	act, err = aw_reply_raw(t, &h, id, `"0x89"`)
	aw_expect_code(t, err, EIP1193_INVALID_PARAMS)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.None)
}

