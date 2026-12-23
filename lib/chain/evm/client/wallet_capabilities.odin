package client

import "base:runtime"
import "core:encoding/json"
import "core:slice"
import "core:strconv"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Opt-in typed EIP-5792 wallet_getCapabilities request/result helpers.
//
// Request encoding requires an explicit nonzero address and explicit unique
// nonzero chain filters. Result decoding bounds raw size, nesting, chains and
// capabilities before trusting provider JSON. Canonical chain keys, duplicate
// normalized keys, sorted overlaps and atomic status are strict; unknown
// capabilities are accepted as arbitrary JSON values and only their sorted
// names are retained in shared owned storage. Repeated global/per-chain
// capabilities are tolerated only when identical; conflicts are rejected.

WALLET_GET_CAPABILITIES_METHOD :: "wallet_getCapabilities"

WALLET_CAPABILITIES_MAX_RESULT_BYTES :: 64 * 1024
WALLET_CAPABILITIES_MAX_JSON_DEPTH :: 32
WALLET_CAPABILITIES_MAX_CHAINS :: 64
WALLET_CAPABILITIES_MAX_CAPABILITIES :: 64
WALLET_CAPABILITIES_MAX_CHAIN_FILTERS :: 64

Wallet_Capabilities_Request :: struct {
	address:   types.Address,
	chain_ids: []u64,
}

Wallet_Capability_Atomic :: enum u8 {
	Absent,
	Supported,
	Ready,
	Unsupported,
}

Wallet_Capability_Set :: struct {
	atomic:  Wallet_Capability_Atomic,
	unknown: []string,
}

Wallet_Chain_Capabilities :: struct {
	chain_id:     u64,
	capabilities: Wallet_Capability_Set,
}

Wallet_Capabilities_Result :: struct {
	global:     Wallet_Capability_Set,
	chains:     []Wallet_Chain_Capabilities,
	names:      []string,
	name_bytes: []u8,
}

@(private, require_results)
wc_invalid :: proc() -> Error {
	return Error(Client_Error.Invalid_Params)
}

@(private, require_results)
wc_validate_request :: proc(req: Wallet_Capabilities_Request) -> Error {
	if types.address_is_zero(req.address) || len(req.chain_ids) == 0 ||
		len(req.chain_ids) > WALLET_CAPABILITIES_MAX_CHAIN_FILTERS {
		return wc_invalid()
	}
	for chain_id, i in req.chain_ids {
		if chain_id == 0 {
			return wc_invalid()
		}
		for j in 0 ..< i {
			if req.chain_ids[j] == chain_id {
				return wc_invalid()
			}
		}
	}
	return nil
}

@(private, require_results)
wc_hex_digits_len :: proc(v: u64) -> int {
	n := 1
	x := v
	for x >= 16 {
		x >>= 4
		n += 1
	}
	return n
}

@(private, require_results)
wc_params_length :: proc(req: Wallet_Capabilities_Request) -> (int, Error) {
	limit := u64(max(int))
	total := u64(49)
	for chain_id, i in req.chain_ids {
		if i > 0 {
			if total > limit - 1 {
				return 0, wc_invalid()
			}
			total += 1
		}
		elem := u64(4 + wc_hex_digits_len(chain_id))
		if total > limit - elem {
			return 0, wc_invalid()
		}
		total += elem
	}
	if total > limit {
		return 0, wc_invalid()
	}
	return int(total), nil
}

