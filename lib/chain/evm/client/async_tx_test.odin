package client

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp "onaz:crypto/secp256k1"

ASYNC_TX_ANVIL1_KEY :: "59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"

@(private)
Async_Test_Host :: struct {
	session:   rpc.Async_Session,
	last_json: []u8,
	allocator: runtime.Allocator,
}

@(private)
async_test_host_init :: proc(h: ^Async_Test_Host) -> bool {
	s, err := rpc.async_session_init(4, context.allocator)
	if err != nil {
		return false
	}
	h.session = s
	h.allocator = context.allocator
	return true
}

@(private)
async_test_host_destroy :: proc(h: ^Async_Test_Host) {
	if len(h.last_json) > 0 {
		delete(h.last_json, h.allocator)
	}
	h.last_json = nil
	rpc.async_session_destroy(&h.session)
}

@(private)
async_test_client :: proc() -> Client {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	if lerr != .None {
		return {}
	}
	s: signer.Signer = local
	return client_init(rpc.client_init(rpc.Mock_Transport{}), s)
}

@(private)
async_test_replace_signer :: proc(t: ^testing.T, c: ^Client, hex_key: string) {
	replacement, lerr := signer.from_hex(hex_key)
	testing.expect_value(t, lerr, signer.Error.None)
	if lerr != .None {
		return
	}
	if s, ok := &c.signer.?; ok {
		signer.signer_destroy(s)
	}
	c.signer = replacement
}

@(private)
async_test_destroy_rpc_error :: proc(err: ^rpc.Error, allocator := context.allocator) {
	if err == nil {
		return
	}
	rpc.error_destroy(err, allocator)
}

@(private, require_results)
async_test_submit :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	s: ^Async_Tx_State,
	action: Async_Tx_Action,
) -> u64 {
	testing.expect_value(t, action.kind, Async_Tx_Action_Kind.Send)
	if action.kind != .Send {
		return 0
	}
	if len(h.last_json) > 0 {
		delete(h.last_json, h.allocator)
		h.last_json = nil
	}
	id, req, aerr := async_tx_begin(s, action, &h.session, h.allocator)
	testing.expect(t, aerr == nil)
	if aerr != nil {
		error_destroy(&aerr, h.allocator)
		return 0
	}
	h.last_json = req
	serr := async_tx_on_sent(s, action, id)
	testing.expect(t, serr == nil)
	if serr != nil {
		error_destroy(&serr, h.allocator)
		return 0
	}
	return id
}

@(private, require_results)
async_test_reply_envelope :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	id: u64,
	body: string,
) -> (Async_Tx_Action, Error) {
	res, cerr := rpc.async_complete(&h.session, id, body, h.allocator)
	reply := Async_Tx_Reply{request_id = id, result = res, err = cerr}
	act, terr := async_tx_on_reply(c, s, reply)
	if len(res) > 0 {
		delete(res, h.allocator)
	}
	if cerr != nil {
		async_test_destroy_rpc_error(&cerr, h.allocator)
	}
	return act, terr
}

@(private, require_results)
async_test_reply_result :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	id: u64,
	result_json: string,
) -> (Async_Tx_Action, Error) {
	b := strings.builder_make(h.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	id_buf: [24]u8
	digits, _ := strconv.write_uint(id_buf[:], id, 10)
	strings.write_string(&b, string(digits))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result_json)
	strings.write_byte(&b, '}')
	return async_test_reply_envelope(t, h, c, s, id, strings.to_string(b))
}

@(private, require_results)
async_test_reply_error :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	id: u64,
	code: i64,
	message: string,
	data: string,
) -> (Async_Tx_Action, Error) {
	b := strings.builder_make(h.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	id_buf: [24]u8
	digits, _ := strconv.write_uint(id_buf[:], id, 10)
	strings.write_string(&b, string(digits))
	strings.write_string(&b, `,"error":{"code":`)
	code_buf: [24]u8
	code_digits, _ := strconv.write_int(code_buf[:], code, 10)
	strings.write_string(&b, string(code_digits))
	strings.write_string(&b, `,"message":"`)
	strings.write_string(&b, message)
	strings.write_byte(&b, '"')
	if len(data) > 0 {
		strings.write_string(&b, `,"data":"`)
		strings.write_string(&b, data)
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `}}`)
	return async_test_reply_envelope(t, h, c, s, id, strings.to_string(b))
}

@(private)
async_test_request_has :: proc(h: ^Async_Test_Host, needle: string) -> bool {
	return strings.contains(string(h.last_json), needle)
}

@(private)
async_test_expect_send :: proc(t: ^testing.T, action: Async_Tx_Action, method: string) {
	testing.expect_value(t, action.kind, Async_Tx_Action_Kind.Send)
	testing.expect_value(t, action.method, method)
}

@(private)
async_tx_test_data := [2]u8{0xde, 0xad}

@(private)
async_test_full_req :: proc(to: types.Address) -> Tx_Request {
	return Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		data                     = async_tx_test_data[:],
		nonce                    = u64(7),
		gas_limit                = u64(21000),
		chain_id                 = u64(1),
		max_fee_per_gas          = types.u256_from_u64(200),
		max_priority_fee_per_gas = types.u256_from_u64(3),
		kind                     = tx.Tx_Type.Eip_1559,
	}
}

