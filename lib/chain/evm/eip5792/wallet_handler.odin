package eip5792

import "base:runtime"
import "core:strconv"
import "core:strings"
import types "onaz:chain/evm/types"
// Wallet-facing EIP-5792 handler. Sans-I/O: hosts own JSON-RPC transport,
// signing, submission and persistence. No temp allocator or OS access.

WALLET_HANDLER_MAX_CHAINS :: 64
WALLET_HANDLER_MAX_AUTHS :: 1024
WALLET_HANDLER_MAX_SNAPSHOT_BYTES :: 64 * 1024 * 1024
RECOVERY_MAGIC :: "E5792R01"

// Wallet_Chain_Config is one explicitly configured chain and its capabilities.
Wallet_Chain_Config :: struct {
	chain_id:                u64,
	atomic:                  Atomic_Capability,
	atomic_upgrade_approved: bool,
	supported_capabilities:  []string,
}
// Wallet_Authorization grants one account access for one exact origin.
Wallet_Authorization :: struct {
	origin:  string,
	account: types.Address,
}
@(private)
Handler_Chain :: struct {
	chain_id:                u64,
	atomic:                  Atomic_Capability,
	atomic_upgrade_approved: bool,
	supported_capabilities:  []string,
}
@(private)
Handler_Auth :: struct {
	origin:  string,
	account: types.Address,
}
@(private)
Wallet_Batch :: struct {
	origin: string,
	from:   types.Address,
	result: Calls_Status_Result,
}
// Wallet_Calls_Handler owns configured chains, authorizations and batch state.
Wallet_Calls_Handler :: struct {
	chains:         []Handler_Chain,
	chain_count:    int,
	authorizations: []Handler_Auth,
	auth_count:     int,
	batches:        []Wallet_Batch,
	batch_count:    int,
	registry:       Batch_Registry,
	next_id:        u64,
}
@(private)
wallet_clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 { return "", .None }
	out, err := strings.clone(s, allocator)
	if err != nil { return "", .Alloc_Failed }
	return out, .None
}
@(private)
wallet_chain_config_valid :: proc(cfg: Wallet_Chain_Config) -> bool {
	if cfg.chain_id == 0 || len(cfg.supported_capabilities) > SEND_CALLS_MAX_CAPABILITIES { return false }
	switch cfg.atomic {
	case .Absent, .Supported, .Ready, .Unsupported:
	case: return false
	}
	for name, i in cfg.supported_capabilities {
		if len(name) == 0 || len(name) > SEND_CALLS_MAX_ID_BYTES || name == "atomic" { return false }
		for j in 0 ..< i {
			if cfg.supported_capabilities[j] == name { return false }
		}
	}
	return true
}
@(private)
wallet_handler_cleanup :: proc(h: ^Wallet_Calls_Handler, allocator: runtime.Allocator) {
	for i in 0 ..< h.chain_count {
		chain := &h.chains[i]
		for j in 0 ..< len(chain.supported_capabilities) {
			if len(chain.supported_capabilities[j]) > 0 { delete(chain.supported_capabilities[j], allocator) }
		}
		if len(chain.supported_capabilities) > 0 { delete(chain.supported_capabilities, allocator) }
	}
	if len(h.chains) > 0 { delete(h.chains, allocator) }
	for i in 0 ..< h.auth_count {
		if len(h.authorizations[i].origin) > 0 { delete(h.authorizations[i].origin, allocator) }
	}
	if len(h.authorizations) > 0 { delete(h.authorizations, allocator) }
	for i in 0 ..< h.batch_count { wallet_batch_destroy(&h.batches[i], allocator) }
	if len(h.batches) > 0 { delete(h.batches, allocator) }
	batch_registry_destroy(&h.registry, allocator)
	h^ = {}
}
// wallet_handler_init clones configuration and authorizations into a bounded
// handler. Duplicate chain ids or authorization entries are rejected.
@(require_results)
wallet_handler_init :: proc(
	handler: ^Wallet_Calls_Handler,
	chains: []Wallet_Chain_Config,
	authorizations: []Wallet_Authorization,
	batch_capacity := BATCH_REGISTRY_DEFAULT_CAPACITY,
	allocator := context.allocator,
) -> Error {
	if handler == nil || batch_capacity <= 0 || batch_capacity > BATCH_REGISTRY_MAX_CAPACITY ||
		len(chains) > WALLET_HANDLER_MAX_CHAINS || len(authorizations) > WALLET_HANDLER_MAX_AUTHS {
		return .Invalid_Request
	}
	tmp: Wallet_Calls_Handler
	keep := false
	defer if !keep { wallet_handler_cleanup(&tmp, allocator) }
	if len(chains) > 0 {
		allocated, serr := make([]Handler_Chain, len(chains), allocator)
		if serr != nil { return .Alloc_Failed }
		tmp.chains = allocated; tmp.chain_count = len(chains)
	}
	for cfg, i in chains {
		if !wallet_chain_config_valid(cfg) { return .Invalid_Request }
		for j in 0 ..< i { if chains[j].chain_id == cfg.chain_id { return .Invalid_Request } }
		chain := &tmp.chains[i]
		chain.chain_id = cfg.chain_id; chain.atomic = cfg.atomic
		chain.atomic_upgrade_approved = cfg.atomic_upgrade_approved
		if len(cfg.supported_capabilities) > 0 {
			caps, cerr := make([]string, len(cfg.supported_capabilities), allocator)
			if cerr != nil { return .Alloc_Failed }
			chain.supported_capabilities = caps
			for name, k in cfg.supported_capabilities {
				owned, oerr := wallet_clone_string(name, allocator)
				if oerr != .None { return oerr }
				chain.supported_capabilities[k] = owned
			}
		}
	}
	if len(authorizations) > 0 {
		allocated, aerr := make([]Handler_Auth, len(authorizations), allocator)
		if aerr != nil { return .Alloc_Failed }
		tmp.authorizations = allocated; tmp.auth_count = len(authorizations)
	}
	for auth, i in authorizations {
		if len(auth.origin) == 0 || len(auth.origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES ||
			types.address_is_zero(auth.account) { return .Invalid_Request }
		for j in 0 ..< i {
			if authorizations[j].origin == auth.origin &&
				authorizations[j].account == auth.account { return .Invalid_Request }
		}
		owned, oerr := wallet_clone_string(auth.origin, allocator)
		if oerr != .None { return oerr }
		tmp.authorizations[i] = Handler_Auth{origin = owned, account = auth.account}
	}
	batches, berr := make([]Wallet_Batch, batch_capacity, allocator)
	if berr != nil { return .Alloc_Failed }
	tmp.batches = batches
	if rerr := batch_registry_init(&tmp.registry, batch_capacity, allocator); rerr != .None {
		return rerr
	}
	keep = true; handler^ = tmp
	return .None
}
// wallet_handler_destroy releases all owned configuration, batch and registry
// storage. Safe on nil and repeat calls.
wallet_handler_destroy :: proc(handler: ^Wallet_Calls_Handler, allocator := context.allocator) {
	if handler == nil { return }
	wallet_handler_cleanup(handler, allocator)
}
@(private)
wallet_account_authorized :: proc(h: ^Wallet_Calls_Handler, origin: string, account: types.Address) -> bool {
	for i in 0 ..< h.auth_count {
		auth := h.authorizations[i]
		if auth.origin == origin && auth.account == account { return true }
	}
	return false
}
@(private)
wallet_origin_authorized :: proc(h: ^Wallet_Calls_Handler, origin: string) -> bool {
	if len(origin) == 0 || len(origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES { return false }
	for i in 0 ..< h.auth_count {
		if h.authorizations[i].origin == origin { return true }
	}
	return false
}
@(private, require_results)
wallet_resolve_from :: proc(
	h: ^Wallet_Calls_Handler, origin: string, wanted: Maybe(types.Address),
) -> (types.Address, Error) {
	if !wallet_origin_authorized(h, origin) { return {}, .Unauthorized }
	if from, has := wanted.?; has {
		if types.address_is_zero(from) { return {}, .Invalid_Address }
		if !wallet_account_authorized(h, origin, from) { return {}, .Unauthorized }
		return from, .None
	}
	found: types.Address; count := 0
	for i in 0 ..< h.auth_count {
		if h.authorizations[i].origin == origin {
			found = h.authorizations[i].account; count += 1
		}
	}
	if count == 0 { return {}, .Unauthorized }
	if count > 1 { return {}, .Invalid_Address }
	return found, .None
}
@(private)
wallet_handler_find_chain :: proc(h: ^Wallet_Calls_Handler, chain_id: u64) -> int {
	for i in 0 ..< h.chain_count {
		if h.chains[i].chain_id == chain_id { return i }
	}
	return -1
}
@(private)
wallet_handler_find_batch :: proc(h: ^Wallet_Calls_Handler, origin: string, id: string) -> int {
	for i in 0 ..< h.batch_count {
		batch := &h.batches[i]
		if batch.origin == origin && batch.result.id == id { return i }
	}
	return -1
}
@(private)
wallet_handler_id_taken :: proc(h: ^Wallet_Calls_Handler, origin: string, id: string) -> bool {
	for i in 0 ..< h.registry.length {
		entry := h.registry.entries[i]
		if entry.origin == origin && entry.id == id { return true }
	}
	return false
}
@(private, require_results)
wallet_handler_make_id :: proc(
	h: ^Wallet_Calls_Handler, buf: []u8, allocator: runtime.Allocator,
) -> (string, Error) {
	if h.next_id == max(u64) || len(buf) < 3 { return "", .Invalid_Id }
	buf[0] = '0'; buf[1] = 'x'
	hex, ok := strconv.write_uint(buf[2:], h.next_id, 16)
	if !ok { return "", .Invalid_Id }
	h.next_id += 1
	return wallet_clone_string(string(hex), allocator)
}
@(private)
wallet_atomic_real :: proc(atomic: Atomic_Capability) -> bool {
	return atomic == .Supported || atomic == .Ready
}
@(private)
wallet_emit_capabilities :: proc(h: ^Wallet_Calls_Handler, chain_filter: []u64, w: ^Calls_Writer) {
	calls_put_byte(w, '{')
	first_chain := true
	for i in 0 ..< h.chain_count {
		chain := &h.chains[i]
		if len(chain_filter) > 0 {
			selected := false
			for wanted in chain_filter {
				if wanted == chain.chain_id { selected = true; break }
			}
			if !selected { continue }
		}
		if !first_chain { calls_put_byte(w, ',') }
		first_chain = false
		calls_put_str(w, `"0x`)
		hex_buf: [24]u8
		hex, _ := strconv.write_uint(hex_buf[:], chain.chain_id, 16)
		calls_put_str(w, string(hex))
		calls_put_str(w, `":{`)
		first_field := true
		if chain.atomic == .Supported || chain.atomic == .Ready {
			calls_put_str(w, `"atomic":{"status":`)
			if chain.atomic == .Supported {
				calls_put_quoted(w, "supported")
			} else {
				calls_put_quoted(w, "ready")
			}
			calls_put_byte(w, '}')
			first_field = false
		}
		for name in chain.supported_capabilities {
			if !first_field { calls_put_byte(w, ',') }
			first_field = false
			calls_put_quoted(w, name)
			calls_put_str(w, `:{"supported":true}`)
		}
		calls_put_byte(w, '}')
	}
	calls_put_byte(w, '}')
}
// handle_get_capabilities authorizes origin+account before disclosing only
// explicitly configured supported capabilities for requested known chains.
@(require_results)
handle_get_capabilities :: proc(
	handler: ^Wallet_Calls_Handler,
	origin: string,
	address: types.Address,
	chain_filter: []u64 = nil,
	allocator := context.allocator,
) -> (string, Error) {
	if handler == nil { return "", .Invalid_Request }
	if !wallet_account_authorized(handler, origin, address) { return "", .Unauthorized }
	for chain_id in chain_filter {
		if chain_id == 0 || wallet_handler_find_chain(handler, chain_id) < 0 { return "", .Unsupported_Chain }
	}
	dry := Calls_Writer{dry = true}
	wallet_emit_capabilities(handler, chain_filter, &dry)
	if dry.pos <= 0 || dry.pos > SEND_CALLS_MAX_RESULT_BYTES { return "", .Bundle_Too_Large }
	buf, aerr := make([]u8, dry.pos, allocator)
	if aerr != nil { return "", .Alloc_Failed }
	w := Calls_Writer{out = buf}
	wallet_emit_capabilities(handler, chain_filter, &w)
	if w.pos != dry.pos { delete(buf, allocator); return "", .Invalid_Request }
	return string(buf), .None
}
@(private)
wallet_batch_destroy :: proc(batch: ^Wallet_Batch, allocator: runtime.Allocator) {
	if batch == nil { return }
	if len(batch.origin) > 0 { delete(batch.origin, allocator) }
	calls_status_result_destroy(&batch.result, allocator)
	batch^ = {}
}
@(private, require_results)
wallet_store_batch :: proc(
	h: ^Wallet_Calls_Handler, origin: string, from: types.Address, chain_id: u64,
	id: string, atomic: bool, allocator: runtime.Allocator,
) -> Error {
	batch: Wallet_Batch
	keep := false
	defer if !keep { wallet_batch_destroy(&batch, allocator) }
	owned_origin, oerr := wallet_clone_string(origin, allocator)
	if oerr != .None { return oerr }
	batch.origin = owned_origin; batch.from = from
	owned_id, ierr := wallet_clone_string(id, allocator)
	if ierr != .None { return ierr }
	batch.result = Calls_Status_Result{
		version = EIP5792_VERSION, id = owned_id, chain_id = chain_id,
		status = .Pending, atomic = atomic,
	}
	if err := batch_registry_register(
		&h.registry, origin, from, chain_id, id, allocator,
	); err != .None { return err }
	h.batches[h.batch_count] = batch; h.batch_count += 1; keep = true
	return .None
}
// handle_send_calls authorizes, validates policy and exact approval, rejects
// duplicate/oversized storage and registers one Pending batch.
@(require_results)
handle_send_calls :: proc(
	handler: ^Wallet_Calls_Handler,
	origin: string,
	request: Send_Calls_Params,
	approval: Batch_Approval,
	allocator := context.allocator,
) -> (Send_Calls_Result, Error) {
	if handler == nil { return {}, .Invalid_Request }
	from, ferr := wallet_resolve_from(handler, origin, request.from)
	if ferr != .None { return {}, ferr }
	if err := calls_validate_params(request, allocator); err != .None { return {}, err }
	chain_idx := wallet_handler_find_chain(handler, request.chain_id)
	if chain_idx < 0 { return {}, .Unsupported_Chain }
	cfg := &handler.chains[chain_idx]
	policy := Wallet_Policy{
		chain_supported = true, atomic = cfg.atomic,
		supported_capabilities = cfg.supported_capabilities,
		atomic_upgrade_approved = cfg.atomic_upgrade_approved,
	}
	if err := validate_send_calls_policy(request, policy, allocator); err != .None { return {}, err }
	if err := wallet_verify_approval(request, origin, approval, allocator); err != .None { return {}, err }
	id: string; owned_id: string
	if given, has := request.id.?; has {
		id = given
	} else {
		if handler.batch_count >= len(handler.batches) { return {}, .Bundle_Too_Large }
		hex_buf: [32]u8
		for _ in 0 ..= len(handler.registry.entries) {
			candidate, cerr := wallet_handler_make_id(handler, hex_buf[:], allocator)
			if cerr != .None { return {}, cerr }
			if !wallet_handler_id_taken(handler, origin, candidate) {
				owned_id = candidate; id = owned_id; break
			}
			delete(candidate, allocator)
		}
		if len(id) == 0 { return {}, .Bundle_Too_Large }
	}
	generated := len(owned_id) > 0
	defer if generated { delete(owned_id, allocator) }
	out_id, oerr := wallet_clone_string(id, allocator)
	if oerr != .None { return {}, oerr }
	if err := wallet_store_batch(
		handler, origin, from, request.chain_id, id, wallet_atomic_real(cfg.atomic), allocator,
	); err != .None { delete(out_id, allocator); return {}, err }
	return Send_Calls_Result{id = out_id}, .None
}
@(private, require_results)
wallet_clone_hashes :: proc(src: []types.Hash, allocator: runtime.Allocator) -> ([]types.Hash, Error) {
	if len(src) == 0 { return nil, .None }
	out, err := make([]types.Hash, len(src), allocator)
	if err != nil { return nil, .Alloc_Failed }
	copy(out, src)
	return out, .None
}
@(private, require_results)
wallet_clone_bytes :: proc(src: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(src) == 0 { return nil, .None }
	out, err := make([]u8, len(src), allocator)
	if err != nil { return nil, .Alloc_Failed }
	copy(out, src)
	return out, .None
}
@(private, require_results)
wallet_clone_log :: proc(src: Call_Log, allocator: runtime.Allocator) -> (Call_Log, Error) {
	out := Call_Log{address = src.address}
	keep := false
	defer if !keep { call_log_destroy(&out, allocator) }
	topics, terr := wallet_clone_hashes(src.topics, allocator)
	if terr != .None { return {}, terr }
	out.topics = topics
	data, derr := wallet_clone_bytes(src.data, allocator)
	if derr != .None { return {}, derr }
	out.data = data
	keep = true
	return out, .None
}
@(private, require_results)
wallet_clone_receipt :: proc(src: Call_Receipt, allocator: runtime.Allocator) -> (Call_Receipt, Error) {
	out := src; out.logs = nil
	keep := false
	defer if !keep { call_receipt_destroy(&out, allocator) }
	if len(src.logs) > 0 {
		logs, lerr := make([]Call_Log, len(src.logs), allocator)
		if lerr != nil { return {}, .Alloc_Failed }
		out.logs = logs
		for log, i in src.logs {
			cloned, cerr := wallet_clone_log(log, allocator)
			if cerr != .None { return {}, cerr }
			out.logs[i] = cloned
		}
	}
	keep = true
	return out, .None
}
@(private, require_results)
wallet_clone_receipts :: proc(src: []Call_Receipt, allocator: runtime.Allocator) -> ([]Call_Receipt, Error) {
	if len(src) == 0 { return nil, .None }
	out, err := make([]Call_Receipt, len(src), allocator)
	if err != nil { return nil, .Alloc_Failed }
	keep := false
	defer if !keep { calls_status_clear_receipts(out, allocator); delete(out, allocator) }
	for receipt, i in src {
		cloned, cerr := wallet_clone_receipt(receipt, allocator)
		if cerr != .None { return nil, cerr }
		out[i] = cloned
	}
	keep = true
	return out, .None
}
@(private, require_results)
wallet_clone_status_result :: proc(
	src: Calls_Status_Result, allocator: runtime.Allocator,
) -> (Calls_Status_Result, Error) {
	out := Calls_Status_Result{
		version = src.version, chain_id = src.chain_id, status = src.status,
		atomic = src.atomic, has_receipts = src.has_receipts,
	}
	keep := false
	defer if !keep { calls_status_result_destroy(&out, allocator) }
	id, ierr := wallet_clone_string(src.id, allocator)
	if ierr != .None { return {}, ierr }
	out.id = id
	receipts, rerr := wallet_clone_receipts(src.receipts, allocator)
	if rerr != .None { return {}, rerr }
	out.receipts = receipts
	if caps, has := src.capabilities.?; has {
		cloned, cerr := wallet_clone_bytes(caps, allocator)
		if cerr != .None { return {}, cerr }
		out.capabilities = cloned
	}
	keep = true
	return out, .None
}
// handle_get_calls_status enforces origin authorization and exact origin/id
// binding, returning an owned clone of current batch status.
@(require_results)
handle_get_calls_status :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string, allocator := context.allocator,
) -> (Calls_Status_Result, Error) {
	if handler == nil { return {}, .Invalid_Request }
	if !wallet_origin_authorized(handler, origin) { return {}, .Unauthorized }
	if len(id) == 0 { return {}, .Unknown_Bundle_Id }
	idx := wallet_handler_find_batch(handler, origin, id)
	if idx < 0 { return {}, .Unknown_Bundle_Id }
	return wallet_clone_status_result(handler.batches[idx].result, allocator)
}
// handle_show_calls_status mirrors status lookup with the same origin binding.
@(require_results)
handle_show_calls_status :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string, allocator := context.allocator,
) -> (Calls_Status_Result, Error) {
	return handle_get_calls_status(handler, origin, id, allocator)
}
@(private, require_results)
wallet_mark_terminal :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string,
	status: Calls_Status_Code, receipts: []Call_Receipt, allocator: runtime.Allocator,
) -> Error {
	if handler == nil { return .Invalid_Request }
	if status != .Confirmed && status != .Reverted && status != .Partial_Revert { return .Invalid_Status }
	if len(receipts) == 0 { return .Invalid_Status }
	if len(receipts) > CALLS_STATUS_MAX_RECEIPTS { return .Invalid_Size }
	idx := wallet_handler_find_batch(handler, origin, id)
	if idx < 0 { return .Unknown_Bundle_Id }
	batch := &handler.batches[idx]
	if batch.result.status != .Pending { return .Invalid_Status }
	cloned, cerr := wallet_clone_receipts(receipts, allocator)
	if cerr != .None { return cerr }
	batch.result.receipts = cloned; batch.result.has_receipts = true; batch.result.status = status
	return .None
}
// mark_confirmed transitions a Pending batch to terminal 200 with receipts.
@(require_results)
mark_confirmed :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string,
	receipts: []Call_Receipt, allocator := context.allocator,
) -> Error {
	return wallet_mark_terminal(handler, origin, id, .Confirmed, receipts, allocator)
}
// mark_reverted transitions a Pending batch to terminal 500 with receipts.
@(require_results)
mark_reverted :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string,
	receipts: []Call_Receipt, allocator := context.allocator,
) -> Error {
	return wallet_mark_terminal(handler, origin, id, .Reverted, receipts, allocator)
}
// mark_partial_revert transitions a Pending batch to terminal 600 with receipts.
@(require_results)
mark_partial_revert :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string,
	receipts: []Call_Receipt, allocator := context.allocator,
) -> Error {
	return wallet_mark_terminal(handler, origin, id, .Partial_Revert, receipts, allocator)
}
// mark_failed transitions a Pending batch to terminal off-chain 400.
@(require_results)
mark_failed :: proc(handler: ^Wallet_Calls_Handler, origin: string, id: string) -> Error {
	if handler == nil { return .Invalid_Request }
	idx := wallet_handler_find_batch(handler, origin, id)
	if idx < 0 { return .Unknown_Bundle_Id }
	batch := &handler.batches[idx]
	if batch.result.status != .Pending { return .Invalid_Status }
	batch.result.status = .Failed
	return .None
}

