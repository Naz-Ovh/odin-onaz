package evm_rpc

import types "onaz:chain/evm/types"
import "onaz:net/jsonrpc"

// Error is the single error type returned by this package. A Transport_Error
// means the request never produced a usable response, an Rpc_Error is a
// JSON-RPC error object returned by the server (message and data are owned
// and released by error_destroy), and a Decode_Error means a malformed or
// unexpected payload was rejected.
Error :: union {
	Transport_Error,
	Rpc_Error,
	Decode_Error,
}

Transport_Error :: jsonrpc.Transport_Error
DEFAULT_MAX_RESPONSE_BYTES :: jsonrpc.DEFAULT_MAX_RESPONSE_BYTES

Decode_Error :: enum {
	None,
	Invalid_Json,
	Invalid_Envelope,
	Missing_Result,
	Missing_Error,
	Invalid_Id,
	Invalid_Quantity,
	Invalid_Hex,
	Invalid_Address,
	Invalid_Hash,
	Overflow,
	Missing_Field,
	Wrong_Type,
	Allocation_Failed,
}

Rpc_Error :: jsonrpc.Rpc_Error
Rpc_Response :: jsonrpc.Rpc_Response
rpc_response_destroy :: jsonrpc.rpc_response_destroy

// error_destroy releases the owned RPC error data, if present.
error_destroy :: proc(e: ^Error, allocator := context.allocator) {
	if e == nil {
		return
	}
	if rerr, ok := e^.(Rpc_Error); ok {
		generic: jsonrpc.Error = rerr
		jsonrpc.error_destroy(&generic, allocator)
	}
	e^ = nil
}

// Block_Tag_Name names the Ethereum block tags accepted by JSON-RPC.
Block_Tag_Name :: enum {
	Latest,
	Pending,
	Safe,
	Finalized,
	Earliest,
}

// Block_Tag is either an explicit block number or one of the named tags.
Block_Tag :: union {
	u64,
	Block_Tag_Name,
}

// Access_List_Entry is one EIP-2930 access-list item in a Call_Request.
// storage_keys is borrowed from the caller for the duration of the call.
Access_List_Entry :: struct {
	address:      types.Address,
	storage_keys: []types.Hash,
}

// Authorization_List_Entry is one EIP-7702 signed authorization in a
// Call_Request. Every field is a value copied from the caller's signed
// authorization; the entry itself is borrowed for the duration of the call.
Authorization_List_Entry :: struct {
	chain_id: types.U256,
	address:  types.Address,
	nonce:    u64,
	y_parity: u8,
	r:        types.U256,
	s:        types.U256,
}

// Call_Request is the transaction-call object used by eth_call and
// eth_estimateGas. Every field is optional and omitted when nil. data,
// access_list and authorization_list are borrowed from the caller.
Call_Request :: struct {
	from:                     Maybe(types.Address),
	to:                       Maybe(types.Address),
	gas:                      Maybe(u64),
	gas_price:                Maybe(types.U256),
	max_fee_per_gas:          Maybe(types.U256),
	max_priority_fee_per_gas: Maybe(types.U256),
	value:                    Maybe(types.U256),
	data:                     Maybe([]u8),
	nonce:                    Maybe(u64),
	chain_id:                 Maybe(u64),
	access_list:              Maybe([]Access_List_Entry),
	authorization_list:       Maybe([]Authorization_List_Entry),
}

// Log_Filter is the eth_getLogs filter object. topics entries may be nil
// (encoded as JSON null) to match any topic in that position. All slices
// are borrowed from the caller.
Log_Filter :: struct {
	from_block: Maybe(Block_Tag),
	to_block:   Maybe(Block_Tag),
	block_hash: Maybe(types.Hash),
	address:    Maybe(types.Address),
	topics:     []Maybe(types.Hash),
}

// Log is one decoded Ethereum log entry. topics and data are owned; release
// with log_destroy or logs_destroy.
Log :: struct {
	address:           types.Address,
	topics:            []types.Hash,
	data:              []u8,
	block_number:      Maybe(u64),
	block_hash:        Maybe(types.Hash),
	transaction_hash:  Maybe(types.Hash),
	transaction_index: Maybe(u64),
	log_index:         Maybe(u64),
	removed:           bool,
}

log_destroy :: proc(l: ^Log, allocator := context.allocator) {
	if l == nil {
		return
	}
	if len(l.topics) > 0 {
		delete(l.topics, allocator)
	}
	if len(l.data) > 0 {
		delete(l.data, allocator)
	}
	l^ = {}
}