@(private, require_results)
async_test_sender_of_raw :: proc(raw: []u8) -> (types.Address, bool) {
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	if derr != .None {
		return {}, false
	}
	defer tx.signed_tx_destroy(&decoded, context.allocator)
	ctx, cerr := secp.context_create()
	if cerr != .None {
		return {}, false
	}
	defer secp.context_destroy(&ctx)
	sender, rerr := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
	if rerr != .None {
		return {}, false
	}
	return sender, true
}

@(private)
async_test_expect_full_approval_view :: proc(t: ^testing.T, s: ^Async_Tx_State, approval_token: u64) {
	_, stale_ok := async_tx_approval_view(s, approval_token + 1)
	testing.expect(t, !stale_ok)
	view, vok := async_tx_approval_view(s, approval_token)
	testing.expect(t, vok)
	if vok {
		cid, cok := view.chain_id.?
		testing.expect(t, cok && cid == 1)
		nonce, nok := view.nonce.?
		testing.expect(t, nok && nonce == 2)
		gas, gok := view.gas_limit.?
		testing.expect(t, gok && gas == 0x5208)
		mf, mok := view.max_fee_per_gas.?
		testing.expect(t, mok && types.u256_eq(mf, types.u256_from_u64(202)))
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, pok && types.u256_eq(pf, types.u256_from_u64(2)))
		val, vok2 := view.value.?
		testing.expect(t, vok2 && types.u256_eq(val, types.u256_from_u64(1)))
		data, dok := view.data.?
		testing.expect(t, dok && len(data) == 4 && data[0] == 0xde)
		kind, kok := view.kind.?
		testing.expect(t, kok && kind == tx.Tx_Type.Eip_1559)
		from, fok := view.from.?
		testing.expect(t, fok && from == must_addr(ANVIL0_HEX))
	}
}

@(private)
async_test_expect_raw_1559 :: proc(t: ^testing.T, raw: []u8) {
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	testing.expect_value(t, derr, tx.Error.None)
	if derr == .None {
		defer tx.signed_tx_destroy(&decoded, context.allocator)
		if e1559, ok := decoded.tx.(tx.Eip1559_Tx); ok {
			testing.expect_value(t, e1559.chain_id, u64(1))
			testing.expect_value(t, e1559.nonce, u64(2))
			testing.expect_value(t, e1559.gas_limit, u64(0x5208))
			testing.expect(t, types.u256_eq(e1559.max_fee_per_gas, types.u256_from_u64(202)))
			testing.expect(t, types.u256_eq(e1559.max_priority_fee_per_gas, types.u256_from_u64(2)))
		} else {
			testing.expect(t, false)
		}
	}
	sender, sok := async_test_sender_of_raw(raw)
	testing.expect(t, sok && sender == must_addr(ANVIL0_HEX))
}

@(test)
test_async_tx_full_flow_exact_approval_and_hash :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)

	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := Tx_Request{
		to    = to,
		value = types.u256_from_u64(1),
		data  = []u8{0xde, 0xad, 0xbe, 0xef},
	}
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
		return
	}
	async_test_expect_send(t, act, "eth_chainId")
	id := async_test_submit(t, &h, &s, act)
	testing.expect(t, async_test_request_has(&h, `"method":"eth_chainId"`))
	testing.expect(t, async_test_request_has(&h, `"params":[]`))

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	testing.expect(t, async_test_request_has(&h, `"params":["0x1","latest",[50]]`))

	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x60","0x64"],"gasUsedRatio":[0.67]}`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	id = async_test_submit(t, &h, &s, act)
	testing.expect(t, async_test_request_has(&h,
		`["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","pending"]`))

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x2"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_estimateGas")
	id = async_test_submit(t, &h, &s, act)
	testing.expect(t, async_test_request_has(&h, `"method":"eth_estimateGas"`))
	testing.expect(t, async_test_request_has(&h, `"to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8"`))
	testing.expect(t, !async_test_request_has(&h, `"nonce":`))
	testing.expect(t, !async_test_request_has(&h, `"chainId":`))

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x5208"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id = async_test_submit(t, &h, &s, act)
	testing.expect(t, async_test_request_has(&h, `"params":[]`))

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x2"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	testing.expect(t, act.approval_token != 0)

	async_test_expect_full_approval_view(t, &s, act.approval_token)

	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id = async_test_submit(t, &h, &s, act)

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, err == nil)
	cid, cok := c.chain_id.?
	testing.expect(t, cok && cid == 1)
	async_test_expect_send(t, act, "eth_sendRawTransaction")
	id = async_test_submit(t, &h, &s, act)

	raw, rok := extract_raw_tx(h.last_json, context.allocator)
	testing.expect(t, rok)
	if rok {
		defer delete(raw, context.allocator)
		async_test_expect_raw_1559(t, raw)
	}

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"` + SEND_TX_HASH + `"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Submitted)
	testing.expect_value(t, act.tx_hash, must_hash(SEND_TX_HASH))
	testing.expect_value(t, s.phase, Async_Tx_Phase.Done)

	late, lerr := async_tx_on_reply(&c, &s, Async_Tx_Reply{
		request_id = id,
		result     = `"0x1"`,
	})
	testing.expect(t, lerr == nil)
	testing.expect_value(t, late.kind, Async_Tx_Action_Kind.None)
}

