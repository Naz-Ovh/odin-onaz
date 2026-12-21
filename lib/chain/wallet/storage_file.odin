#+build !freestanding
#+build !js
// Persistent wallet file I/O through crypto/vault's native file API.
// Excluded on js/wasm and freestanding targets, where core:os file I/O is
// unavailable; all in-memory wallet APIs remain available there.
package wallet

import vault "onaz:crypto/vault"

// wallet_save serializes the wallet to a versioned OWAL file and writes it
// crash-safely through crypto/vault.save_file. Works locked and unlocked
// because metadata and secret_blob are kept current in memory.
@(require_results)
wallet_save :: proc(w: ^Wallet, path: string) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	out, berr := wallet_to_bytes(w, w.allocator)
	if berr != .None {
		return berr
	}
	defer delete(out, w.allocator)
	if ferr := vault.save_file(path, out); ferr != .None {
		return map_vault_file_error(ferr)
	}
	return .None
}

// wallet_load reads and strictly parses an OWAL file, verifies its SHA-256
// checksum and vault header, and returns a locked wallet with its metadata
// populated. Unlock with wallet_unlock to recover the seed/key and verify
// the secret-keyed metadata MAC. A missing file is .Io_Error; a malformed,
// truncated or tampered file is .Corrupt.
@(require_results)
wallet_load :: proc(path: string, allocator := context.allocator) -> (Wallet, Error) {
	data, lerr := vault.load_file(path, allocator)
	if lerr != .None {
		return {}, .Io_Error
	}
	defer delete(data, allocator)
	return wallet_from_bytes(data, allocator)
}
