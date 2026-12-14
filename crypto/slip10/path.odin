// Derivation paths ("m/44'/501'/0'/0'") and the Solana / Sui account
// shortcuts. The path parser deliberately mirrors crypto/bip32's shape
// and rules (same suffixes, same rejects) so the two packages feel like
// one family; the logic is reimplemented here, not shared by import.
package slip10

import "core:mem"

// parse_path parses a derivation path into child indices in out and
// returns how many were written. The path must start with "m" (alone,
// or followed by "/index" components); each index is decimal digits
// (value at most 2^31-1) with an optional hardened suffix ', h or H.
// Anything else - empty components, trailing slashes, signs,
// whitespace, a second suffix, overflow - is .Invalid_Path. If out is
// too small the result is .Buffer_Too_Small.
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

// derive_from_key derives the descendant of key at indices, wiping the
// parent copy at every step. With no indices it returns key unchanged.
@(private = "package", require_results)
derive_from_key :: proc(key: Key, indices: []u32) -> (Key, Error) {
	current := key
	for i in 0 ..< len(indices) {
		next, derr := derive_child(current, indices[i])
		key_wipe(&current)
		if derr != .None {
			return {}, derr
		}
		current = next
	}
	return current, .None
}

// derive_path derives the key at path (e.g. "m/44'/501'/0'/0'") from a
// seed of 16..64 bytes in one call: master_from_seed, then one
// hardened derive_child per component. "m" alone returns the master
// key. A non-hardened component is .Not_Hardened; a malformed path is
// .Invalid_Path; a seed outside 16..64 bytes is .Invalid_Seed_Length.
@(require_results)
derive_path :: proc(seed: []u8, path: string) -> (Key, Error) {
	master, merr := master_from_seed(seed)
	if merr != .None {
		return {}, merr
	}
	if path == "m" {
		return master, .None
	}
	count := slash_count(path)
	if count == 0 {
		// Not "m" (handled above) and no components: let parse_path judge.
		dummy: [1]u32
		_, perr := parse_path(path, dummy[:])
		key_wipe(&master)
		if perr != .None {
			return {}, perr
		}
		return {}, .Invalid_Path
	}
	indices := make([]u32, count, context.temp_allocator)
	if len(indices) == 0 && count > 0 {
		key_wipe(&master)
		return {}, .Crypto_Failed
	}
	defer mem.zero(raw_data(indices), len(indices) * size_of(u32))
	n, perr := parse_path(path, indices)
	if perr != .None {
		key_wipe(&master)
		return {}, perr
	}
	derived, derr := derive_from_key(master, indices[:n])
	key_wipe(&master)
	return derived, derr
}

// account_key derives the key at indices from seed and returns its
// secret and raw public key. Intermediate keys are wiped before
// returning, on success and on failure. The caller owns the secret:
// wipe it with mem.zero_explicit when done.
@(private = "package", require_results)
account_key :: proc(seed: []u8, indices: []u32) -> ([32]u8, [32]u8, Error) {
	master, merr := master_from_seed(seed)
	if merr != .None {
		return {}, {}, merr
	}
	derived, derr := derive_from_key(master, indices)
	key_wipe(&master)
	if derr != .None {
		return {}, {}, derr
	}
	secret := derived.secret
	pub := public_key(derived)
	key_wipe(&derived)
	return secret, pub, .None
}

// solana_account derives the Solana secret and raw public key for
// m/44'/501'/account'/0' from a seed of 16..64 bytes. The account must
// fit the hardened index range (at most 0x7FFF_FFFF), otherwise the
// result is .Invalid_Index. The caller owns the secret: wipe it with
// mem.zero_explicit when done.
@(require_results)
solana_account :: proc(seed: []u8, account: u32) -> ([32]u8, [32]u8, Error) {
	if account > 0x7FFF_FFFF {
		return {}, {}, .Invalid_Index
	}
	steps: [4]u32 = {44 | HARDENED, 501 | HARDENED, account | HARDENED, 0 | HARDENED}
	return account_key(seed, steps[:])
}

// sui_account derives the Sui secret and raw public key for
// m/44'/784'/account'/0'/0' from a seed of 16..64 bytes. The account
// must fit the hardened index range (at most 0x7FFF_FFFF), otherwise
// the result is .Invalid_Index. The caller owns the secret: wipe it
// with mem.zero_explicit when done.
@(require_results)
sui_account :: proc(seed: []u8, account: u32) -> ([32]u8, [32]u8, Error) {
	if account > 0x7FFF_FFFF {
		return {}, {}, .Invalid_Index
	}
	steps: [5]u32 = {44 | HARDENED, 784 | HARDENED, account | HARDENED, 0 | HARDENED, 0 | HARDENED}
	return account_key(seed, steps[:])
}
