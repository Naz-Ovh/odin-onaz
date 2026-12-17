package sol_rpc

import "core:time"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

// Cluster URL constants for Solana's public endpoints. Any custom URL can be
// passed to http_transport_init or ws_transport_init directly.
MAINNET_BETA_URL :: "https://api.mainnet-beta.solana.com"
DEVNET_URL :: "https://api.devnet.solana.com"
TESTNET_URL :: "https://api.testnet.solana.com"

// Commitment selects the bank confirmation level for RPC calls and
// subscriptions.
Commitment :: enum {
	Processed,
	Confirmed,
	Finalized,
}

DEFAULT_COMMITMENT :: Commitment.Finalized

// Error is the single error type returned by this package. Transport_Error
// means no usable response was produced, Rpc_Error is a JSON-RPC error object
// returned by the server (message and data are owned; release with
// error_destroy), Decode_Error rejects malformed or unexpected payloads, and
// Confirm_Error reports a confirmation timeout or failed transaction.
Error :: union {
	Transport_Error,
	Rpc_Error,
	Decode_Error,
	Confirm_Error,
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
	Invalid_Base58,
	Invalid_Base64,
	Invalid_Pubkey,
	Invalid_Signature,
	Invalid_Hash,
	Invalid_Encoding,
	Invalid_Commitment,
	Invalid_Filter,
	Invalid_Message,
	Invalid_Transaction,
	Overflow,
	Missing_Field,
	Wrong_Type,
	Allocation_Failed,
}

Confirm_Error :: enum {
	None,
	Timeout,
	Transaction_Failed,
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

// Context is the bank context wrapper carried by many Solana RPC results.
// The slot field is the bank slot; other optional API metadata is ignored.
Context :: struct {
	slot: u64,
}

Account_Info :: struct {
	data:        []u8,
	executable:  bool,
	lamports:    u64,
	owner:       core.Pubkey,
	rent_epoch:  u64,
	space:       Maybe(u64),
}

// account_info_destroy releases the account data bytes and zeroes a.
account_info_destroy :: proc(a: ^Account_Info, allocator := context.allocator) {
	if a == nil {
		return
	}
	if len(a.data) > 0 {
		delete(a.data, allocator)
	}
	a^ = {}
}

Account_Info_Result :: struct {
	ctx: Context,
	value:   Maybe(Account_Info),
}

account_info_result_destroy :: proc(r: ^Account_Info_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if info, ok := r.value.?; ok {
		account_info_destroy(&info, allocator)
	}
	r^ = {}
}

Multiple_Accounts_Result :: struct {
	ctx: Context,
	value:   []Maybe(Account_Info),
}

multiple_accounts_result_destroy :: proc(r: ^Multiple_Accounts_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.value) {
		if info, ok := r.value[i].?; ok {
			account_info_destroy(&info, allocator)
		}
	}
	if len(r.value) > 0 {
		delete(r.value, allocator)
	}
	r^ = {}
}

Balance_Result :: struct {
	ctx: Context,
	value:   u64,
}

Latest_Blockhash :: struct {
	blockhash:              core.Hash,
	last_valid_block_height: u64,
}

Latest_Blockhash_Result :: struct {
	ctx: Context,
	value:   Latest_Blockhash,
}

Fee_For_Message_Result :: struct {
	ctx: Context,
	value:   Maybe(u64),
}

Signature_Status :: struct {
	slot:                u64,
	confirmations:       Maybe(u64),
	err:                 Maybe(string),
	confirmation_status: Maybe(Commitment),
}

// signature_status_destroy releases the raw error JSON (if present).
signature_status_destroy :: proc(s: ^Signature_Status, allocator := context.allocator) {
	if s == nil {
		return
	}
	if raw, ok := s.err.?; ok && len(raw) > 0 {
		delete(raw, allocator)
	}
	s^ = {}
}

Signature_Statuses_Result :: struct {
	ctx: Context,
	value:   []Maybe(Signature_Status),
}

