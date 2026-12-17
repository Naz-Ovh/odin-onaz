package sui_rpc

import sui "onaz:chain/sui/core"
import "onaz:net/jsonrpc"

// Network endpoints used by Sui full nodes (the legacy JSON-RPC API).
MAINNET_RPC_URL :: "https://fullnode.mainnet.sui.io:443"
TESTNET_RPC_URL :: "https://fullnode.testnet.sui.io:443"
DEVNET_RPC_URL :: "https://fullnode.devnet.sui.io:443"
LOCALNET_RPC_URL :: "http://127.0.0.1:9000"

DEFAULT_COIN_TYPE :: "0x2::sui::SUI"
DEFAULT_GAS_BUDGET :: u64(50_000_000)
GAS_COIN_PAGE_LIMIT :: u64(50)

// Error is the single error type returned by this package. Transport_Error
// means no usable response was produced; Rpc_Error is a server JSON-RPC
// error object whose message/data are owned and released by error_destroy;
// Decode_Error marks malformed or unexpected payloads; sui.Error carries
// failures from onaz:chain/sui/core; Operation_Error covers local workflow
// failures such as insufficient balance or a failed dry run.
Error :: union {
	Transport_Error,
	Rpc_Error,
	Decode_Error,
	sui.Error,
	Operation_Error,
}

Transport_Error :: jsonrpc.Transport_Error
Rpc_Error :: jsonrpc.Rpc_Error
Rpc_Response :: jsonrpc.Rpc_Response
rpc_response_destroy :: jsonrpc.rpc_response_destroy
DEFAULT_MAX_RESPONSE_BYTES :: jsonrpc.DEFAULT_MAX_RESPONSE_BYTES

Decode_Error :: enum {
	None,
	Invalid_Json,
	Invalid_Envelope,
	Missing_Result,
	Missing_Error,
	Invalid_Id,
	Overflow,
	Missing_Field,
	Wrong_Type,
	Allocation_Failed,
	Invalid_Number,
	Invalid_Base64,
	Invalid_Address,
	Invalid_Digest,
}

Operation_Error :: enum {
	None,
	Insufficient_Balance,
	Dry_Run_Failed,
	Wait_Timeout,
	Overflow,
}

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

Balance :: struct {
	coin_type:                string,
	coin_object_count:        u64,
	total_balance:            u128,
	funds_in_address_balance: Maybe(u128),
}

balance_destroy :: proc(b: ^Balance, allocator := context.allocator) {
	if b == nil {
		return
	}
	if len(b.coin_type) > 0 {
		delete(b.coin_type, allocator)
	}
	b^ = {}
}

balances_destroy :: proc(balances: ^[]Balance, allocator := context.allocator) {
	if balances == nil {
		return
	}
	for i in 0 ..< len(balances^) {
		balance_destroy(&balances^[i], allocator)
	}
	if len(balances^) > 0 {
		delete(balances^, allocator)
	}
	balances^ = nil
}

Coin :: struct {
	coin_type:            string,
	coin_object_id:       sui.Address,
	version:              u64,
	digest:               string,
	balance:              u64,
	previous_transaction: string,
}

coin_destroy :: proc(c: ^Coin, allocator := context.allocator) {
	if c == nil {
		return
	}
	if len(c.coin_type) > 0 {
		delete(c.coin_type, allocator)
	}
	if len(c.digest) > 0 {
		delete(c.digest, allocator)
	}
	if len(c.previous_transaction) > 0 {
		delete(c.previous_transaction, allocator)
	}
	c^ = {}
}

Coin_Page :: struct {
	data:          []Coin,
	next_cursor:   Maybe(string),
	has_next_page: bool,
}

coin_page_destroy :: proc(page: ^Coin_Page, allocator := context.allocator) {
	if page == nil {
		return
	}
	for i in 0 ..< len(page.data) {
		coin_destroy(&page.data[i], allocator)
	}
	if len(page.data) > 0 {
		delete(page.data, allocator)
	}
	if cursor, ok := page.next_cursor.?; ok {
		if len(cursor) > 0 {
			delete(cursor, allocator)
		}
	}
	page^ = {}
}

Owner_Address :: struct {
	address: sui.Address,
}
Owner_Object :: struct {
	object: sui.Address,
}
Owner_Shared :: struct {
	initial_shared_version: u64,
}
Owner_Immutable :: struct {}
Owner_Consensus_Address :: struct {
	owner:         sui.Address,
	start_version: u64,
}

