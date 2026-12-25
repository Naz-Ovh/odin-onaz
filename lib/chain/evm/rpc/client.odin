package evm_rpc

import "base:runtime"
import types "onaz:chain/evm/types"
import "onaz:net/jsonrpc"

// Client is a JSON-RPC 2.0 client bound to one Transport. The zero value is
// not initialized; create it with client_init and release resources with
// client_destroy. next_id starts at 1 and increments for each request.
Client :: struct {
	transport:          Transport,
	next_id:            u64,
	max_response_bytes: u64,
	allocator:          runtime.Allocator,
}

// client_init wraps transport in a Client. The client takes ownership of
// any transport resources (Http_Transport pool and owned url); do not use
// or destroy the original transport separately afterwards.
client_init :: proc(transport: Transport, allocator := context.allocator) -> Client {
	return Client{
		transport          = transport,
		next_id            = 1,
		max_response_bytes = DEFAULT_MAX_RESPONSE_BYTES,
		allocator          = allocator,
	}
}

// client_destroy releases transport resources owned by the client. It is
// safe on a zero Client.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	transport_destroy(&c.transport, c.allocator)
	c.transport = Http_Transport{}
	c.next_id = 0
	c.max_response_bytes = 0
}

// client_next_id returns the next request id and advances the counter.
client_next_id :: proc(c: ^Client) -> u64 {
	return jsonrpc.next_id(&c.next_id)
}

@(private, require_results)
client_send_bytes :: proc(c: ^Client, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	body, terr := transport_send(c.transport, request_bytes, allocator)
	if terr != nil {
		return nil, terr
	}
	checked, err := jsonrpc.check_response_size(body, c.max_response_bytes, allocator)
	return checked, generic_error(err)
}

// client_batch_send sends a batch request built with batch_begin/
// request_begin/request_end/batch_end and parses the response array.
// Responses are matched to requests by id with batch_response_find. Release
// the result with batch_responses_destroy.
@(require_results)
client_batch_send :: proc(c: ^Client, request_bytes: []u8, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	body, terr := client_send_bytes(c, request_bytes, allocator)
	if terr != nil {
		return nil, terr
	}
	defer if len(body) > 0 {
		delete(body, allocator)
	}
	return parse_batch_responses(string(body), allocator)
}

@(private, require_results)
client_perform_single :: proc(c: ^Client, id: u64, request_json: string, allocator: runtime.Allocator) -> (string, Error) {
	body, terr := client_send_bytes(c, transmute([]u8)request_json, allocator)
	if terr != nil {
		return "", terr
	}
	defer if len(body) > 0 {
		delete(body, allocator)
	}
	result, perr := jsonrpc.parse_single_result(string(body), id, allocator)
	return result, generic_error(perr)
}

// client_perform_built sends the finished request in rb and frees its text before
// the caller decodes the owned raw result.
@(private, require_results)
client_perform_built :: proc(
	c: ^Client,
	id: u64,
	rb: ^jsonrpc.Request_Builder,
	allocator: runtime.Allocator,
) -> (string, Error) {
	request, err := jsonrpc.request_builder_finish(rb)
	if err != nil {
		return "", generic_error(err)
	}
	defer delete(request, allocator)
	return client_perform_single(c, id, request, allocator)
}

