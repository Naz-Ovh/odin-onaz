package mirror

import core "onaz:chain/hedera/core"

// Public_Key_Info is the mirror `key` object ({_type, key}) of an
// account. type_name and key_hex are owned. public_key holds the
// parsed core public key when the hex decodes as a raw Ed25519
// (32-byte) or ECDSA secp256k1 (33-byte compressed) key, or as DER
// (ProtobufEncoded); it is nil for unrecognised shapes, whose hex is
// still preserved in key_hex.
Public_Key_Info :: struct {
	type_name:  string,
	key_hex:    string,
	public_key: Maybe(core.Public_Key),
}

public_key_info_destroy :: proc(k: ^Public_Key_Info, allocator := context.allocator) {
	if k == nil {
		return
	}
	if len(k.type_name) > 0 {
		delete(k.type_name, allocator)
	}
	if len(k.key_hex) > 0 {
		delete(k.key_hex, allocator)
	}
	k^ = {}
}

// Token_Balance is one token balance: in an account balance's
// `tokens` list only token_id/balance are set; the
// accounts/{id}/tokens entries also fill decimals and the
// freeze/kyc status strings (owned, "" when absent).
Token_Balance :: struct {
	token_id:               core.Account_Id,
	balance:                i64,
	decimals:               Maybe(i64),
	freeze_status:          string,
	kyc_status:             string,
	automatic_association:  Maybe(bool),
	created_timestamp:      Maybe(core.Timestamp),
}

token_balance_destroy :: proc(t: ^Token_Balance, allocator := context.allocator) {
	if t == nil {
		return
	}
	if len(t.freeze_status) > 0 {
		delete(t.freeze_status, allocator)
	}
	if len(t.kyc_status) > 0 {
		delete(t.kyc_status, allocator)
	}
	t.freeze_status = ""
	t.kyc_status = ""
}

// token_balances_destroy releases each entry and the slice itself.
token_balances_destroy :: proc(tokens: ^[]Token_Balance, allocator := context.allocator) {
	if tokens == nil {
		return
	}
	for i in 0 ..< len(tokens^) {
		token_balance_destroy(&tokens^[i], allocator)
	}
	if len(tokens^) > 0 {
		delete(tokens^, allocator)
	}
	tokens^ = nil
}

// Account_Info is the useful subset of GET /accounts/{id}
// (AccountInfo in the OpenAPI spec). Owned strings point at the
// allocator passed to the decoder; release with account_info_destroy.
// alias is "" when the mirror returns null or omits it.
Account_Info :: struct {
	account:                      core.Account_Id,
	alias:                        string,
	evm_address:                  Maybe([20]u8),
	balance:                      i64,
	has_balance:                  bool,
	balance_timestamp:            Maybe(core.Timestamp),
	tokens:                       []Token_Balance,
	key:                          Maybe(Public_Key_Info),
	memo:                         string,
	auto_renew_period:            Maybe(i64),
	created_timestamp:            Maybe(core.Timestamp),
	expiry_timestamp:             Maybe(core.Timestamp),
	ethereum_nonce:               Maybe(i64),
	deleted:                      bool,
	decline_reward:               bool,
	receiver_sig_required:        bool,
}

account_info_destroy :: proc(a: ^Account_Info, allocator := context.allocator) {
	if a == nil {
		return
	}
	if len(a.alias) > 0 {
		delete(a.alias, allocator)
	}
	if key, has_key := a.key.?; has_key {
		key_copy := key
		public_key_info_destroy(&key_copy, allocator)
		a.key = nil
	}
	if len(a.memo) > 0 {
		delete(a.memo, allocator)
	}
	tokens := a.tokens
	token_balances_destroy(&tokens, allocator)
	a^ = {}
}

// Balance is one entry of GET /balances (AccountBalance plus the
// response-level timestamp). tokens are owned.
Balance :: struct {
	account:   core.Account_Id,
	balance:   i64,
	tokens:    []Token_Balance,
	timestamp: Maybe(core.Timestamp),
}

