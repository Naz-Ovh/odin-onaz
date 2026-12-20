package client

import "base:runtime"
import types "onaz:chain/evm/types"

// Origin-bound account permissions for the EIP-1193 router. The host
// (browser extension or other trusted caller boundary) supplies a
// canonical origin string and owns persistence; this store is in-memory
// only and performs no I/O. Origins are compared byte-for-byte, so the
// host must normalize (scheme/host casing, trailing slash) before use.
// A grant binds one origin to one account address; granting an origin
// again replaces its account. Access is not thread-safe: the host must
// serialize calls, as with the rest of the client.

// Wallet_Caller identifies the trusted caller of one request. origin is
// borrowed for the call and must be non-empty; permissions must be
// non-nil in origin mode. The zero Wallet_Caller is reserved for the
// legacy trusted-local wallet_handle_request path.
Wallet_Caller :: struct {
	origin:      string,
	permissions: ^Origin_Permissions,
}

// Origin_Grant binds one owned origin clone to one granted account.
Origin_Grant :: struct {
	origin:  string,
	account: types.Address,
}

// Origin_Permissions is a flat list of grants. The zero value is a valid
// empty store; its allocator is set lazily on the first grant.
Origin_Permissions :: struct {
	entries:   [dynamic]Origin_Grant,
	allocator: runtime.Allocator,
}

// origin_permissions_init creates an empty store using allocator.
origin_permissions_init :: proc(allocator := context.allocator) -> Origin_Permissions {
	return Origin_Permissions{entries = make([dynamic]Origin_Grant, 0, 0, allocator), allocator = allocator}
}

// origin_permissions_destroy frees every cloned origin and the entries
// backing array, then zeroes the store. Safe on nil and zero stores.
origin_permissions_destroy :: proc(p: ^Origin_Permissions) {
	if p == nil {
		return
	}
	for entry in p.entries {
		if len(entry.origin) > 0 {
			delete(entry.origin, p.allocator)
		}
	}
	if cap(p.entries) > 0 {
		delete(p.entries)
	}
	p.entries = nil
	p.allocator = {}
}

// origin_is_valid reports whether origin can identify a caller: bounded
// length and no whitespace or control bytes.
@(private, require_results)
origin_is_valid :: proc(origin: string) -> bool {
	// Opaque browser origins share the serialization "null".
	if len(origin) == 0 || len(origin) > 1024 || origin == "null" {
		return false
	}
	for b in transmute([]u8)origin {
		if b <= 0x20 || b == 0x7f {
			return false
		}
	}
	return true
}

// origin_permissions_lookup returns the account granted to origin.
@(require_results)
origin_permissions_lookup :: proc(p: ^Origin_Permissions, origin: string) -> (types.Address, bool) {
	if p == nil {
		return {}, false
	}
	for entry in p.entries {
		if entry.origin == origin {
			return entry.account, true
		}
	}
	return {}, false
}

// origin_permissions_grant records account for origin, replacing any
// previous grant for that origin. The origin string is cloned.
@(require_results)
origin_permissions_grant :: proc(p: ^Origin_Permissions, origin: string, account: types.Address) -> Error {
	if p == nil {
		return Error(Client_Error.Invalid_Params)
	}
	if !origin_is_valid(origin) {
		return Error(Client_Error.Invalid_Params)
	}
	if p.allocator.procedure == nil {
		p.allocator = context.allocator
	}
	for &entry in p.entries {
		if entry.origin == origin {
			entry.account = account
			return nil
		}
	}
	cloned, cerr := clone_string_alloc(origin, p.allocator)
	if cerr != nil {
		return cerr
	}
	if _, aerr := append(&p.entries, Origin_Grant{origin = cloned, account = account}); aerr != nil {
		delete(cloned, p.allocator)
		return Error(Client_Error.Alloc_Failed)
	}
	return nil
}

// origin_permissions_revoke removes the grant for origin, if any.
@(require_results)
origin_permissions_revoke :: proc(p: ^Origin_Permissions, origin: string) -> bool {
	if p == nil {
		return false
	}
	for entry, i in p.entries {
		if entry.origin == origin {
			if len(entry.origin) > 0 {
				delete(entry.origin, p.allocator)
			}
			last := len(p.entries) - 1
			if i != last {
				p.entries[i] = p.entries[last]
			}
			pop(&p.entries)
			return true
		}
	}
	return false
}

@(private, require_results)
clone_string_alloc :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return "", Error(Client_Error.Alloc_Failed)
	}
	copy(out, transmute([]u8)s)
	return string(out), nil
}

// check_caller validates a caller for origin mode: a canonical, valid
// origin and a non-nil permission store are both required.
@(private, require_results)
check_caller :: proc(caller: Wallet_Caller) -> Error {
	if caller.permissions == nil || !origin_is_valid(caller.origin) {
		return unauthorized()
	}
	return nil
}

// require_origin_account checks that caller is granted account.
@(private, require_results)
require_origin_account :: proc(caller: Wallet_Caller, trusted_local: bool, account: types.Address) -> Error {
	if trusted_local {
		return nil
	}
	granted, ok := origin_permissions_lookup(caller.permissions, caller.origin)
	if !ok || granted != account {
		return unauthorized()
	}
	return nil
}

// is_safe_read_method lists passthrough methods allowed without an
// account grant in origin mode: pure chain reads with no signing, no
// submission and no mutable node-side state.
@(private, require_results)
is_safe_read_method :: proc(method: string) -> bool {
	switch method {
	case "eth_blockNumber", "eth_call", "eth_chainId", "eth_estimateGas",
		"eth_feeHistory", "eth_gasPrice", "eth_getBalance", "eth_getBlockByHash",
		"eth_getBlockByNumber", "eth_getBlockTransactionCountByHash",
		"eth_getBlockTransactionCountByNumber", "eth_getCode", "eth_getLogs",
		"eth_getStorageAt", "eth_getTransactionByBlockHashAndIndex",
		"eth_getTransactionByBlockNumberAndIndex", "eth_getTransactionByHash",
		"eth_getTransactionCount", "eth_getTransactionReceipt",
		"eth_getUncleByBlockHashAndIndex", "eth_getUncleByBlockNumberAndIndex",
		"eth_getUncleCountByBlockHash", "eth_getUncleCountByBlockNumber",
		"eth_maxPriorityFeePerGas", "eth_protocolVersion", "eth_syncing":
		return true
	}
	return false
}
