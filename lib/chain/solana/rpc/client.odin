package sol_rpc

import "core:strings"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

// Client wraps a net/jsonrpc Client for Solana RPC. Use client_init and
// client_destroy; the high-level calls below build the method parameters,
// send one request and decode the typed result. The zero value is not
// initialized.
Client :: struct {
	inner: jsonrpc.Client,
}

// client_init wraps transport in a Client, taking ownership of any transport
// resources. Release with client_destroy.
client_init :: proc(transport: Transport, allocator := context.allocator) -> Client {
	return Client{inner = jsonrpc.client_init(transport, allocator)}
}

// client_destroy releases the transport and zeroes c.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	jsonrpc.client_destroy(&c.inner)
	c^ = {}
}

// client_next_id returns the next request id and advances the counter.
client_next_id :: proc(c: ^Client) -> u64 {
	if c == nil {
		return 0
	}
	return jsonrpc.client_next_id(&c.inner)
}

// client_call_raw sends one JSON-RPC call with a raw JSON params array and
// returns the owned raw JSON result text. It is the low-level bridge for
// callers composing their own request bytes with the param writers.
@(require_results)
client_call_raw :: proc(
	c: ^Client,
	method, params_json_raw: string,
	allocator := context.allocator,
) -> (string, Error) {
	if c == nil {
		return "", Transport_Error.Not_Configured
	}
	raw, err := jsonrpc.call(&c.inner, method, params_json_raw, allocator)
	return raw, generic_error(err)
}

// client_batch_send sends a prebuilt JSON-RPC batch and returns validated
// response envelopes. Release with batch_responses_destroy.
@(require_results)
client_batch_send :: proc(
	c: ^Client,
	request_bytes: []u8,
	allocator := context.allocator,
) -> ([]Rpc_Response, Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	responses, err := jsonrpc.call_batch(&c.inner, request_bytes, allocator)
	return responses, generic_error(err)
}

// get_balance returns an account's lamport balance along with its context.
@(require_results)
get_balance :: proc(
	c: ^Client,
	pubkey: core.Pubkey,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Balance_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, pubkey)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getBalance", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_balance(raw, allocator)
}

// get_account_info returns an account's lamports, owner and base64-decoded
// data, or an unset Maybe value when the account does not exist.
@(require_results)
get_account_info :: proc(
	c: ^Client,
	pubkey: core.Pubkey,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Account_Info_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, pubkey)
	param_account_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getAccountInfo", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_account_info(raw, allocator)
}

// get_multiple_accounts returns account infos in the same order as pubkeys,
// with nil entries for missing accounts.
@(require_results)
get_multiple_accounts :: proc(
	c: ^Client,
	pubkeys: []core.Pubkey,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Multiple_Accounts_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkeys(&b, pubkeys)
	param_account_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getMultipleAccounts", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_multiple_accounts(raw, allocator)
}

// get_latest_blockhash returns a recent blockhash and its last valid block
// height.
@(require_results)
get_latest_blockhash :: proc(
	c: ^Client,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Latest_Blockhash_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getLatestBlockhash", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_latest_blockhash(raw, allocator)
}

// get_fee_for_message_bytes returns the fee for a serialized message.
@(require_results)
get_fee_for_message_bytes :: proc(
	c: ^Client,
	message_bytes: []u8,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Fee_For_Message_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_base64_bytes(&b, message_bytes)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getFeeForMessage", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_fee_for_message(raw, allocator)
}

// get_fee_for_message returns the fee for a compiled message.
@(require_results)
get_fee_for_message_versioned :: proc(
	c: ^Client,
	message: core.Versioned_Message,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Fee_For_Message_Result, Error) {
	message_bytes, serr := core.message_serialize_versioned(message, allocator)
	if serr != .None {
		return {}, Decode_Error.Invalid_Message
	}
	defer delete(message_bytes, allocator)
	return get_fee_for_message_bytes(c, message_bytes, commitment, allocator)
}

// get_fee_for_message accepts either a core.Versioned_Message or serialized
// message bytes.
get_fee_for_message :: proc{get_fee_for_message_versioned, get_fee_for_message_bytes}