// wallet_handler_account_authorized reports whether the handler's own
// authorizations include origin and account.
wallet_handler_account_authorized :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, account: types.Address,
) -> bool {
	if handler == nil { return false }
	return wallet_account_authorized(handler, origin, account)
}

// wallet_handler_resolve_account resolves request.from against the handler's
// origin/account authorizations. A nil from resolves only when the origin has
// exactly one authorized account.
@(require_results)
wallet_handler_resolve_account :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, from: Maybe(types.Address),
) -> (types.Address, Error) {
	if handler == nil { return {}, .Invalid_Request }
	return wallet_resolve_from(handler, origin, from)
}

// wallet_handler_policy_for_chain returns the configured policy for chain_id.
// Unknown chains return chain_supported=false without error.
@(require_results)
wallet_handler_policy_for_chain :: proc(handler: ^Wallet_Calls_Handler, chain_id: u64) -> Wallet_Policy {
	if handler == nil { return Wallet_Policy{chain_supported = false} }
	idx := wallet_handler_find_chain(handler, chain_id)
	if idx < 0 { return Wallet_Policy{chain_supported = false} }
	cfg := &handler.chains[idx]
	return Wallet_Policy{
		chain_supported = true, atomic = cfg.atomic,
		supported_capabilities = cfg.supported_capabilities,
		atomic_upgrade_approved = cfg.atomic_upgrade_approved,
	}
}

