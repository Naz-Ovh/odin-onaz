package evm_rpc

import "core:testing"

@(test)
test_async_result_decode_result_u64 :: proc(t: ^testing.T) {
	s, ierr := async_session_init(1)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	id, req, berr := async_begin(&s, "eth_chainId")
	testing.expect(t, berr == nil)
	defer delete(req)
	result, cerr := async_complete(&s, id, `{"jsonrpc":"2.0","id":1,"result":"0x7a69"}`)
	testing.expect(t, cerr == nil)
	defer delete(result)

	chain_id, derr := decode_result_u64(result, context.allocator)
	testing.expect(t, derr == nil)
	testing.expect_value(t, chain_id, u64(31337))

	_, bad := decode_result_u64(`"0x"`, context.allocator)
	testing.expect(t, bad == Decode_Error.Invalid_Quantity)
	_, overflow := decode_result_u64(`"0x10000000000000000"`, context.allocator)
	testing.expect(t, overflow == Decode_Error.Overflow)
}

@(test)
test_async_result_decode_result_receipt :: proc(t: ^testing.T) {
	s, ierr := async_session_init(1)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	id, req, berr := async_begin(&s, "eth_getTransactionReceipt", `["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"]`)
	testing.expect(t, berr == nil)
	defer delete(req)
	envelope := `{"jsonrpc":"2.0","id":1,"result":` + RECEIPT_JSON + `}`
	result, cerr := async_complete(&s, id, envelope)
	testing.expect(t, cerr == nil)
	defer delete(result)

	maybe_receipt, derr := decode_result_receipt(result, context.allocator)
	testing.expect(t, derr == nil)
	receipt, has_receipt := maybe_receipt.?
	testing.expect(t, has_receipt)
	if has_receipt {
		testing.expect(t, receipt.transaction_hash == test_hash(TX_HASH))
		testing.expect_value(t, receipt.block_number.(u64), u64(0x103a8b7))
		testing.expect_value(t, receipt.status.(u64), u64(1))
		to, has_to := receipt.to.?
		testing.expect(t, has_to)
		if has_to {
			testing.expect(t, to == test_addr(ADDR_TO))
		}
		testing.expect_value(t, len(receipt.logs), 1)
		receipt_destroy(&receipt)
	}

	null_receipt, null_err := decode_result_receipt("null", context.allocator)
	testing.expect(t, null_err == nil)
	_, has_null := null_receipt.?
	testing.expect(t, !has_null)

	_, bad := decode_result_receipt(`{}`, context.allocator)
	testing.expect(t, bad == Decode_Error.Missing_Field)
}