// get_minimum_balance_for_rent_exemption returns the lamports needed to keep
// data_len bytes rent-exempt.
@(require_results)
get_minimum_balance_for_rent_exemption :: proc(
	c: ^Client,
	data_len: u64,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (u64, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_rent_exemption_length(&b, data_len)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(
		c,
		"getMinimumBalanceForRentExemption",
		strings.to_string(b),
		allocator,
	)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_minimum_balance(raw, allocator)
}

// get_signature_statuses returns statuses for signatures in the same order.
// Missing or unknown signatures decode as nil entries.
@(require_results)
get_signature_statuses :: proc(
	c: ^Client,
	signatures: []core.Signature,
	search_transaction_history := false,
	allocator := context.allocator,
) -> (Signature_Statuses_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_signatures(&b, signatures)
	param_signature_statuses_config(&b, search_transaction_history)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getSignatureStatuses", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_signature_statuses(raw, allocator)
}

// get_transaction returns a confirmed transaction in json or base64 encoding,
// or nil when the signature is unknown.
@(require_results)
get_transaction :: proc(
	c: ^Client,
	signature: core.Signature,
	encoding := Transaction_Encoding.Json,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Maybe(Transaction_Info), Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_signature(&b, signature)
	param_get_transaction_config(&b, encoding, commitment, u64(0))
	param_array_end(&b)
	raw, err := client_call_raw(c, "getTransaction", strings.to_string(b), allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_transaction(raw, encoding, allocator)
}

// get_slot returns the current bank slot.
@(require_results)
get_slot :: proc(
	c: ^Client,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (u64, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getSlot", strings.to_string(b), allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_slot(raw, allocator)
}

// get_block_height returns the current block height.
@(require_results)
get_block_height :: proc(
	c: ^Client,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (u64, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "getBlockHeight", strings.to_string(b), allocator)
	if err != nil {
		return 0, err
	}
	defer delete(raw, allocator)
	return decode_result_block_height(raw, allocator)
}

// get_recent_prioritization_fees returns recent prioritization fees, optionally
// restricted to transactions locking the supplied writable accounts.
@(require_results)
get_recent_prioritization_fees :: proc(
	c: ^Client,
	accounts: []core.Pubkey = nil,
	allocator := context.allocator,
) -> ([]Prioritization_Fee, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	if len(accounts) > 0 {
		param_pubkeys(&b, accounts)
	}
	param_array_end(&b)
	raw, err := client_call_raw(
		c,
		"getRecentPrioritizationFees",
		strings.to_string(b),
		allocator,
	)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return decode_result_recent_prioritization_fees(raw, allocator)
}

// get_token_accounts_by_owner returns jsonParsed SPL token accounts filtered
// by exactly one of filter.mint or filter.program_id.
@(require_results)
get_token_accounts_by_owner :: proc(
	c: ^Client,
	owner: core.Pubkey,
	filter: Token_Account_Filter,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Token_Accounts_Result, Error) {
	_, has_mint := filter.mint.?
	_, has_program := filter.program_id.?
	if has_mint == has_program {
		return {}, Decode_Error.Invalid_Filter
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, owner)
	param_token_account_filter(&b, filter)
	param_token_accounts_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(
		c,
		"getTokenAccountsByOwner",
		strings.to_string(b),
		allocator,
	)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_token_accounts_by_owner(raw, allocator)
}

// get_token_account_balance returns an SPL token account's balance.
@(require_results)
get_token_account_balance :: proc(
	c: ^Client,
	token_account: core.Pubkey,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Token_Account_Balance_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, token_account)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(
		c,
		"getTokenAccountBalance",
		strings.to_string(b),
		allocator,
	)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_token_account_balance(raw, allocator)
}

// request_airdrop requests lamports from a devnet/testnet faucet and returns
// the faucet signature.
@(require_results)
request_airdrop :: proc(
	c: ^Client,
	pubkey: core.Pubkey,
	lamports: u64,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (core.Signature, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, pubkey)
	param_uint(&b, lamports)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	raw, err := client_call_raw(c, "requestAirdrop", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_signature(raw, allocator)
}

// simulate_transaction_bytes simulates signed or unsigned wire transaction
// bytes through the node and returns logs, err and unitsConsumed.
@(require_results)
simulate_transaction_bytes :: proc(
	c: ^Client,
	wire_tx: []u8,
	commitment := DEFAULT_COMMITMENT,
	options := Simulate_Transaction_Options{},
	allocator := context.allocator,
) -> (Simulate_Transaction_Result, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_base64_bytes(&b, wire_tx)
	param_simulate_transaction_config(&b, commitment, options)
	param_array_end(&b)
	raw, err := client_call_raw(c, "simulateTransaction", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_simulate_transaction(raw, allocator)
}

// simulate_transaction_tx serializes and simulates a core Transaction.
@(require_results)
simulate_transaction_tx :: proc(
	c: ^Client,
	tx: core.Transaction,
	commitment := DEFAULT_COMMITMENT,
	options := Simulate_Transaction_Options{},
	allocator := context.allocator,
) -> (Simulate_Transaction_Result, Error) {
	wire_tx, serr := core.transaction_serialize(tx, allocator)
	if serr != .None {
		return {}, Decode_Error.Invalid_Transaction
	}
	defer delete(wire_tx, allocator)
	return simulate_transaction_bytes(c, wire_tx, commitment, options, allocator)
}

// simulate_transaction accepts either a core.Transaction or wire bytes.
simulate_transaction :: proc{simulate_transaction_tx, simulate_transaction_bytes}

// send_transaction_bytes submits base64-encoded wire transaction bytes and
// returns the node's transaction signature.
@(require_results)
send_transaction_bytes :: proc(
	c: ^Client,
	wire_tx: []u8,
	options := Send_Transaction_Options{},
	allocator := context.allocator,
) -> (core.Signature, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_base64_bytes(&b, wire_tx)
	param_send_transaction_config(&b, options)
	param_array_end(&b)
	raw, err := client_call_raw(c, "sendTransaction", strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_result_signature(raw, allocator)
}

// send_transaction_tx serializes a core Transaction and submits it.
@(require_results)
send_transaction_tx :: proc(
	c: ^Client,
	tx: core.Transaction,
	options := Send_Transaction_Options{},
	allocator := context.allocator,
) -> (core.Signature, Error) {
	wire_tx, serr := core.transaction_serialize(tx, allocator)
	if serr != .None {
		return {}, Decode_Error.Invalid_Transaction
	}
	defer delete(wire_tx, allocator)
	return send_transaction_bytes(c, wire_tx, options, allocator)
}

// send_transaction accepts either a core.Transaction or wire bytes.
send_transaction :: proc{send_transaction_tx, send_transaction_bytes}
