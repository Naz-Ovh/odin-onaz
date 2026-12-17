package sui_rpc

import "base:runtime"
import "core:strings"
import sui "onaz:chain/sui/core"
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
	c^ = {}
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

// get_balance returns suix_getBalance for owner and coin_type (default SUI).
@(require_results)
get_balance :: proc(
	c: ^Client,
	owner: sui.Address,
	coin_type := DEFAULT_COIN_TYPE,
	allocator := context.allocator,
) -> (Balance, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "suix_getBalance")
	param_address(&b, owner)
	param_string(&b, coin_type)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_balance(raw, allocator)
}

// get_all_balances returns suix_getAllBalances for owner.
@(require_results)
get_all_balances :: proc(
	c: ^Client,
	owner: sui.Address,
	allocator := context.allocator,
) -> ([]Balance, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "suix_getAllBalances")
	param_address(&b, owner)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_all_balances(raw, allocator)
}

// get_coins returns one page of suix_getCoins for owner. An empty cursor
// sends null; limit 0 sends null (server default).
@(require_results)
get_coins :: proc(
	c: ^Client,
	owner: sui.Address,
	coin_type := DEFAULT_COIN_TYPE,
	cursor := "",
	limit: u64 = 0,
	allocator := context.allocator,
) -> (Coin_Page, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "suix_getCoins")
	param_address(&b, owner)
	param_string(&b, coin_type)
	if len(cursor) == 0 {
		param_null(&b)
	} else {
		param_string(&b, cursor)
	}
	if limit == 0 {
		param_null(&b)
	} else {
		param_uint(&b, limit)
	}
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_coins(raw, allocator)
}

// get_object returns sui_getObject. A missing object is reported in the
// result's error field, not as an RPC error.
@(require_results)
get_object :: proc(
	c: ^Client,
	id: sui.Address,
	options := Object_Data_Options{},
	allocator := context.allocator,
) -> (Object_Response, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	req_id := client_next_id(c)
	request_begin(&b, req_id, "sui_getObject")
	param_address(&b, id)
	param_object_options(&b, options)
	request_end(&b)
	raw, err := client_perform_single(c, req_id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_object(raw, allocator)
}

// multi_get_objects returns sui_multiGetObjects for ids.
@(require_results)
multi_get_objects :: proc(
	c: ^Client,
	ids: []sui.Address,
	options := Object_Data_Options{},
	allocator := context.allocator,
) -> ([]Object_Response, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_multiGetObjects")
	param_address_array(&b, ids)
	param_object_options(&b, options)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_objects(raw, allocator)
}

// get_reference_gas_price returns suix_getReferenceGasPrice as MIST.
@(require_results)
get_reference_gas_price :: proc(c: ^Client, allocator := context.allocator) -> (u64, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "suix_getReferenceGasPrice")
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// get_latest_checkpoint_sequence_number returns
// sui_getLatestCheckpointSequenceNumber.
@(require_results)
get_latest_checkpoint_sequence_number :: proc(
	c: ^Client,
	allocator := context.allocator,
) -> (u64, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_getLatestCheckpointSequenceNumber")
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_u64(raw, allocator)
}

// get_chain_identifier returns sui_getChainIdentifier (the first 8 hex
// digits of the chain's genesis checkpoint digest).
@(require_results)
get_chain_identifier :: proc(c: ^Client, allocator := context.allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_getChainIdentifier")
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return "", err
	}
	defer delete(raw, allocator)
	return decode_result_chain_identifier(raw, allocator)
}

// dry_run_transaction_block returns sui_dryRunTransactionBlock for the BCS
// transaction bytes.
@(require_results)
dry_run_transaction_block :: proc(
	c: ^Client,
	tx_bytes: []u8,
	allocator := context.allocator,
) -> (Dry_Run_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_dryRunTransactionBlock")
	param_base64_bytes(&b, tx_bytes, allocator)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_dry_run(raw, allocator)
}

// execute_transaction_block submits signed BCS transaction bytes via
// sui_executeTransactionBlock and returns the digest and optional effects.
@(require_results)
execute_transaction_block :: proc(
	c: ^Client,
	tx_bytes: []u8,
	signatures: []string,
	options := Transaction_Options{},
	request_type := Request_Type.Wait_For_Local_Execution,
	allocator := context.allocator,
) -> (Transaction_Block_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_executeTransactionBlock")
	param_base64_bytes(&b, tx_bytes, allocator)
	param_string_array(&b, signatures)
	param_transaction_options(&b, options)
	param_request_type(&b, request_type)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_transaction_block(raw, allocator)
}

// get_transaction_block returns sui_getTransactionBlock for digest.
@(require_results)
get_transaction_block :: proc(
	c: ^Client,
	digest: string,
	options := Transaction_Options{},
	allocator := context.allocator,
) -> (Transaction_Block_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "sui_getTransactionBlock")
	param_string(&b, digest)
	param_transaction_options(&b, options)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_transaction_block(raw, allocator)
}

// query_events returns one page of suix_queryEvents. A zero cursor
// (empty tx_digest) sends null; limit 0 sends null (server default).
@(require_results)
query_events :: proc(
	c: ^Client,
	filter: Event_Filter,
	cursor := Event_Id{},
	limit: u64 = 0,
	descending_order := false,
	allocator := context.allocator,
) -> (Event_Page, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "suix_queryEvents")
	param_event_filter(&b, filter)
	if len(cursor.tx_digest) == 0 {
		param_null(&b)
	} else {
		param_event_id(&b, cursor)
	}
	if limit == 0 {
		param_null(&b)
	} else {
		param_uint(&b, limit)
	}
	param_bool(&b, descending_order)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_events(raw, allocator)
}