// wallet_get_capabilities_params_json encodes explicit EIP-5792
// wallet_getCapabilities params: [address, [chainId...]]. The returned string
// is owned by the caller and released with delete(params, allocator).
@(require_results)
wallet_get_capabilities_params_json :: proc(
	req: Wallet_Capabilities_Request,
	allocator := context.allocator,
) -> (string, Error) {
	if verr := wc_validate_request(req); verr != nil {
		return "", verr
	}
	total, lerr := wc_params_length(req)
	if lerr != nil {
		return "", lerr
	}
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return "", Error(Client_Error.Alloc_Failed)
	}
	pos := 0
	out[pos] = '['
	pos += 1
	out[pos] = '"'
	pos += 1
	out[pos] = '0'
	pos += 1
	out[pos] = 'x'
	pos += 1
	address := req.address
	if _, herr := types.hex_encode_buf(address[:], out[pos:pos + 40]); herr != .None {
		delete(out, allocator)
		return "", wc_invalid()
	}
	pos += 40
	out[pos] = '"'
	pos += 1
	out[pos] = ','
	pos += 1
	out[pos] = '['
	pos += 1
	hex_buf: [24]u8
	for chain_id, i in req.chain_ids {
		if i > 0 {
			out[pos] = ','
			pos += 1
		}
		out[pos] = '"'
		pos += 1
		out[pos] = '0'
		pos += 1
		out[pos] = 'x'
		pos += 1
		hex, _ := strconv.write_uint(hex_buf[:], chain_id, 16)
		for j in 0 ..< len(hex) {
			out[pos + j] = hex[j]
		}
		pos += len(hex)
		out[pos] = '"'
		pos += 1
	}
	out[pos] = ']'
	pos += 1
	out[pos] = ']'
	pos += 1
	return string(out), nil
}

// wallet_capabilities_result_destroy releases shared name storage, the chain
// slice and any allocator-owned result data, then zeroes result. Safe on nil
// and zero results. Names/name_bytes are internal storage; callers must not
// mutate them.
wallet_capabilities_result_destroy :: proc(
	result: ^Wallet_Capabilities_Result,
	allocator := context.allocator,
) {
	if result == nil {
		return
	}
	if len(result.names) > 0 {
		delete(result.names, allocator)
	}
	if len(result.name_bytes) > 0 {
		delete(result.name_bytes, allocator)
	}
	if len(result.chains) > 0 {
		delete(result.chains, allocator)
	}
	result^ = {}
}

