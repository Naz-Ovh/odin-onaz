package ens

import "base:runtime"
import "core:strings"
import types "onaz:chain/evm/types"

// Error is the single error enum returned by this package. The
// ENSIP-15 normalization failures (from Invalid_UTF8 on) are also
// reported with label/code point detail by normalize_detailed.
Error :: enum {
	None,
	Empty_Label,
	Label_Too_Long,
	Invalid_Label_Character,
	Invalid_Underscore_Position,
	Invalid_Hyphen_Position,
	Non_Ascii_Unsupported,
	Buffer_Too_Small,
	Alloc_Failed,
	Abi_Error,
	Invalid_Response,
	Null_Client,
	Rpc_Transport_Error,
	Rpc_Server_Error,
	Rpc_Decode_Error,
	Resolver_Not_Found,
	Address_Not_Found,
	Record_Not_Found,
	Name_Not_Found,
	Forward_Mismatch,
	Invalid_UTF8,
	Disallowed_Character,
	Leading_Combining_Mark,
	Combining_Mark_After_Emoji,
	Fenced_Leading,
	Fenced_Trailing,
	Fenced_Adjacent,
	Mixed_Script,
	Whole_Script_Confusable,
	Duplicate_NSM,
	Excessive_NSM,
	Invalid_Query,
	Stale_Response,
}

// ENS registry on Ethereum mainnet (ENSIP-1 / EIP-137). Source:
// https://docs.ens.domains/learn/deployments and alloy-ens ENS_ADDRESS.
ENS_REGISTRY_ADDRESS :: types.Address{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x2e, 0x07, 0x4e, 0xc6,
	0x9a, 0x0d, 0xfb, 0x29, 0x97, 0xba, 0x6c, 0x7d, 0x2e, 0x1e,
}

// UNIVERSAL_RESOLVER_ADDRESS is the ENS Universal Resolver proxy deployed
// on Ethereum mainnet and testnets. Source: ENS docs "Universal Resolver"
// (https://docs.ens.domains/resolvers/universal) and alloy-ens
// UNIVERSAL_RESOLVER_ADDRESS. It is an upgradable proxy owned by ENS DAO.
UNIVERSAL_RESOLVER_ADDRESS :: types.Address{
	0xee, 0xee, 0xee, 0xee, 0x14, 0xd7, 0x18, 0xc2, 0xb4, 0x7d,
	0x99, 0x23, 0xde, 0xab, 0x13, 0x35, 0xe1, 0x44, 0xee, 0xee,
}

// ENS_REVERSE_DOMAIN is the suffix of ENS reverse-resolution names.
ENS_REVERSE_DOMAIN :: "addr.reverse"

// ENS_COIN_TYPE_ETH is the SLIP-0044 coin type for Ethereum in ENSIP-9.
ENS_COIN_TYPE_ETH :: u64(60)

// MAX_LABEL_LEN is the maximum normalized label byte length accepted by
// namehash, labelhash and dns_encode in this package. ENSIP-15 itself
// imposes no label length limit; normalize and beautify accept longer
// labels (the official test vectors include them).
MAX_LABEL_LEN :: 255

// normalize_name is the legacy name for normalize (full ENSIP-15).
// Prefer normalize; this wrapper keeps existing callers working.
@(require_results)
normalize_name :: proc(name: string, allocator := context.allocator) -> (string, Error) {
	return normalize(name, allocator)
}

// namehash computes the EIP-137 / ENSIP-1 namehash of name. Each label
// is normalized with the full ENSIP-15 rules (see normalize) before
// hashing; invalid labels return a clear error. A normalized label
// longer than MAX_LABEL_LEN bytes is rejected with .Label_Too_Long.
// The empty name hashes to the zero node. Normalized labels are
// allocated with context.allocator and released before returning.
@(require_results)
namehash :: proc(name: string) -> (types.Hash, Error) {
	if len(name) == 0 {
		return types.HASH_ZERO, .None
	}
	node := types.HASH_ZERO
	end := len(name)
	combined: [64]u8
	for {
		start := end
		for start > 0 && name[start - 1] != '.' {
			start -= 1
		}
		normalized, lerr := normalized_label_checked(name[start:end], context.allocator)
		if lerr != .None {
			return {}, lerr
		}
		label_hash := types.keccak256(transmute([]u8)normalized)
		delete(normalized, context.allocator)
		copy(combined[:32], node[:])
		copy(combined[32:], label_hash[:])
		node = types.keccak256(combined[:])
		if start == 0 {
			break
		}
		end = start - 1
	}
	return node, .None
}

// labelhash returns keccak256 of one ENSIP-15-normalized label. A
// normalized label longer than MAX_LABEL_LEN bytes is rejected with
// .Label_Too_Long.
@(require_results)
labelhash :: proc(label: string) -> (types.Hash, Error) {
	normalized, err := normalized_label_checked(label, context.allocator)
	if err != .None {
		return {}, err
	}
	defer delete(normalized, context.allocator)
	return types.keccak256(transmute([]u8)normalized), .None
}

// dns_encode normalizes name and encodes it in DNS wire format for the
// ENS Universal Resolver (ENSIP-10): length-prefixed labels followed by
// a zero terminator. The empty name encodes to the single root byte 0.
// A normalized label longer than MAX_LABEL_LEN bytes is rejected with
// .Label_Too_Long. The returned slice is owned by the caller.
@(require_results)
dns_encode :: proc(name: string, allocator := context.allocator) -> ([]u8, Error) {
	if len(name) == 0 {
		out, aerr := make([]u8, 1, allocator)
		if aerr != nil {
			return nil, .Alloc_Failed
		}
		out[0] = 0
		return out, .None
	}
	// First pass: validate every label and size the output exactly.
	total := 1
	start := 0
	for i in 0 ..= len(name) {
		if i != len(name) && name[i] != '.' {
			continue
		}
		normalized, lerr := normalized_label_checked(name[start:i], allocator)
		if lerr != .None {
			return nil, lerr
		}
		total += 1 + len(normalized)
		delete(normalized, allocator)
		start = i + 1
	}
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	pos := 0
	start = 0
	for i in 0 ..= len(name) {
		if i != len(name) && name[i] != '.' {
			continue
		}
		normalized, lerr := normalized_label_checked(name[start:i], allocator)
		if lerr != .None {
			delete(out, allocator)
			return nil, lerr
		}
		out[pos] = u8(len(normalized))
		pos += 1
		copy(out[pos:], transmute([]u8)normalized)
		pos += len(normalized)
		delete(normalized, allocator)
		start = i + 1
	}
	out[pos] = 0
	pos += 1
	if pos != total {
		delete(out, allocator)
		return nil, .Invalid_Response
	}
	return out, .None
}

// normalized_label_checked ENSIP-15-normalizes one label and enforces
// the MAX_LABEL_LEN byte limit used by the hashing/encoding procs.
@(private, require_results)
normalized_label_checked :: proc(label: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(label) == 0 {
		return "", .Empty_Label
	}
	normalized, err := normalize_label(label, allocator)
	if err != .None {
		return "", err
	}
	if len(normalized) > MAX_LABEL_LEN {
		delete(normalized, allocator)
		return "", .Label_Too_Long
	}
	return normalized, .None
}

// clone_string copies a string into allocator; empty input yields "".
@(private, require_results)
clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	out, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	return out, .None
}
