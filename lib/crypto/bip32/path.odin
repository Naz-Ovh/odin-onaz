// Derivation paths ("m/44'/60'/0'/0/0") and the EVM account shortcut.
package bip32

import secp "onaz:crypto/secp256k1"

import "core:mem"

// parse_path parses a BIP-32 path into child indices in out and returns
// how many were written. The path must start with "m" (alone, or followed
// by "/index" components); each index is decimal digits (value at most
// 2^31-1) with an optional hardened suffix ', h or H. Anything else -
// empty components, trailing slashes, signs, whitespace, a second suffix,
// overflow - is .Invalid_Path. If out is too small the result is
// .Buffer_Too_Small.
@(require_results)
parse_path :: proc(path: string, out: []u32) -> (n: int, err: Error) {
	if len(path) == 0 || path[0] != 'm' {
		return 0, .Invalid_Path
	}
	if len(path) == 1 {
		return 0, .None
	}
	if path[1] != '/' {
		return 0, .Invalid_Path
	}
	if len(path) == 2 {
		return 0, .Invalid_Path
	}
	pos := 2
	count := 0
	for pos < len(path) {
		value: u32 = 0
		digits := 0
		for pos < len(path) && path[pos] >= '0' && path[pos] <= '9' {
			digit := u32(path[pos] - '0')
			if value > (0x7FFF_FFFF - digit) / 10 {
				return 0, .Invalid_Path
			}
			value = value * 10 + digit
			digits += 1
			pos += 1
		}
		if digits == 0 {
			return 0, .Invalid_Path
		}
		hardened := false
		if pos < len(path) && (path[pos] == '\'' || path[pos] == 'h' || path[pos] == 'H') {
			hardened = true
			pos += 1
		}
		if count >= len(out) {
			return count, .Buffer_Too_Small
		}
		if hardened {
			value |= HARDENED
		}
		out[count] = value
		count += 1
		if pos < len(path) {
			if path[pos] != '/' {
				return 0, .Invalid_Path
			}
			pos += 1
			if pos >= len(path) {
				return 0, .Invalid_Path
			}
		}
	}
	return count, .None
}

// slash_count returns the number of '/' separators in path. For a path
// starting with "m/", that equals the number of components; derive_path
// sizes its temp index buffer by it and lets parse_path validate fully.
@(private = "package", require_results)
slash_count :: proc "contextless" (path: string) -> int {
	count := 0
	for i in 0 ..< len(path) {
		if path[i] == '/' {
			count += 1
		}
	}
	return count
}

// derive_path derives the descendant of key named by path
// (e.g. "m/44'/60'/0'/0/0"). "m" alone returns key unchanged. A hardened
// component under a public key is .Hardened_From_Public; a path longer
// than the remaining depth is .Depth_Overflow.
@(require_results)
derive_path :: proc(ctx: ^secp.Context, key: Extended_Key, path: string) -> (Extended_Key, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	if path == "m" {
		return key, .None
	}
	count := slash_count(path)
	if count == 0 {
		// Not "m" (handled above) and no components: let parse_path judge.
		dummy: [1]u32
		_, perr := parse_path(path, dummy[:])
		if perr != .None {
			return {}, perr
		}
		return {}, .Invalid_Path
	}
	indices := make([]u32, count, context.temp_allocator)
	if len(indices) == 0 && count > 0 {
		return {}, .Crypto_Failed
	}
	defer mem.zero(raw_data(indices), len(indices) * size_of(u32))
	n, perr := parse_path(path, indices)
	if perr != .None {
		return {}, perr
	}
	current := key
	for i in 0 ..< n {
		next, derr := derive_child(ctx, current, indices[i])
		if derr != .None {
			if current.is_private {
				key_wipe(&current)
			}
			return {}, derr
		}
		if current.is_private {
			key_wipe(&current)
		}
		current = next
	}
	return current, .None
}

// evm_account_key derives the EVM secret key for
// m/44'/60'/0'/0/index from a BIP-39-style seed (16..64 bytes for this
// package) and returns the 32-byte secret. The caller owns the secret:
// wipe it with mem.zero_explicit when done. Intermediate keys are wiped
// before returning, on success and on failure.
@(require_results)
evm_account_key :: proc(ctx: ^secp.Context, seed: []u8, index: u32) -> ([32]u8, Error) {
	if ctx == nil {
		return {}, .Crypto_Failed
	}
	current, err := master_from_seed(ctx, seed)
	if err != .None {
		return {}, err
	}
	steps: [5]u32 = {44 | HARDENED, 60 | HARDENED, 0 | HARDENED, 0, index}
	for step in steps {
		next, derr := derive_child(ctx, current, step)
		key_wipe(&current)
		if derr != .None {
			return {}, derr
		}
		current = next
	}
	secret := secret_of(current)
	key_wipe(&current)
	return secret, .None
}