@(private, require_results)
wc_json_depth_ok :: proc(raw: string, limit: int) -> bool {
	depth := 0
	in_string := false
	escaped := false
	for i in 0 ..< len(raw) {
		c := raw[i]
		if in_string {
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		switch c {
		case '"':
			in_string = true
		case '{', '[':
			depth += 1
			if depth > limit {
				return false
			}
		case '}', ']':
			if depth > 0 {
				depth -= 1
			}
		}
	}
	return true
}

@(private, require_results)
wc_result_bounds_ok :: proc(raw: string) -> bool {
	if len(raw) == 0 || len(raw) > WALLET_CAPABILITIES_MAX_RESULT_BYTES {
		return false
	}
	return wc_json_depth_ok(raw, WALLET_CAPABILITIES_MAX_JSON_DEPTH)
}

@(private, require_results)
wc_parse_atomic :: proc(v: json.Value) -> (Wallet_Capability_Atomic, Error) {
	obj, ok := v.(json.Object)
	if !ok || len(obj) != 1 {
		return .Absent, wc_invalid()
	}
	status_v, has_status := obj["status"]
	if !has_status {
		return .Absent, wc_invalid()
	}
	status, sok := status_v.(json.String)
	if !sok {
		return .Absent, wc_invalid()
	}
	switch string(status) {
	case "supported":
		return .Supported, nil
	case "ready":
		return .Ready, nil
	case "unsupported":
		return .Unsupported, nil
	}
	return .Absent, wc_invalid()
}

@(private, require_results)
wc_object_counts :: proc(obj: json.Object) -> (count: int, bytes: int, err: Error) {
	if len(obj) > WALLET_CAPABILITIES_MAX_CAPABILITIES {
		return 0, 0, wc_invalid()
	}
	if atomic_v, has := obj["atomic"]; has {
		if _, aerr := wc_parse_atomic(atomic_v); aerr != nil {
			return 0, 0, aerr
		}
	}
	for key in obj {
		if key == "atomic" {
			continue
		}
		if len(key) == 0 || len(key) > max(int) - bytes {
			return 0, 0, wc_invalid()
		}
		count += 1
		bytes += len(key)
	}
	return count, bytes, nil
}

@(private, require_results)
wc_fill_set :: proc(
	obj: json.Object,
	result: ^Wallet_Capabilities_Result,
	names_pos: ^int,
	bytes_pos: ^int,
) -> (Wallet_Capability_Set, Error) {
	out := Wallet_Capability_Set{atomic = .Absent}
	has_atomic := false
	if atomic_v, has := obj["atomic"]; has {
		status, serr := wc_parse_atomic(atomic_v)
		if serr != nil {
			return {}, serr
		}
		out.atomic = status
		has_atomic = true
	}
	count := len(obj)
	if has_atomic {
		count -= 1
	}
	if count == 0 {
		return out, nil
	}
	start := names_pos^
	if start < 0 || start > len(result.names) || count > len(result.names) - start {
		return {}, wc_invalid()
	}
	names := result.names[start:start + count]
	cursor := bytes_pos^
	if cursor < 0 || cursor > len(result.name_bytes) {
		return {}, wc_invalid()
	}
	filled := 0
	for key in obj {
		if key == "atomic" {
			continue
		}
		if len(key) == 0 || len(key) > len(result.name_bytes) - cursor {
			return {}, wc_invalid()
		}
		copy(result.name_bytes[cursor:cursor + len(key)], transmute([]u8)key)
		names[filled] = string(result.name_bytes[cursor:cursor + len(key)])
		cursor += len(key)
		filled += 1
	}
	if filled != count {
		return {}, wc_invalid()
	}
	slice.sort(names)
	names_pos^ = start + count
	bytes_pos^ = cursor
	out.unknown = names
	return out, nil
}

@(private, require_results)
wc_parse_chain_key :: proc(key: string) -> (u64, Error) {
	if len(key) < 3 || key[0] != '0' || key[1] != 'x' {
		return 0, wc_invalid()
	}
	digits := key[2:]
	if len(digits) > 1 && digits[0] == '0' {
		return 0, wc_invalid()
	}
	value, qerr := rpc.parse_quantity_u64(key)
	if qerr != nil {
		return 0, wc_invalid()
	}
	return value, nil
}

@(private, require_results)
wc_chain_less :: proc(a, b: Wallet_Chain_Capabilities) -> bool {
	return a.chain_id < b.chain_id
}

@(private, require_results)
wc_chain_index :: proc(chains: []Wallet_Chain_Capabilities, chain_id: u64) -> (int, bool) {
	lo := 0
	hi := len(chains)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if chains[mid].chain_id < chain_id {
			lo = mid + 1
		} else if chains[mid].chain_id > chain_id {
			hi = mid
		} else {
			return mid, true
		}
	}
	return 0, false
}

@(private, require_results)
wc_json_equal :: proc(a, b: json.Value) -> bool {
	switch av in a {
	case json.Null:
		_, ok := b.(json.Null)
		return ok
	case json.Boolean:
		bv, ok := b.(json.Boolean)
		return ok && av == bv
	case json.String:
		bv, ok := b.(json.String)
		return ok && string(av) == string(bv)
	case json.Integer:
		bv, ok := b.(json.Integer)
		return ok && av == bv
	case json.Float:
		bv, ok := b.(json.Float)
		return ok && av == bv
	case json.Array:
		bv, ok := b.(json.Array)
		if !ok || len(av) != len(bv) {
			return false
		}
		for i in 0 ..< len(av) {
			if !wc_json_equal(av[i], bv[i]) {
				return false
			}
		}
		return true
	case json.Object:
		bv, ok := b.(json.Object)
		if !ok || len(av) != len(bv) {
			return false
		}
		for key, value in av {
			other, has := bv[key]
			if !has || !wc_json_equal(value, other) {
				return false
			}
		}
		return true
	}
	return false
}

