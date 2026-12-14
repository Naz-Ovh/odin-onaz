package ens

import "base:runtime"
import "core:strings"
import types "onaz:chain/evm/types"

// Error is the single error enum returned by this package.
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

// MAX_LABEL_LEN is the DNS wire-format label limit used by ENS names.
MAX_LABEL_LEN :: 255

// normalize_name lowercases and validates an ASCII ENS name and returns
// an owned string (release with delete(result, allocator)).
//
// Normalization scope: this package implements the ASCII subset of
// ENSIP-15. Bytes 0x80..0xFF are rejected with .Non_Ascii_Unsupported;
// full ENSIP-15 requires the Unicode normalisation/confusable tables and
// is intentionally not bundled here. ASCII labels accept [a-z0-9$-],
// uppercase A-Z is lowercased, '_' is allowed only as a leading prefix,
// and the 3rd and 4th characters may not both be '-'. The empty name is
// valid and normalizes to "".
@(require_results)
normalize_name :: proc(name: string, allocator := context.allocator) -> (string, Error) {
	if len(name) == 0 {
		return "", .None
	}
	out, aerr := make([]u8, len(name), allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out, allocator)
	}
	start := 0
	for i in 0 ..= len(name) {
		if i != len(name) && name[i] != '.' {
			continue
		}
		label := name[start:i]
		_, lerr := normalize_label_into(label, out[start:i])
		if lerr != .None {
			return "", lerr
		}
		if i < len(name) {
			out[i] = '.'
		}
		start = i + 1
	}
	ok = true
	return string(out), .None
}

// namehash computes the EIP-137 / ENSIP-1 namehash of name. Each label is
// normalized with the ASCII ENSIP-15 rules (see normalize_name) before
// hashing; invalid labels return a clear error. The empty name hashes to
// the zero node. Zero allocation.
@(require_results)
namehash :: proc(name: string) -> (types.Hash, Error) {
	if len(name) == 0 {
		return types.HASH_ZERO, .None
	}
	node := types.HASH_ZERO
	end := len(name)
	label_buf: [MAX_LABEL_LEN]u8
	combined: [64]u8
	for {
		start := end
		for start > 0 && name[start - 1] != '.' {
			start -= 1
		}
		n, lerr := normalize_label_into(name[start:end], label_buf[:])
		if lerr != .None {
			return {}, lerr
		}
		label_hash := types.keccak256(label_buf[:n])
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

// labelhash returns keccak256 of one normalized ASCII label.
@(require_results)
labelhash :: proc(label: string) -> (types.Hash, Error) {
	label_buf: [MAX_LABEL_LEN]u8
	n, lerr := normalize_label_into(label, label_buf[:])
	if lerr != .None {
		return {}, lerr
	}
	return types.keccak256(label_buf[:n]), .None
}

// dns_encode normalizes name and encodes it in DNS wire format for the
// ENS Universal Resolver (ENSIP-10): length-prefixed labels followed by
// a zero terminator. The empty name encodes to the single root byte 0.
// The returned slice is owned by the caller.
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
	start := 0
	tmp: [MAX_LABEL_LEN]u8
	for i in 0 ..= len(name) {
		if i != len(name) && name[i] != '.' {
			continue
		}
		_, lerr := normalize_label_into(name[start:i], tmp[:])
		if lerr != .None {
			return nil, lerr
		}
		start = i + 1
	}
	total := len(name) + 2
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
		n, lerr := normalize_label_into(name[start:i], tmp[:])
		if lerr != .None {
			delete(out, allocator)
			return nil, lerr
		}
		out[pos] = u8(n)
		pos += 1
		copy(out[pos:pos + n], tmp[:n])
		pos += n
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

@(private, require_results)
normalize_label_into :: proc(label: string, dst: []u8) -> (int, Error) {
	if len(label) == 0 {
		return 0, .Empty_Label
	}
	if len(label) > MAX_LABEL_LEN {
		return 0, .Label_Too_Long
	}
	if len(dst) < len(label) {
		return 0, .Buffer_Too_Small
	}
	seen_non_underscore := false
	for i in 0 ..< len(label) {
		c := label[i]
		out: u8
		switch {
		case c >= 'A' && c <= 'Z':
			out = c - 'A' + 'a'
		case c >= 'a' && c <= 'z':
			out = c
		case c >= '0' && c <= '9':
			out = c
		case c == '$' || c == '-':
			out = c
		case c == '_':
			if seen_non_underscore {
				return 0, .Invalid_Underscore_Position
			}
			out = c
		case c >= 0x80:
			return 0, .Non_Ascii_Unsupported
		case:
			return 0, .Invalid_Label_Character
		}
		if out != '_' {
			seen_non_underscore = true
		}
		dst[i] = out
	}
	if len(label) >= 4 && dst[2] == '-' && dst[3] == '-' {
		return 0, .Invalid_Hyphen_Position
	}
	return len(label), .None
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