signature_statuses_result_destroy :: proc(r: ^Signature_Statuses_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.value) {
		if status, ok := r.value[i].?; ok {
			signature_status_destroy(&status, allocator)
		}
	}
	if len(r.value) > 0 {
		delete(r.value, allocator)
	}
	r^ = {}
}

Transaction_Encoding :: enum {
	Json,
	Base64,
}

Transaction_Meta :: struct {
	err:                    Maybe(string),
	fee:                    u64,
	pre_balances:           []u64,
	post_balances:          []u64,
	log_messages:           []string,
	compute_units_consumed: Maybe(u64),
}

transaction_meta_destroy :: proc(m: ^Transaction_Meta, allocator := context.allocator) {
	if m == nil {
		return
	}
	if raw, ok := m.err.?; ok && len(raw) > 0 {
		delete(raw, allocator)
	}
	if len(m.pre_balances) > 0 {
		delete(m.pre_balances, allocator)
	}
	if len(m.post_balances) > 0 {
		delete(m.post_balances, allocator)
	}
	for i in 0 ..< len(m.log_messages) {
		if len(m.log_messages[i]) > 0 {
			delete(m.log_messages[i], allocator)
		}
	}
	if len(m.log_messages) > 0 {
		delete(m.log_messages, allocator)
	}
	m^ = {}
}

// Transaction_Info is the useful subset of getTransaction. For encoding
// Json, signatures and the decoded message are populated; for encoding
// Base64, transaction_bytes holds the decoded wire transaction.
Transaction_Info :: struct {
	slot:              u64,
	block_time:        Maybe(i64),
	version:           Maybe(string),
	meta:              Maybe(Transaction_Meta),
	signatures:        []core.Signature,
	transaction_bytes: []u8,
	message:           Maybe(core.Versioned_Message),
	encoding:          Transaction_Encoding,
}

transaction_info_destroy :: proc(t: ^Transaction_Info, allocator := context.allocator) {
	if t == nil {
		return
	}
	if version, ok := t.version.?; ok && len(version) > 0 {
		delete(version, allocator)
	}
	if meta, ok := t.meta.?; ok {
		transaction_meta_destroy(&meta, allocator)
	}
	if len(t.signatures) > 0 {
		delete(t.signatures, allocator)
	}
	if len(t.transaction_bytes) > 0 {
		delete(t.transaction_bytes, allocator)
	}
	if msg, ok := t.message.?; ok {
		core.versioned_message_destroy(&msg, allocator)
	}
	t^ = {}
}

Prioritization_Fee :: struct {
	slot:               u64,
	prioritization_fee: u64,
}

prioritization_fees_destroy :: proc(fees: ^[]Prioritization_Fee, allocator := context.allocator) {
	if fees == nil {
		return
	}
	if len(fees^) > 0 {
		delete(fees^, allocator)
	}
	fees^ = nil
}

Token_Amount :: struct {
	amount:           u64,
	decimals:         u8,
	ui_amount:        Maybe(f64),
	ui_amount_string: string,
}

token_amount_destroy :: proc(a: ^Token_Amount, allocator := context.allocator) {
	if a == nil {
		return
	}
	if len(a.ui_amount_string) > 0 {
		delete(a.ui_amount_string, allocator)
	}
	a^ = {}
}

Token_Account_Filter :: struct {
	mint:       Maybe(core.Pubkey),
	program_id: Maybe(core.Pubkey),
}

Token_Account :: struct {
	pubkey:       core.Pubkey,
	lamports:     u64,
	owner:        core.Pubkey,
	executable:   bool,
	rent_epoch:   u64,
	mint:         core.Pubkey,
	token_owner:  core.Pubkey,
	state:        string,
	is_native:    bool,
	token_amount: Token_Amount,
}

token_account_destroy :: proc(a: ^Token_Account, allocator := context.allocator) {
	if a == nil {
		return
	}
	if len(a.state) > 0 {
		delete(a.state, allocator)
	}
	token_amount_destroy(&a.token_amount, allocator)
	a^ = {}
}

Token_Accounts_Result :: struct {
	ctx: Context,
	value:   []Token_Account,
}