@(private, require_results)
wc_global_conflict :: proc(
	global_obj, chain_obj: json.Object,
	global_set, chain_set: Wallet_Capability_Set,
) -> bool {
	if global_set.atomic != .Absent && chain_set.atomic != .Absent &&
		global_set.atomic != chain_set.atomic {
		return true
	}
	gi := 0
	ci := 0
	for gi < len(global_set.unknown) && ci < len(chain_set.unknown) {
		gn := global_set.unknown[gi]
		cn := chain_set.unknown[ci]
		if gn < cn {
			gi += 1
		} else if gn > cn {
			ci += 1
		} else {
			gv, gok := global_obj[gn]
			cv, cok := chain_obj[cn]
			if !gok || !cok || !wc_json_equal(gv, cv) {
				return true
			}
			gi += 1
			ci += 1
		}
	}
	return false
}

@(private, require_results)
wc_parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, Error) {
	root, jerr := json.parse_string(raw, .JSON, true, allocator)
	if jerr != nil {
		if jerr == .Out_Of_Memory || jerr == .Invalid_Allocator {
			return nil, Error(Client_Error.Alloc_Failed)
		}
		return nil, wc_invalid()
	}
	return root, nil
}

@(private, require_results)
wc_prepare_result :: proc(
	obj: json.Object,
	result: ^Wallet_Capabilities_Result,
	allocator: runtime.Allocator,
) -> (has_global: bool, global_obj: json.Object, total_names: int, total_bytes: int, err: Error) {
	if global_v, has := obj["0x0"]; has {
		gobj, gok := global_v.(json.Object)
		if !gok {
			return false, global_obj, 0, 0, wc_invalid()
		}
		count, bytes, cerr := wc_object_counts(gobj)
		if cerr != nil {
			return false, global_obj, 0, 0, cerr
		}
		global_obj = gobj
		has_global = true
		total_names = count
		total_bytes = bytes
	}
	entry_count := len(obj)
	if has_global {
		entry_count -= 1
	}
	if entry_count > WALLET_CAPABILITIES_MAX_CHAINS {
		return false, global_obj, 0, 0, wc_invalid()
	}
	if entry_count > 0 {
		chains, aerr := make([]Wallet_Chain_Capabilities, entry_count, allocator)
		if aerr != nil {
			return false, global_obj, 0, 0, Error(Client_Error.Alloc_Failed)
		}
		result.chains = chains
	}
	idx := 0
	for key, val in obj {
		if key == "0x0" {
			continue
		}
		chain_id, kerr := wc_parse_chain_key(key)
		if kerr != nil {
			return false, global_obj, 0, 0, kerr
		}
		chain_obj, cok := val.(json.Object)
		if !cok {
			return false, global_obj, 0, 0, wc_invalid()
		}
		count, bytes, cerr := wc_object_counts(chain_obj)
		if cerr != nil {
			return false, global_obj, 0, 0, cerr
		}
		if count > max(int) - total_names || bytes > max(int) - total_bytes {
			return false, global_obj, 0, 0, wc_invalid()
		}
		total_names += count
		total_bytes += bytes
		if idx >= len(result.chains) {
			return false, global_obj, 0, 0, wc_invalid()
		}
		result.chains[idx].chain_id = chain_id
		idx += 1
	}
	if idx != len(result.chains) {
		return false, global_obj, 0, 0, wc_invalid()
	}
	slice.sort_by(result.chains, wc_chain_less)
	for i in 1 ..< len(result.chains) {
		if result.chains[i - 1].chain_id == result.chains[i].chain_id {
			return false, global_obj, 0, 0, wc_invalid()
		}
	}
	if total_names > 0 {
		names, aerr := make([]string, total_names, allocator)
		if aerr != nil {
			return false, global_obj, 0, 0, Error(Client_Error.Alloc_Failed)
		}
		result.names = names
	}
	if total_bytes > 0 {
		bytes, aerr := make([]u8, total_bytes, allocator)
		if aerr != nil {
			return false, global_obj, 0, 0, Error(Client_Error.Alloc_Failed)
		}
		result.name_bytes = bytes
	}
	return has_global, global_obj, total_names, total_bytes, nil
}