balance_destroy :: proc(b: ^Balance, allocator := context.allocator) {
	if b == nil {
		return
	}
	tokens := b.tokens
	token_balances_destroy(&tokens, allocator)
	b^ = {}
}

// Transfer_Entry is one `{account, amount, is_approval}` entry of a
// transaction's transfers (tinybar amounts, signed).
Transfer_Entry :: struct {
	account:     core.Account_Id,
	amount:      i64,
	is_approval: bool,
}

// Token_Transfer is one entry of a transaction's token_transfers.
Token_Transfer :: struct {
	token_id:    core.Account_Id,
	account:     core.Account_Id,
	amount:      i64,
	is_approval: bool,
}

// Nft_Transfer is one entry of a transaction's nft_transfers.
Nft_Transfer :: struct {
	token_id:       core.Account_Id,
	sender_account: core.Account_Id,
	receiver_account: core.Account_Id,
	serial_number:  i64,
	is_approval:    bool,
}

// Transaction is the useful subset of a mirror transaction object
// (Transaction in the OpenAPI spec). transaction_hash is the
// base64 string the mirror returns (kept verbatim), memo_base64 the
// base64 memo. Owned strings and slices are released with
// transaction_destroy.
Transaction :: struct {
	transaction_id:          core.Transaction_Id,
	consensus_timestamp:     core.Timestamp,
	valid_start_timestamp:   Maybe(core.Timestamp),
	type_name:               string,
	result:                  string,
	charged_tx_fee:          i64,
	max_fee:                 i64,
	node:                    Maybe(core.Account_Id),
	entity_id:               Maybe(core.Account_Id),
	nonce:                   i64,
	scheduled:               bool,
	transaction_hash:        string,
	memo_base64:             string,
	transfers:               []Transfer_Entry,
	token_transfers:         []Token_Transfer,
	nft_transfers:           []Nft_Transfer,
}

transaction_destroy :: proc(t: ^Transaction, allocator := context.allocator) {
	if t == nil {
		return
	}
	if len(t.type_name) > 0 {
		delete(t.type_name, allocator)
	}
	if len(t.result) > 0 {
		delete(t.result, allocator)
	}
	if len(t.transaction_hash) > 0 {
		delete(t.transaction_hash, allocator)
	}
	if len(t.memo_base64) > 0 {
		delete(t.memo_base64, allocator)
	}
	if len(t.transfers) > 0 {
		delete(t.transfers, allocator)
	}
	if len(t.token_transfers) > 0 {
		delete(t.token_transfers, allocator)
	}
	if len(t.nft_transfers) > 0 {
		delete(t.nft_transfers, allocator)
	}
	t^ = {}
}

// transactions_destroy releases each transaction and the slice.
transactions_destroy :: proc(txs: ^[]Transaction, allocator := context.allocator) {
	if txs == nil {
		return
	}
	for i in 0 ..< len(txs^) {
		transaction_destroy(&txs^[i], allocator)
	}
	if len(txs^) > 0 {
		delete(txs^, allocator)
	}
	txs^ = nil
}

// Exchange_Rate is one ExchangeRate object (hbar_equivalent
// tinybar-denominated units buy cent_equivalent US cents).
Exchange_Rate :: struct {
	cent_equivalent:  i64,
	hbar_equivalent:  i64,
	expiration_time:  i64,
}

// Exchange_Rate_Set is GET /network/exchangerate.
Exchange_Rate_Set :: struct {
	current_rate: Exchange_Rate,
	next_rate:    Exchange_Rate,
	timestamp:    Maybe(core.Timestamp),
}

// Network_Fee is one fee entry of GET /network/fees.
Network_Fee :: struct {
	gas:             i64,
	transaction_type: string,
}

// Network_Fees_Response is GET /network/fees; fees are owned.
Network_Fees_Response :: struct {
	fees:      []Network_Fee,
	timestamp: Maybe(core.Timestamp),
}

