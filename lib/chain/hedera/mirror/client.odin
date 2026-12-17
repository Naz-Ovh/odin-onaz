package mirror

import "base:runtime"
import "core:strings"
import "onaz:net/http"
import core "onaz:chain/hedera/core"

// Client is a mirror REST client bound to one Transport. Create it
// with client_init (any transport) or http_client_init (a live
// client for a base URL), and release it with client_destroy.
Client :: struct {
	transport:          Transport,
	max_response_bytes: u64,
	allocator:          runtime.Allocator,
}

// client_init wraps transport in a Client. The client takes
// ownership of any transport resources; do not use or destroy the
// original transport separately afterwards.
client_init :: proc(transport: Transport, allocator := context.allocator) -> Client {
	return Client{
		transport          = transport,
		max_response_bytes = DEFAULT_MAX_RESPONSE_BYTES,
		allocator          = allocator,
	}
}

// http_client_init creates a live client for base_url (one of the
// *_BASE_URL constants or a custom mirror base, trailing slashes
// ignored) through an Http_Transport over onaz:net/http.
http_client_init :: proc(base_url: string, allocator := context.allocator) -> Client {
	return client_init(http_transport_init(base_url, allocator), allocator)
}

// client_destroy releases transport resources owned by the client.
// Safe on a zero Client.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	transport_destroy(&c.transport, c.allocator)
	c.transport = Http_Transport{}
	c.max_response_bytes = 0
}

@(private, require_results)
client_response_cap :: proc(c: ^Client) -> u64 {
	if c.max_response_bytes == 0 {
		return DEFAULT_MAX_RESPONSE_BYTES
	}
	return c.max_response_bytes
}

// client_perform sends one request and returns the owned response
// body on a 2xx status. Non-2xx responses become Mirror_Error
// values parsed from the `_status.messages` body.
@(private, require_results)
client_perform :: proc(c: ^Client, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	resp, terr := transport_send(c.transport, method, path, body, allocator)
	if terr != nil {
		return nil, terr
	}
	if u64(len(resp.body)) > client_response_cap(c) {
		if len(resp.body) > 0 {
			delete(resp.body, allocator)
		}
		return nil, Transport_Error.Response_Too_Large
	}
	if resp.status < 200 || resp.status > 299 {
		merr := decode_mirror_error(string(resp.body), resp.status, allocator)
		if len(resp.body) > 0 {
			delete(resp.body, allocator)
		}
		return nil, Error(merr)
	}
	return resp.body, nil
}

@(private, require_results)
client_get :: proc(c: ^Client, path: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	return client_perform(c, .GET, path, nil, allocator)
}

// Paginator walks links.next pages with an explicit bound. Zero it
// with paginator_init; paginator_path gives the next path to fetch
// ("" when done).
Paginator :: struct {
	next_path:   string,
	pages_seen:  int,
	max_pages:   int,
}

// paginator_init starts a walk at first_path (owned copy made).
// max_pages <= 0 uses DEFAULT_MAX_PAGES.
@(require_results)
paginator_init :: proc(first_path: string, max_pages: int, allocator := context.allocator) -> (Paginator, Error) {
	if len(first_path) == 0 {
		return {}, Decode_Error.Invalid_Query
	}
	bound := max_pages
	if bound <= 0 {
		bound = DEFAULT_MAX_PAGES
	}
	cloned, cerr := strings.clone(first_path, allocator)
	if cerr != nil {
		return {}, Decode_Error.Allocation_Failed
	}
	return Paginator{next_path = cloned, max_pages = bound}, nil
}

// paginator_path returns the borrowed next path ("" when done).
paginator_path :: proc(p: ^Paginator) -> string {
	if p == nil {
		return ""
	}
	return p.next_path
}

// paginator_done reports whether the walk has no next path.
paginator_done :: proc(p: ^Paginator) -> bool {
	return p == nil || len(p.next_path) == 0
}

// paginator_advance records one fetched page and moves to next
// ("" or null-ended walks finish). A next path beyond max_pages is
// Decode_Error.Too_Many_Pages and finishes the walk.
@(require_results)
paginator_advance :: proc(p: ^Paginator, next: string, allocator := context.allocator) -> Error {
	if p == nil {
		return Decode_Error.Invalid_Query
	}
	p.pages_seen += 1
	if len(next) == 0 {
		if len(p.next_path) > 0 {
			delete(p.next_path, allocator)
		}
		p.next_path = ""
		return nil
	}
	if p.pages_seen >= p.max_pages {
		if len(p.next_path) > 0 {
			delete(p.next_path, allocator)
		}
		p.next_path = ""
		return Decode_Error.Too_Many_Pages
	}
	normalized, nerr := normalize_next_path(next, allocator)
	if nerr != nil {
		return nerr
	}
	if len(p.next_path) > 0 {
		delete(p.next_path, allocator)
	}
	p.next_path = normalized
	return nil
}