token_accounts_result_destroy :: proc(r: ^Token_Accounts_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.value) {
		token_account_destroy(&r.value[i], allocator)
	}
	if len(r.value) > 0 {
		delete(r.value, allocator)
	}
	r^ = {}
}

Token_Account_Balance_Result :: struct {
	ctx: Context,
	value:   Token_Amount,
}

token_account_balance_result_destroy :: proc(r: ^Token_Account_Balance_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	token_amount_destroy(&r.value, allocator)
	r^ = {}
}

Send_Transaction_Options :: struct {
	skip_preflight:       Maybe(bool),
	preflight_commitment: Maybe(Commitment),
	max_retries:          Maybe(u64),
}

Simulate_Transaction_Options :: struct {
	sig_verify:                Maybe(bool),
	replace_recent_blockhash:  Maybe(bool),
}

Simulate_Value :: struct {
	err:            Maybe(string),
	logs:           []string,
	units_consumed: Maybe(u64),
}

simulate_value_destroy :: proc(v: ^Simulate_Value, allocator := context.allocator) {
	if v == nil {
		return
	}
	if raw, ok := v.err.?; ok && len(raw) > 0 {
		delete(raw, allocator)
	}
	for i in 0 ..< len(v.logs) {
		if len(v.logs[i]) > 0 {
			delete(v.logs[i], allocator)
		}
	}
	if len(v.logs) > 0 {
		delete(v.logs, allocator)
	}
	v^ = {}
}

Simulate_Transaction_Result :: struct {
	ctx: Context,
	value:   Simulate_Value,
}

simulate_transaction_result_destroy :: proc(r: ^Simulate_Transaction_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	simulate_value_destroy(&r.value, allocator)
	r^ = {}
}

Subscription_Kind :: enum {
	Account,
	Signature,
	Logs,
	Slot,
}

// Subscription is an active WebSocket subscription handle. id is the
// canonical JSON subscription id produced by jsonrpc.subscribe and is owned;
// release it with subscription_destroy.
Subscription :: struct {
	id:     string,
	kind:   Subscription_Kind,
	active: bool,
}

subscription_destroy :: proc(s: ^Subscription, allocator := context.allocator) {
	if s == nil {
		return
	}
	if len(s.id) > 0 {
		delete(s.id, allocator)
	}
	s^ = {}
}

Logs_Filter_Kind :: enum {
	All,
	Mentions,
}

Logs_Filter :: struct {
	kind:     Logs_Filter_Kind,
	mentions: []core.Pubkey,
}

Account_Update :: struct {
	ctx: Context,
	value:   Account_Info,
}

account_update_destroy :: proc(u: ^Account_Update, allocator := context.allocator) {
	if u == nil {
		return
	}
	account_info_destroy(&u.value, allocator)
	u^ = {}
}

Signature_Update :: struct {
	ctx:             Context,
	err:                 Maybe(string),
	confirmation_status: Maybe(Commitment),
}

signature_update_destroy :: proc(u: ^Signature_Update, allocator := context.allocator) {
	if u == nil {
		return
	}
	if raw, ok := u.err.?; ok && len(raw) > 0 {
		delete(raw, allocator)
	}
	u^ = {}
}

Logs_Update :: struct {
	ctx:   Context,
	signature: Maybe(core.Signature),
	err:       Maybe(string),
	logs:      []string,
}

logs_update_destroy :: proc(u: ^Logs_Update, allocator := context.allocator) {
	if u == nil {
		return
	}
	if raw, ok := u.err.?; ok && len(raw) > 0 {
		delete(raw, allocator)
	}
	for i in 0 ..< len(u.logs) {
		if len(u.logs[i]) > 0 {
			delete(u.logs[i], allocator)
		}
	}
	if len(u.logs) > 0 {
		delete(u.logs, allocator)
	}
	u^ = {}
}

Slot_Update :: struct {
	ctx: Context,
	slot:    u64,
}

// Confirm_Timeout_DEFAULT is the default confirmation deadline.
CONFIRM_TIMEOUT_DEFAULT :: 60 * time.Second
// CONFIRM_POLL_DEFAULT is the default interval between status polls.
CONFIRM_POLL_DEFAULT :: 500 * time.Millisecond