// logs_destroy releases each log and the slice returned by get_logs.
logs_destroy :: proc(logs: ^[]Log, allocator := context.allocator) {
	if logs == nil {
		return
	}
	for i in 0 ..< len(logs^) {
		log_destroy(&logs^[i], allocator)
	}
	if len(logs^) > 0 {
		delete(logs^, allocator)
	}
	logs^ = nil
}

// Receipt is the useful subset of an eth_getTransactionReceipt result.
// logs is owned; release with receipt_destroy.
Receipt :: struct {
	transaction_hash:    types.Hash,
	transaction_index:   u64,
	block_hash:          Maybe(types.Hash),
	block_number:        Maybe(u64),
	from:                types.Address,
	to:                  Maybe(types.Address),
	contract_address:    Maybe(types.Address),
	cumulative_gas_used: u64,
	gas_used:            u64,
	effective_gas_price: Maybe(types.U256),
	status:              Maybe(u64),
	tx_type:             Maybe(u64),
	logs:                []Log,
}

receipt_destroy :: proc(r: ^Receipt, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.logs) > 0 {
		for i in 0 ..< len(r.logs) {
			log_destroy(&r.logs[i], allocator)
		}
		delete(r.logs, allocator)
	}
	r^ = {}
}

// Transaction_Info is the useful subset of an eth_getTransactionByHash /
// full-block transaction object. input is owned; release with
// transaction_info_destroy.
Transaction_Info :: struct {
	hash:                     types.Hash,
	from:                     types.Address,
	to:                       Maybe(types.Address),
	nonce:                    u64,
	value:                    types.U256,
	gas:                      u64,
	gas_price:                Maybe(types.U256),
	max_fee_per_gas:          Maybe(types.U256),
	max_priority_fee_per_gas: Maybe(types.U256),
	input:                    []u8,
	block_number:             Maybe(u64),
	block_hash:               Maybe(types.Hash),
	transaction_index:        Maybe(u64),
	tx_type:                  Maybe(u64),
	chain_id:                 Maybe(u64),
}

transaction_info_destroy :: proc(t: ^Transaction_Info, allocator := context.allocator) {
	if t == nil {
		return
	}
	if len(t.input) > 0 {
		delete(t.input, allocator)
	}
	t^ = {}
}

// Block_Header is the useful subset of an eth_getBlockByNumber result.
// transactions is populated when full transaction objects were returned;
// transaction_hashes holds hashes for the non-full form. Both are owned;
// release with block_header_destroy.
Block_Header :: struct {
	number:             Maybe(u64),
	hash:               Maybe(types.Hash),
	parent_hash:        types.Hash,
	timestamp:          u64,
	gas_limit:          u64,
	gas_used:           u64,
	base_fee_per_gas:   Maybe(types.U256),
	miner:              types.Address,
	transactions:       []Transaction_Info,
	transaction_hashes: []types.Hash,
}

block_header_destroy :: proc(b: ^Block_Header, allocator := context.allocator) {
	if b == nil {
		return
	}
	if len(b.transactions) > 0 {
		for i in 0 ..< len(b.transactions) {
			transaction_info_destroy(&b.transactions[i], allocator)
		}
		delete(b.transactions, allocator)
	}
	if len(b.transaction_hashes) > 0 {
		delete(b.transaction_hashes, allocator)
	}
	b^ = {}
}

// Fee_History is the eth_feeHistory result. reward is one inner slice per
// requested percentile (empty when no percentiles were requested). All
// slices are owned; release with fee_history_destroy.
Fee_History :: struct {
	oldest_block:      u64,
	base_fee_per_gas:  []types.U256,
	gas_used_ratio:    []f64,
	reward:            [][]types.U256,
}

fee_history_destroy :: proc(f: ^Fee_History, allocator := context.allocator) {
	if f == nil {
		return
	}
	if len(f.base_fee_per_gas) > 0 {
		delete(f.base_fee_per_gas, allocator)
	}
	if len(f.gas_used_ratio) > 0 {
		delete(f.gas_used_ratio, allocator)
	}
	if len(f.reward) > 0 {
		for i in 0 ..< len(f.reward) {
			if len(f.reward[i]) > 0 {
				delete(f.reward[i], allocator)
			}
		}
		delete(f.reward, allocator)
	}
	f^ = {}
}
