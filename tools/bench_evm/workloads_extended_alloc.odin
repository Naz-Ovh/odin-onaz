// Allocation pass for the extended EVM/WebAuthn workloads.
package bench_evm

import "base:runtime"
import "core:mem"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import webauthn "onaz:crypto/webauthn"

EXT_ALLOC_ITERS :: ALLOC_ITERS

@(private)
Alloc_Scope :: struct {
	track: mem.Tracking_Allocator,
	old:   runtime.Allocator,
	ta:    runtime.Allocator,
}

@(private)
alloc_scope_begin :: proc(scope: ^Alloc_Scope) {
	scope^ = Alloc_Scope{}
	mem.tracking_allocator_init(&scope.track, context.allocator)
	scope.old = context.allocator
	scope.ta = mem.tracking_allocator(&scope.track)
	context.allocator = scope.ta
	mem.tracking_allocator_reset(&scope.track)
}

@(private)
alloc_scope_end :: proc(scope: ^Alloc_Scope) {
	context.allocator = scope.old
	mem.tracking_allocator_destroy(&scope.track)
}

@(private)
alloc_abi_decode_transfer :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< EXT_ALLOC_ITERS {
		vals, derr := abi.decode_call(
			ABI_DECODE_SELECTOR, ABI_DECODE_TYPES[:],
			ABI_DECODE_CALLS[i & 7][:], scope.ta,
		)
		assert(derr == .None && len(vals) == 2)
		sink = abi_decoded_sink(sink, vals)
		abi.values_destroy(vals, scope.ta)
	}
	return finish_alloc(
		.Abi_Decode_Transfer, "Abi_Decode_Transfer", &scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_tx_decode_eip1559 :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for _ in 0 ..< EXT_ALLOC_ITERS {
		d, e := tx.signed_tx_decode(TX1559_RAW, scope.ta)
		assert(e == .None)
		sink = tx1559_sink(sink, d)
		tx.signed_tx_destroy(&d, scope.ta)
	}
	return finish_alloc(
		.Tx_Decode_Eip1559_Signed, "Tx_Decode_Eip1559_Signed",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_tx_encode_7702 :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	stx := TX7702_FIXTURE
	for i in 0 ..< EXT_ALLOC_ITERS {
		stx.signature.y_parity = u8(i & 1)
		out, e := tx.signed_tx_encode(stx, scope.ta)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, scope.ta)
	}
	return finish_alloc(
		.Tx_Encode_Eip7702_Signed, "Tx_Encode_Eip7702_Signed",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_userop_pack_hash :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	op := USEROP_V08
	sink: u64
	for i in 0 ..< EXT_ALLOC_ITERS {
		op.verification_gas_limit = types.u256_from_u64(100_000 + u64(i & 7))
		p, pe := client.user_operation_pack_fields(&op)
		assert(pe == .None)
		h, he := client.user_operation_hash(&op)
		assert(he == .None)
		sink = userop_sink(sink, p, h)
	}
	return finish_alloc(
		.UserOp_Pack_Hash_V08, "UserOp_Pack_Hash_V08", &scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_bundler_request_buf :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	buf: [1024]u8
	op := USEROP_V08
	sink: u64
	for i in 0 ..< EXT_ALLOC_ITERS {
		op.nonce = types.u256_from_u64(42 + u64(i & 63))
		out, e := client.bundler_request_send_params_buf(
			&op, BUNDLER_SIGNATURE[:], buf[:],
		)
		assert(e == nil && out != nil)
		sink = bytes_sink(sink, out)
	}
	return finish_alloc(
		.Bundler_Request_Encode_Buf, "Bundler_Request_Encode_Buf",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_multicall3_16 :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< EXT_ALLOC_ITERS {
		MC_CALL_DATA[0] = u8(i)
		out, e := client.multicall3_aggregate3_calldata_buf(MC_CALLS[:], MC_ENCODE_BUF[:])
		assert(e == nil && len(out) > 0)
		views, ve := client.multicall3_decode_aggregate3_view(
			MC_RESULT_WIRE, 16, MC_DECODE_VIEWS[:],
		)
		assert(ve == nil && len(views) == 16)
		sink = bytes_sink(sink, out)
		sink = mc_views_sink(sink, views)
	}
	return finish_alloc(
		.Multicall3_16_Encode_Decode, "Multicall3_16_Encode_Decode",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_eip5792_send_calls :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for _ in 0 ..< EXT_ALLOC_ITERS {
		out, e := eip5792.wallet_send_calls_params_json(EIP5792_PARAMS, scope.ta)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, transmute([]u8)out)
		delete(out, scope.ta)
	}
	return finish_alloc(
		.Eip5792_Send_Calls_Encode, "Eip5792_Send_Calls_Encode",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_webauthn_reg_verify :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	reg_opts := wa_reg_options()
	reg_resp := wa_reg_response()
	a_opts := wa_assertion_options()
	a_resp := wa_assertion_response()
	sink: u64
	for _ in 0 ..< EXT_ALLOC_ITERS {
		r, re := webauthn.verify_registration_none(reg_opts, reg_resp)
		assert(re == .None)
		a, ae := webauthn.verify_assertion(a_opts, a_resp)
		assert(ae == .None)
		sink += u64(r.flags) + u64(r.sign_count) + u64(a.flags) + u64(a.sign_count)
	}
	return finish_alloc(
		.WebAuthn_Reg_And_Verify_ES256, "WebAuthn_Reg_And_Verify_ES256",
		&scope.track, EXT_ALLOC_ITERS, sink,
	)
}