@(test)
test_async_tx_approval_reject_stale_token_and_restart :: proc(t: ^testing.T) {
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	req := async_test_full_req(to)
	// Mutate a private copy: other tests sign the shared fixture concurrently.
	data := async_tx_test_data
	req.data = data[:]
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	first_token := act.approval_token
	data[0] = 0x00

	view, vok := async_tx_approval_view(&s, first_token)
	testing.expect(t, vok)
	if vok {
		got, dok := view.data.?
		testing.expect(t, dok && len(got) == 2 && got[0] == 0xde)
	}

	act, err = async_tx_approve(&c, &s, first_token, false)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Cancelled)
	_, stale_view := async_tx_approval_view(&s, first_token)
	testing.expect(t, !stale_view)

	_, stale_err := async_tx_approve(&c, &s, first_token, true)
	testing.expect(t, stale_err != nil)
	error_destroy(&stale_err, context.allocator)

	req2 := async_test_full_req(to)
	act, err = async_tx_start(&c, &s, req2, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	testing.expect(t, act.approval_token != first_token)

	_, old_err := async_tx_approve(&c, &s, first_token, true)
	testing.expect(t, old_err != nil)
	error_destroy(&old_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Awaiting_Approval)

	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
}

@(test)
test_async_tx_stale_replies_duplicate_send_and_cancel :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)

	req := Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		chain_id                 = u64(1),
		gas_limit                = u64(21000),
		gas_price                = types.u256_from_u64(5),
		kind                     = tx.Tx_Type.Legacy,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	first_action := act
	id := async_test_submit(t, &h, &s, act)

	dup_sent := async_tx_on_sent(&s, first_action, id)
	testing.expect(t, dup_sent != nil)
	error_destroy(&dup_sent, context.allocator)

	dup_id, dup_req, dup_err := async_tx_begin(&s, first_action, &h.session, h.allocator)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, h.allocator)
	testing.expect_value(t, dup_id, u64(0))
	testing.expect_value(t, len(dup_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)

	wrong, werr := async_tx_on_reply(&c, &s, Async_Tx_Reply{
		request_id = id + 50,
		result     = `"0x9"`,
	})
	testing.expect(t, werr == nil)
	testing.expect_value(t, wrong.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Awaiting_Reply)

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x9"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)

	late_old, lerr := async_tx_on_reply(&c, &s, Async_Tx_Reply{
		request_id = id,
		result     = `"0x9"`,
	})
	testing.expect(t, lerr == nil)
	testing.expect_value(t, late_old.kind, Async_Tx_Action_Kind.None)

	// Reject the pending approval, then restart after terminal state.
	rejected, reject_err := async_tx_approve(&c, &s, act.approval_token, false)
	testing.expect(t, reject_err == nil)
	testing.expect_value(t, rejected.kind, Async_Tx_Action_Kind.Cancelled)

	req2 := req
	req2.nonce = nil
	req2.gas_price = types.u256_from_u64(5)
	act, err = async_tx_start(&c, &s, req2, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	id2 := async_test_submit(t, &h, &s, act)
	// Cancel reports the outstanding id and ignores a late reply.
	cancelled, cerr := async_tx_cancel(&s)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, cancelled.request_id, id2)
	testing.expect_value(t, rpc.async_cancel(&h.session, cancelled.request_id), true)
	late_cancel, lcerr := async_tx_on_reply(&c, &s, Async_Tx_Reply{
		request_id = id2,
		result     = `"0x9"`,
	})
	testing.expect(t, lcerr == nil)
	testing.expect_value(t, late_cancel.kind, Async_Tx_Action_Kind.None)
	repeat, rerr := async_tx_cancel(&s)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, repeat.kind, Async_Tx_Action_Kind.None)
}