network_fees_destroy :: proc(f: ^Network_Fees_Response, allocator := context.allocator) {
	if f == nil {
		return
	}
	for i in 0 ..< len(f.fees) {
		if len(f.fees[i].transaction_type) > 0 {
			delete(f.fees[i].transaction_type, allocator)
		}
	}
	if len(f.fees) > 0 {
		delete(f.fees, allocator)
	}
	f^ = {}
}

// Service_Endpoint is one service endpoint of a network node.
// Strings are owned.
Service_Endpoint :: struct {
	domain_name:  string,
	ip_address_v4: string,
	port:         i64,
}

// Network_Node is the useful subset of a NetworkNode object.
Network_Node :: struct {
	node_id:             i64,
	node_account_id:     core.Account_Id,
	service_endpoints:   []Service_Endpoint,
	file_id:             Maybe(core.Account_Id),
	description:         string,
	memo:                string,
	decline_reward:      bool,
}

network_node_destroy :: proc(n: ^Network_Node, allocator := context.allocator) {
	if n == nil {
		return
	}
	for i in 0 ..< len(n.service_endpoints) {
		ep := &n.service_endpoints[i]
		if len(ep.domain_name) > 0 {
			delete(ep.domain_name, allocator)
		}
		if len(ep.ip_address_v4) > 0 {
			delete(ep.ip_address_v4, allocator)
		}
	}
	if len(n.service_endpoints) > 0 {
		delete(n.service_endpoints, allocator)
	}
	if len(n.description) > 0 {
		delete(n.description, allocator)
	}
	if len(n.memo) > 0 {
		delete(n.memo, allocator)
	}
	n^ = {}
}

// network_nodes_destroy releases each node and the slice.
network_nodes_destroy :: proc(nodes: ^[]Network_Node, allocator := context.allocator) {
	if nodes == nil {
		return
	}
	for i in 0 ..< len(nodes^) {
		network_node_destroy(&nodes^[i], allocator)
	}
	if len(nodes^) > 0 {
		delete(nodes^, allocator)
	}
	nodes^ = nil
}

// Token_Balance_Page is one page of accounts/{id}/tokens.
// next_path is the owned links.next path ("" when there is none).
Token_Balance_Page :: struct {
	token_balances: []Token_Balance,
	next_path:      string,
}

token_balance_page_destroy :: proc(p: ^Token_Balance_Page, allocator := context.allocator) {
	if p == nil {
		return
	}
	tokens := p.token_balances
	token_balances_destroy(&tokens, allocator)
	if len(p.next_path) > 0 {
		delete(p.next_path, allocator)
	}
	p^ = {}
}

// Transactions_Page is one page of GET /transactions.
Transactions_Page :: struct {
	transactions: []Transaction,
	next_path:    string,
}

transactions_page_destroy :: proc(p: ^Transactions_Page, allocator := context.allocator) {
	if p == nil {
		return
	}
	txs := p.transactions
	transactions_destroy(&txs, allocator)
	if len(p.next_path) > 0 {
		delete(p.next_path, allocator)
	}
	p^ = {}
}

// Network_Nodes_Page is one page of GET /network/nodes.
Network_Nodes_Page :: struct {
	nodes:     []Network_Node,
	next_path: string,
}

network_nodes_page_destroy :: proc(p: ^Network_Nodes_Page, allocator := context.allocator) {
	if p == nil {
		return
	}
	nodes := p.nodes
	network_nodes_destroy(&nodes, allocator)
	if len(p.next_path) > 0 {
		delete(p.next_path, allocator)
	}
	p^ = {}
}

// Transaction_Filter selects transactions for the transactions
// calls. account and transaction_type are borrowed strings (omit
// when empty). timestamp_from/timestamp_to encode as
// timestamp=gte:... / timestamp=lte:.... limit 0 omits the
// parameter; 1..100 mirrors the server maximum.
Transaction_Filter :: struct {
	account:          string,
	transaction_type: string,
	result:           Transaction_Result_Filter,
	balance_type:     Balance_Type_Filter,
	timestamp_from:   Maybe(core.Timestamp),
	timestamp_to:     Maybe(core.Timestamp),
	limit:            int,
	order:            Order,
}