@(private, require_results)
wc_fill_result_sets :: proc(
	obj: json.Object,
	result: ^Wallet_Capabilities_Result,
	has_global: bool,
	global_obj: json.Object,
	total_names: int,
	total_bytes: int,
) -> Error {
	names_pos := 0
	bytes_pos := 0
	if has_global {
		global_set, gerr := wc_fill_set(global_obj, result, &names_pos, &bytes_pos)
		if gerr != nil {
			return gerr
		}
		result.global = global_set
	}
	for key, val in obj {
		if key == "0x0" {
			continue
		}
		chain_id, kerr := wc_parse_chain_key(key)
		if kerr != nil {
			return kerr
		}
		chain_index, found := wc_chain_index(result.chains, chain_id)
		if !found {
			return wc_invalid()
		}
		chain_obj, cok := val.(json.Object)
		if !cok {
			return wc_invalid()
		}
		chain_set, serr := wc_fill_set(chain_obj, result, &names_pos, &bytes_pos)
		if serr != nil {
			return serr
		}
		if has_global && wc_global_conflict(global_obj, chain_obj, result.global, chain_set) {
			return wc_invalid()
		}
		result.chains[chain_index].capabilities = chain_set
	}
	if names_pos != total_names || bytes_pos != total_bytes {
		return wc_invalid()
	}
	return nil
}

// wallet_get_capabilities_result strictly decodes an EIP-5792
// wallet_getCapabilities result object. Raw size, JSON nesting, chain/count
// limits, canonical keys, normalized duplicate keys/capabilities and atomic
// status are checked. "0x0" holds global capabilities; identical global and
// per-chain duplicates are tolerated, conflicting values are rejected.
@(require_results)
wallet_get_capabilities_result :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Wallet_Capabilities_Result, Error) {
	if !wc_result_bounds_ok(raw) {
		return {}, wc_invalid()
	}
	root, perr := wc_parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := root.(json.Object)
	if !ok {
		return {}, wc_invalid()
	}
	result: Wallet_Capabilities_Result
	keep := false
	defer if !keep {
		wallet_capabilities_result_destroy(&result, allocator)
	}
	has_global, global_obj, total_names, total_bytes, prep_err := wc_prepare_result(
		obj, &result, allocator,
	)
	if prep_err != nil {
		return {}, prep_err
	}
	if fill_err := wc_fill_result_sets(
		obj, &result, has_global, global_obj, total_names, total_bytes,
	); fill_err != nil {
		return {}, fill_err
	}
	keep = true
	return result, nil
}

// wallet_capabilities_atomic_for_chain resolves a chain's atomic status,
// applying the global "0x0" capability only when the chain omits atomic.
@(require_results)
wallet_capabilities_atomic_for_chain :: proc(
	result: ^Wallet_Capabilities_Result,
	chain_id: u64,
) -> Wallet_Capability_Atomic {
	if result == nil {
		return .Absent
	}
	if chain_id != 0 {
		for chain in result.chains {
			if chain.chain_id == chain_id {
				if chain.capabilities.atomic != .Absent {
					return chain.capabilities.atomic
				}
				return result.global.atomic
			}
		}
	}
	return result.global.atomic
}

// wallet_capabilities_has reports whether a capability name is available
// globally or for chain_id, including the resolved atomic capability.
@(require_results)
wallet_capabilities_has :: proc(
	result: ^Wallet_Capabilities_Result,
	chain_id: u64,
	name: string,
) -> bool {
	if result == nil || len(name) == 0 {
		return false
	}
	if name == "atomic" {
		status := wallet_capabilities_atomic_for_chain(result, chain_id)
		return status == .Supported || status == .Ready
	}
	if chain_id != 0 {
		for chain in result.chains {
			if chain.chain_id == chain_id {
				for existing in chain.capabilities.unknown {
					if existing == name {
						return true
					}
				}
				break
			}
		}
	}
	for existing in result.global.unknown {
		if existing == name {
			return true
		}
	}
	return false
}