Owner :: union {
	Owner_Address,
	Owner_Object,
	Owner_Shared,
	Owner_Immutable,
	Owner_Consensus_Address,
}

Object_Data_Options :: struct {
	show_bcs:                  Maybe(bool),
	show_content:              Maybe(bool),
	show_display:              Maybe(bool),
	show_owner:                Maybe(bool),
	show_previous_transaction: Maybe(bool),
	show_storage_rebate:       Maybe(bool),
	show_type:                 Maybe(bool),
}

Object_Data :: struct {
	object_id:            sui.Address,
	version:              u64,
	digest:               string,
	type_name:            Maybe(string),
	owner:                Maybe(Owner),
	previous_transaction: Maybe(string),
	storage_rebate:       Maybe(u64),
	content_json:         Maybe(string),
}

object_data_destroy :: proc(d: ^Object_Data, allocator := context.allocator) {
	if d == nil {
		return
	}
	if len(d.digest) > 0 {
		delete(d.digest, allocator)
	}
	if v, ok := d.type_name.?; ok && len(v) > 0 {
		delete(v, allocator)
	}
	if v, ok := d.previous_transaction.?; ok && len(v) > 0 {
		delete(v, allocator)
	}
	if v, ok := d.content_json.?; ok && len(v) > 0 {
		delete(v, allocator)
	}
	d^ = {}
}

Object_Response_Error_Code :: enum {
	Unknown,
	Not_Exists,
	Dynamic_Field_Not_Found,
	Deleted,
	Display_Error,
}

Object_Response_Error :: struct {
	code:             Object_Response_Error_Code,
	message:          string,
	object_id:        Maybe(sui.Address),
	parent_object_id: Maybe(sui.Address),
	version:          Maybe(u64),
	digest:           Maybe(string),
}

object_response_error_destroy :: proc(e: ^Object_Response_Error, allocator := context.allocator) {
	if e == nil {
		return
	}
	if len(e.message) > 0 {
		delete(e.message, allocator)
	}
	if v, ok := e.digest.?; ok && len(v) > 0 {
		delete(v, allocator)
	}
	e^ = {}
}

Object_Response :: struct {
	data:  Maybe(Object_Data),
	error: Maybe(Object_Response_Error),
}

object_response_destroy :: proc(r: ^Object_Response, allocator := context.allocator) {
	if r == nil {
		return
	}
	if d, ok := r.data.?; ok {
		object_data_destroy(&d, allocator)
	}
	if e, ok := r.error.?; ok {
		object_response_error_destroy(&e, allocator)
	}
	r^ = {}
}

object_responses_destroy :: proc(list: ^[]Object_Response, allocator := context.allocator) {
	if list == nil {
		return
	}
	for i in 0 ..< len(list^) {
		object_response_destroy(&list^[i], allocator)
	}
	if len(list^) > 0 {
		delete(list^, allocator)
	}
	list^ = nil
}

Execution_Status :: struct {
	success: bool,
	error:   string,
}

execution_status_destroy :: proc(s: ^Execution_Status, allocator := context.allocator) {
	if s == nil {
		return
	}
	if len(s.error) > 0 {
		delete(s.error, allocator)
	}
	s^ = {}
}

Gas_Used :: struct {
	computation_cost:            u64,
	storage_cost:                u64,
	storage_rebate:              u64,
	non_refundable_storage_fee: u64,
}

Balance_Change :: struct {
	owner:     Owner,
	coin_type: string,
	amount:    i128,
}

balance_change_destroy :: proc(b: ^Balance_Change, allocator := context.allocator) {
	if b == nil {
		return
	}
	if len(b.coin_type) > 0 {
		delete(b.coin_type, allocator)
	}
	b^ = {}
}

balance_changes_destroy :: proc(list: ^[]Balance_Change, allocator := context.allocator) {
	if list == nil {
		return
	}
	for i in 0 ..< len(list^) {
		balance_change_destroy(&list^[i], allocator)
	}
	if len(list^) > 0 {
		delete(list^, allocator)
	}
	list^ = nil
}

Transaction_Effects :: struct {
	status:             Execution_Status,
	gas_used:           Gas_Used,
	transaction_digest: string,
	executed_epoch:     u64,
}