// paginator_destroy frees the walker's owned path and zeroes it.
paginator_destroy :: proc(p: ^Paginator, allocator := context.allocator) {
	if p == nil {
		return
	}
	if len(p.next_path) > 0 {
		delete(p.next_path, allocator)
	}
	p^ = {}
}

// account_info fetches GET /accounts/{id_or_alias_or_evm}.
@(require_results)
account_info :: proc(c: ^Client, account_ref: string, allocator := context.allocator) -> (Account_Info, Error) {
	path, perr := account_info_path(account_ref, allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(path, allocator)
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_account_info(string(body), allocator)
}

// account_balance fetches GET /balances?account.id={ref} and
// returns the (single) matching Balance.
@(require_results)
account_balance :: proc(c: ^Client, account_ref: string, allocator := context.allocator) -> (Balance, Error) {
	path, perr := balances_path(account_ref, allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(path, allocator)
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_account_balance(string(body), allocator)
}

@(private, require_results)
fetch_token_page_at :: proc(c: ^Client, path: string, allocator: runtime.Allocator) -> (Token_Balance_Page, Error) {
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_token_balances_page(string(body), allocator)
}

// token_balances_page fetches one accounts/{ref}/tokens page.
@(require_results)
token_balances_page :: proc(c: ^Client, account_ref: string, limit: int, order: Order, allocator := context.allocator) -> (Token_Balance_Page, Error) {
	path, perr := token_balances_path(account_ref, limit, order, allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(path, allocator)
	return fetch_token_page_at(c, path, allocator)
}

// token_balances fetches the first accounts/{ref}/tokens page.
// Release with token_balances_destroy.
@(require_results)
token_balances :: proc(c: ^Client, account_ref: string, allocator := context.allocator) -> ([]Token_Balance, Error) {
	page, perr := token_balances_page(c, account_ref, 0, .Default, allocator)
	if perr != nil {
		return nil, perr
	}
	tokens := page.token_balances
	if len(page.next_path) > 0 {
		delete(page.next_path, allocator)
	}
	return tokens, nil
}

// token_balances_all follows links.next up to max_pages pages
// (0 = DEFAULT_MAX_PAGES) and concatenates every entry.
@(require_results)
token_balances_all :: proc(c: ^Client, account_ref: string, max_pages: int, allocator := context.allocator) -> ([]Token_Balance, Error) {
	first, perr := token_balances_path(account_ref, 0, .Default, allocator)
	if perr != nil {
		return nil, perr
	}
	defer delete(first, allocator)
	pag, pag_err := paginator_init(first, max_pages, allocator)
	if pag_err != nil {
		return nil, pag_err
	}
	defer paginator_destroy(&pag, allocator)
	out := make([dynamic]Token_Balance, 0, 8, allocator)
	for !paginator_done(&pag) {
		page, ferr := fetch_token_page_at(c, paginator_path(&pag), allocator)
		if ferr != nil {
			for i in 0 ..< len(out) {
				token_balance_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, ferr
		}
		adv_err := paginator_advance(&pag, page.next_path, allocator)
		if len(page.next_path) > 0 {
			delete(page.next_path, allocator)
		}
		page.next_path = ""
		for i in 0 ..< len(page.token_balances) {
			_, aerr := append(&out, page.token_balances[i])
			if aerr != nil {
				delete(page.token_balances, allocator)
				for j in 0 ..< len(out) {
					token_balance_destroy(&out[j], allocator)
				}
				delete(out)
				return nil, Decode_Error.Allocation_Failed
			}
		}
		if len(page.token_balances) > 0 {
			delete(page.token_balances, allocator)
		}
		if adv_err != nil {
			for i in 0 ..< len(out) {
				token_balance_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, adv_err
		}
	}
	result := out[:]
	// detach the dynamic array header into a plain slice
	plain, perr2 := make([]Token_Balance, len(result), allocator)
	if perr2 != nil {
		for i in 0 ..< len(out) {
			token_balance_destroy(&out[i], allocator)
		}
		delete(out)
		return nil, Decode_Error.Allocation_Failed
	}
	copy(plain, result)
	delete(out)
	return plain, nil
}

@(private, require_results)
fetch_transactions_page_at :: proc(c: ^Client, path: string, allocator: runtime.Allocator) -> (Transactions_Page, Error) {
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_transactions_page(string(body), allocator)
}

// transactions_page fetches one GET /transactions page for filter.
@(require_results)
transactions_page :: proc(c: ^Client, filter: Transaction_Filter, allocator := context.allocator) -> (Transactions_Page, Error) {
	path, perr := transactions_path(filter, allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(path, allocator)
	return fetch_transactions_page_at(c, path, allocator)
}

// transactions fetches the first GET /transactions page for filter.
@(require_results)
transactions :: proc(c: ^Client, filter: Transaction_Filter, allocator := context.allocator) -> ([]Transaction, Error) {
	page, perr := transactions_page(c, filter, allocator)
	if perr != nil {
		return nil, perr
	}
	txs := page.transactions
	if len(page.next_path) > 0 {
		delete(page.next_path, allocator)
	}
	return txs, nil
}

// transactions_all follows links.next up to max_pages pages
// (0 = DEFAULT_MAX_PAGES) and concatenates every transaction.
@(require_results)
transactions_all :: proc(c: ^Client, filter: Transaction_Filter, max_pages: int, allocator := context.allocator) -> ([]Transaction, Error) {
	first, perr := transactions_path(filter, allocator)
	if perr != nil {
		return nil, perr
	}
	defer delete(first, allocator)
	pag, pag_err := paginator_init(first, max_pages, allocator)
	if pag_err != nil {
		return nil, pag_err
	}
	defer paginator_destroy(&pag, allocator)
	out := make([dynamic]Transaction, 0, 8, allocator)
	for !paginator_done(&pag) {
		page, ferr := fetch_transactions_page_at(c, paginator_path(&pag), allocator)
		if ferr != nil {
			for i in 0 ..< len(out) {
				transaction_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, ferr
		}
		adv_err := paginator_advance(&pag, page.next_path, allocator)
		if len(page.next_path) > 0 {
			delete(page.next_path, allocator)
		}
		page.next_path = ""
		for i in 0 ..< len(page.transactions) {
			_, aerr := append(&out, page.transactions[i])
			if aerr != nil {
				transactions_page_destroy(&page, allocator)
				for j in 0 ..< len(out) {
					transaction_destroy(&out[j], allocator)
				}
				delete(out)
				return nil, Decode_Error.Allocation_Failed
			}
		}
		if len(page.transactions) > 0 {
			delete(page.transactions, allocator)
		}
		if adv_err != nil {
			for i in 0 ..< len(out) {
				transaction_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, adv_err
		}
	}
	plain, perr2 := make([]Transaction, len(out), allocator)
	if perr2 != nil {
		for i in 0 ..< len(out) {
			transaction_destroy(&out[i], allocator)
		}
		delete(out)
		return nil, Decode_Error.Allocation_Failed
	}
	copy(plain, out[:])
	delete(out)
	return plain, nil
}

// transaction_by_id fetches GET /transactions/{tx_id} and returns
// its first (usually only) transaction.
@(require_results)
transaction_by_id :: proc(c: ^Client, tid: core.Transaction_Id, allocator := context.allocator) -> (Transaction, Error) {
	path, perr := transaction_by_id_path(tid, allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(path, allocator)
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	page, derr := decode_transactions_page(string(body), allocator)
	if derr != nil {
		return {}, derr
	}
	if len(page.transactions) == 0 {
		transactions_page_destroy(&page, allocator)
		return {}, Decode_Error.Missing_Field
	}
	first := page.transactions[0]
	rest := page.transactions[1:]
	for i in 0 ..< len(rest) {
		transaction_destroy(&rest[i], allocator)
	}
	if len(page.transactions) > 0 {
		delete(page.transactions, allocator)
	}
	if len(page.next_path) > 0 {
		delete(page.next_path, allocator)
	}
	return first, nil
}

// exchange_rate fetches GET /network/exchangerate.
@(require_results)
exchange_rate :: proc(c: ^Client, allocator := context.allocator) -> (Exchange_Rate_Set, Error) {
	body, berr := client_get(c, "/api/v1/network/exchangerate", allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_exchange_rate_set(string(body), allocator)
}

// network_fees fetches GET /network/fees.
@(require_results)
network_fees :: proc(c: ^Client, allocator := context.allocator) -> (Network_Fees_Response, Error) {
	body, berr := client_get(c, "/api/v1/network/fees", allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_network_fees(string(body), allocator)
}

@(private, require_results)
fetch_nodes_page_at :: proc(c: ^Client, path: string, allocator: runtime.Allocator) -> (Network_Nodes_Page, Error) {
	body, berr := client_get(c, path, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if len(body) > 0 {
			delete(body, allocator)
		}
	}
	return decode_network_nodes_page(string(body), allocator)
}

// network_nodes_page fetches one GET /network/nodes page.
@(require_results)
network_nodes_page :: proc(c: ^Client, allocator := context.allocator) -> (Network_Nodes_Page, Error) {
	return fetch_nodes_page_at(c, "/api/v1/network/nodes", allocator)
}

// network_nodes fetches the first GET /network/nodes page.
@(require_results)
network_nodes :: proc(c: ^Client, allocator := context.allocator) -> ([]Network_Node, Error) {
	page, perr := network_nodes_page(c, allocator)
	if perr != nil {
		return nil, perr
	}
	nodes := page.nodes
	if len(page.next_path) > 0 {
		delete(page.next_path, allocator)
	}
	return nodes, nil
}

// network_nodes_all follows links.next up to max_pages pages.
@(require_results)
network_nodes_all :: proc(c: ^Client, max_pages: int, allocator := context.allocator) -> ([]Network_Node, Error) {
	pag, pag_err := paginator_init("/api/v1/network/nodes", max_pages, allocator)
	if pag_err != nil {
		return nil, pag_err
	}
	defer paginator_destroy(&pag, allocator)
	out := make([dynamic]Network_Node, 0, 8, allocator)
	for !paginator_done(&pag) {
		page, ferr := fetch_nodes_page_at(c, paginator_path(&pag), allocator)
		if ferr != nil {
			for i in 0 ..< len(out) {
				network_node_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, ferr
		}
		adv_err := paginator_advance(&pag, page.next_path, allocator)
		if len(page.next_path) > 0 {
			delete(page.next_path, allocator)
		}
		page.next_path = ""
		for i in 0 ..< len(page.nodes) {
			_, aerr := append(&out, page.nodes[i])
			if aerr != nil {
				network_nodes_page_destroy(&page, allocator)
				for j in 0 ..< len(out) {
					network_node_destroy(&out[j], allocator)
				}
				delete(out)
				return nil, Decode_Error.Allocation_Failed
			}
		}
		if len(page.nodes) > 0 {
			delete(page.nodes, allocator)
		}
		if adv_err != nil {
			for i in 0 ..< len(out) {
				network_node_destroy(&out[i], allocator)
			}
			delete(out)
			return nil, adv_err
		}
	}
	plain, perr2 := make([]Network_Node, len(out), allocator)
	if perr2 != nil {
		for i in 0 ..< len(out) {
			network_node_destroy(&out[i], allocator)
		}
		delete(out)
		return nil, Decode_Error.Allocation_Failed
	}
	copy(plain, out[:])
	delete(out)
	return plain, nil
}

// contract_call_body builds the POST /contracts/call JSON request
// for to/data (with optional from and estimate). The bytes are
// caller-owned.
@(require_results)
contract_call_body :: proc(to: [20]u8, data: []u8, from_addr: Maybe([20]u8), estimate: bool, allocator := context.allocator) -> ([]u8, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"to":"0x`)
	to_addr := to
	write_hex_lower(&b, to_addr[:])
	strings.write_string(&b, `","data":"0x`)
	write_hex_lower(&b, data)
	strings.write_byte(&b, '"')
	if from_value, has_from := from_addr.?; has_from {
		strings.write_string(&b, `,"from":"0x`)
		from_copy := from_value
		write_hex_lower(&b, from_copy[:])
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `,"estimate":`)
	strings.write_string(&b, "true" if estimate else "false")
	strings.write_byte(&b, '}')
	return clone_bytes_owned(transmute([]u8)strings.to_string(b), allocator)
}

// contract_call simulates an EVM call through
// POST /contracts/call and returns the decoded result bytes
// (caller-owned; empty for "0x"). estimate=true runs gas
// estimation instead of execution.
@(require_results)
contract_call :: proc(c: ^Client, to: [20]u8, data: []u8, from_addr: Maybe([20]u8) = nil, estimate := false, allocator := context.allocator) -> ([]u8, Error) {
	body_bytes, berr := contract_call_body(to, data, from_addr, estimate, allocator)
	if berr != nil {
		return nil, berr
	}
	defer {
		if len(body_bytes) > 0 {
			delete(body_bytes, allocator)
		}
	}
	resp_body, perr2 := client_perform(c, .POST, "/api/v1/contracts/call", body_bytes, allocator)
	if perr2 != nil {
		return nil, perr2
	}
	defer {
		if len(resp_body) > 0 {
			delete(resp_body, allocator)
		}
	}
	return decode_contract_call_result(string(resp_body), allocator)
}