// wallet_handler_precheck_batch checks capacity and optional app-provided id
// uniqueness for (origin, id) before approval is requested.
@(require_results)
wallet_handler_precheck_batch :: proc(
	handler: ^Wallet_Calls_Handler,
	origin: string,
	from: types.Address,
	id: Maybe(string),
) -> Error {
	if handler == nil { return .Invalid_Request }
	if handler.batch_count < 0 || handler.batch_count > len(handler.batches) ||
		handler.registry.length < 0 || handler.registry.length > len(handler.registry.entries) {
		return .Invalid_Request
	}
	if handler.batch_count >= len(handler.batches) ||
		handler.registry.length >= len(handler.registry.entries) {
		return .Bundle_Too_Large
	}
	_ = from
	if given, has := id.?; has {
		if len(given) == 0 || len(given) > SEND_CALLS_MAX_ID_BYTES { return .Invalid_Id }
		for i in 0 ..< handler.registry.length {
			entry := handler.registry.entries[i]
			if entry.origin == origin && entry.id == given {
				return .Duplicate_Id
			}
		}
	}
	return .None
}

// wallet_handler_generate_id allocates a unique id for origin and advances
// the handler sequence only on success.
@(require_results)
wallet_handler_generate_id :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, allocator: runtime.Allocator,
) -> (string, Error) {
	if handler == nil { return "", .Invalid_Request }
	if len(origin) == 0 || len(origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES {
		return "", .Invalid_Origin
	}
	hex_buf: [32]u8
	for _ in 0 ..= len(handler.registry.entries) {
		candidate, cerr := wallet_handler_make_id(handler, hex_buf[:], allocator)
		if cerr != .None { return "", cerr }
		if !wallet_handler_id_taken(handler, origin, candidate) { return candidate, .None }
		delete(candidate, allocator)
	}
	return "", .Bundle_Too_Large
}

// wallet_handler_batch_account returns the account a stored batch belongs to.
@(require_results)
wallet_handler_batch_account :: proc(
	handler: ^Wallet_Calls_Handler, origin: string, id: string,
) -> (types.Address, bool) {
	if handler == nil { return {}, false }
	idx := wallet_handler_find_batch(handler, origin, id)
	if idx < 0 { return {}, false }
	return handler.batches[idx].from, true
}