transaction_effects_destroy :: proc(e: ^Transaction_Effects, allocator := context.allocator) {
	if e == nil {
		return
	}
	execution_status_destroy(&e.status, allocator)
	if len(e.transaction_digest) > 0 {
		delete(e.transaction_digest, allocator)
	}
	e^ = {}
}

Transaction_Options :: struct {
	show_balance_changes: Maybe(bool),
	show_effects:         Maybe(bool),
	show_events:          Maybe(bool),
	show_input:           Maybe(bool),
	show_object_changes:  Maybe(bool),
	show_raw_effects:     Maybe(bool),
	show_raw_input:       Maybe(bool),
}

Request_Type :: enum {
	Wait_For_Effects_Cert,
	Wait_For_Local_Execution,
}

Event_Id :: struct {
	tx_digest: string,
	event_seq: u64,
}

event_id_destroy :: proc(id: ^Event_Id, allocator := context.allocator) {
	if id == nil {
		return
	}
	if len(id.tx_digest) > 0 {
		delete(id.tx_digest, allocator)
	}
	id^ = {}
}

Event_Filter_All :: struct {}
Event_Filter_Sender :: struct {
	sender: sui.Address,
}
Event_Filter_Transaction :: struct {
	digest: string,
}
Event_Filter_Move_Module :: struct {
	package_id: sui.Address,
	module:     string,
}
Event_Filter_Move_Event_Type :: struct {
	event_type: string,
}
Event_Filter_Move_Event_Module :: struct {
	package_id: sui.Address,
	module:     string,
}

Event_Filter :: union {
	Event_Filter_All,
	Event_Filter_Sender,
	Event_Filter_Transaction,
	Event_Filter_Move_Module,
	Event_Filter_Move_Event_Type,
	Event_Filter_Move_Event_Module,
}

Event :: struct {
	id:                 Event_Id,
	package_id:         sui.Address,
	transaction_module: string,
	sender:             sui.Address,
	type:               string,
	parsed_json:        string,
	bcs:                []u8,
	timestamp_ms:       Maybe(u64),
}

event_destroy :: proc(e: ^Event, allocator := context.allocator) {
	if e == nil {
		return
	}
	event_id_destroy(&e.id, allocator)
	if len(e.transaction_module) > 0 {
		delete(e.transaction_module, allocator)
	}
	if len(e.type) > 0 {
		delete(e.type, allocator)
	}
	if len(e.parsed_json) > 0 {
		delete(e.parsed_json, allocator)
	}
	if len(e.bcs) > 0 {
		delete(e.bcs, allocator)
	}
	e^ = {}
}

Event_Page :: struct {
	data:          []Event,
	next_cursor:   Maybe(Event_Id),
	has_next_page: bool,
}

event_page_destroy :: proc(page: ^Event_Page, allocator := context.allocator) {
	if page == nil {
		return
	}
	for i in 0 ..< len(page.data) {
		event_destroy(&page.data[i], allocator)
	}
	if len(page.data) > 0 {
		delete(page.data, allocator)
	}
	if cursor, ok := page.next_cursor.?; ok {
		event_id_destroy(&cursor, allocator)
	}
	page^ = {}
}

Dry_Run_Result :: struct {
	digest:          string,
	effects:         Transaction_Effects,
	balance_changes: []Balance_Change,
	events:          []Event,
}

dry_run_result_destroy :: proc(r: ^Dry_Run_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.digest) > 0 {
		delete(r.digest, allocator)
	}
	transaction_effects_destroy(&r.effects, allocator)
	balance_changes_destroy(&r.balance_changes, allocator)
	for i in 0 ..< len(r.events) {
		event_destroy(&r.events[i], allocator)
	}
	if len(r.events) > 0 {
		delete(r.events, allocator)
	}
	r^ = {}
}

Transaction_Block_Result :: struct {
	digest:          string,
	effects:         Maybe(Transaction_Effects),
	balance_changes: []Balance_Change,
	events:          []Event,
}

transaction_block_result_destroy :: proc(r: ^Transaction_Block_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.digest) > 0 {
		delete(r.digest, allocator)
	}
	if e, ok := r.effects.?; ok {
		transaction_effects_destroy(&e, allocator)
	}
	balance_changes_destroy(&r.balance_changes, allocator)
	for i in 0 ..< len(r.events) {
		event_destroy(&r.events[i], allocator)
	}
	if len(r.events) > 0 {
		delete(r.events, allocator)
	}
	r^ = {}
}