// chain_id returns eth_chainId.
@(require_results)
chain_id :: proc(c: ^Client, allocator := context.allocator) -> (u64, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_chainId")
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// block_number returns eth_blockNumber.
@(require_results)
block_number :: proc(c: ^Client, allocator := context.allocator) -> (u64, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_blockNumber")
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// get_balance returns eth_getBalance as wei.
@(require_results)
get_balance :: proc(c: ^Client, addr: types.Address, block: Block_Tag, allocator := context.allocator) -> (types.U256, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getBalance")
	param_address(b, addr)
	param_block_tag(b, block)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_u256(raw, allocator)
}

// get_transaction_count returns eth_getTransactionCount (the account nonce).
@(require_results)
get_transaction_count :: proc(c: ^Client, addr: types.Address, block: Block_Tag, allocator := context.allocator) -> (u64, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getTransactionCount")
	param_address(b, addr)
	param_block_tag(b, block)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// gas_price returns eth_gasPrice.
@(require_results)
gas_price :: proc(c: ^Client, allocator := context.allocator) -> (types.U256, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_gasPrice")
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_u256(raw, allocator)
}

// max_priority_fee_per_gas returns eth_maxPriorityFeePerGas.
@(require_results)
max_priority_fee_per_gas :: proc(c: ^Client, allocator := context.allocator) -> (types.U256, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_maxPriorityFeePerGas")
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_u256(raw, allocator)
}

// fee_history returns eth_feeHistory. block_count must be nonzero; percentiles
// must be empty or finite strictly increasing values in [0, 100]. Invalid
// requests fail before any RPC. Responses are checked for ratio bounds,
// baseFeePerGas length n+1, reward row/width consistency when present,
// oldestBlock arithmetic and <= requested block count; truncation is accepted.
@(require_results)
fee_history :: proc(c: ^Client, block_count: u64, newest: Block_Tag, percentiles: []f64, allocator := context.allocator) -> (Fee_History, Error) {
	if block_count == 0 {
		return {}, Decode_Error.Invalid_Quantity
	}
	previous: f64
	for percentile, i in percentiles {
		if !(percentile >= 0 && percentile <= 100) ||
			(i > 0 && percentile <= previous) {
			return {}, Decode_Error.Invalid_Quantity
		}
		previous = percentile
	}
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_feeHistory")
	param_quantity_u64(b, block_count)
	param_block_tag(b, newest)
	param_percentiles(b, percentiles)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_fee_history(raw, block_count, len(percentiles), allocator)
}

// estimate_gas returns eth_estimateGas.
@(require_results)
estimate_gas :: proc(c: ^Client, req: Call_Request, allocator := context.allocator) -> (u64, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_estimateGas")
	param_call_object(b, req)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// call returns the raw return bytes of eth_call. The caller owns and
// deletes the returned slice with allocator.
@(require_results)
call :: proc(c: ^Client, req: Call_Request, block: Block_Tag, allocator := context.allocator) -> ([]u8, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_call")
	param_call_object(b, req)
	param_block_tag(b, block)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_bytes(raw, allocator)
}

// send_raw_transaction submits signed transaction bytes via
// eth_sendRawTransaction and returns the transaction hash.
@(require_results)
send_raw_transaction :: proc(c: ^Client, raw_tx: []u8, allocator := context.allocator) -> (types.Hash, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_sendRawTransaction")
	param_bytes(b, raw_tx)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_hash(raw, allocator)
}

// get_transaction_receipt returns eth_getTransactionReceipt, or nil when
// the node reports null (pending/unknown transaction).
@(require_results)
get_transaction_receipt :: proc(c: ^Client, hash: types.Hash, allocator := context.allocator) -> (Maybe(Receipt), Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getTransactionReceipt")
	param_hash(b, hash)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_receipt(raw, allocator)
}

// get_transaction_by_hash returns eth_getTransactionByHash, or nil for null.
@(require_results)
get_transaction_by_hash :: proc(c: ^Client, hash: types.Hash, allocator := context.allocator) -> (Maybe(Transaction_Info), Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getTransactionByHash")
	param_hash(b, hash)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_transaction(raw, allocator)
}

// get_block_by_number returns eth_getBlockByNumber, or nil for null.
@(require_results)
get_block_by_number :: proc(c: ^Client, tag: Block_Tag, full_txs := false, allocator := context.allocator) -> (Maybe(Block_Header), Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getBlockByNumber")
	param_block_tag(b, tag)
	param_bool(b, full_txs)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_block(raw, allocator)
}

// get_logs returns eth_getLogs results. Release with logs_destroy.
@(require_results)
get_logs :: proc(c: ^Client, filter: Log_Filter, allocator := context.allocator) -> ([]Log, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getLogs")
	param_log_filter(b, filter)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_logs(raw, allocator)
}

// get_code returns the contract bytecode at addr.
@(require_results)
get_code :: proc(c: ^Client, addr: types.Address, block: Block_Tag, allocator := context.allocator) -> ([]u8, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getCode")
	param_address(b, addr)
	param_block_tag(b, block)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_bytes(raw, allocator)
}

// get_storage_at returns the storage slot value at addr and slot.
@(require_results)
get_storage_at :: proc(c: ^Client, addr: types.Address, slot: types.U256, block: Block_Tag, allocator := context.allocator) -> (types.U256, Error) {
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_getStorageAt")
	param_address(b, addr)
	param_quantity_u256(b, slot)
	param_block_tag(b, block)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_storage(raw, allocator)
}
