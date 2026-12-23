// Account metadata management and Hedera account-id mapping.
package wallet

import "core:mem"
import "core:strings"

// account_list returns a borrowed slice of the account metadata. It works
// on locked wallets too because the authenticated metadata header is
// readable without the password (integrity is verified on unlock).
account_list :: proc(w: ^Wallet) -> []Account {
	if w == nil {
		return nil
	}
	return w.accounts[:]
}

@(private, require_results)
find_account :: proc(w: ^Wallet, chain: Chain, index: u32) -> (Account_Handle, bool) {
	if w == nil {
		return 0, false
	}
	for acc, i in w.accounts {
		if acc.chain == chain && acc.index == index {
			return i, true
		}
	}
	return 0, false
}

// account_add derives the account address for (chain, index), appends its
// metadata and returns its handle. Requires an unlocked seed-backed wallet.
// Duplicate (chain, index) pairs are .Account_Exists.
@(require_results)
account_add :: proc(
	w: ^Wallet,
	chain: Chain,
	index: u32,
	label: string,
) -> (handle: Account_Handle, err: Error) {
	if w == nil {
		return 0, .Invalid_Account
	}
	if !w.unlocked {
		return 0, .Locked
	}
	if !w.has_seed {
		return 0, .No_Seed
	}
	if index > 0x7FFF_FFFF {
		return 0, .Invalid_Index
	}
	if _, exists := find_account(w, chain, index); exists {
		return 0, .Account_Exists
	}
	secret, derr := derive_secret(w.seed[:], chain, index)
	if derr != .None {
		return 0, derr
	}
	defer mem.zero_explicit(&secret, size_of(secret))
	address, aerr := address_of_secret(chain, &secret, w.allocator)
	if aerr != .None {
		return 0, aerr
	}
	label_copy, lerr := strings.clone(label, w.allocator)
	if lerr != nil {
		delete(address, w.allocator)
		return 0, .Out_Of_Memory
	}
	handle = len(w.accounts)
	_, append_err := append(&w.accounts, Account{
		chain = chain,
		index = index,
		label = label_copy,
		address_string = address,
	})
	if append_err != nil {
		delete(address, w.allocator)
		delete(label_copy, w.allocator)
		return 0, .Out_Of_Memory
	}
	if rerr := refresh_metadata_mac(w); rerr != .None {
		// Roll back the metadata change so the in-memory MAC stays valid.
		ordered_remove(&w.accounts, handle)
		delete(address, w.allocator)
		delete(label_copy, w.allocator)
		return 0, rerr
	}
	return handle, .None
}

// account_remove removes an account and its Hedera account-id mapping (if
// any). Requires an unlocked wallet because the metadata MAC is refreshed.
// Handles of later accounts shift down by one.
@(require_results)
account_remove :: proc(w: ^Wallet, account: Account_Handle) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	if !w.unlocked {
		return .Locked
	}
	if account < 0 || account >= len(w.accounts) {
		return .Invalid_Account
	}
	removed := w.accounts[account]
	// Drop the Hedera mapping for the removed (chain, index), keeping its
	// string alive until the metadata MAC refresh succeeds.
	removed_id: Hedera_Account_Id
	removed_id_index := -1
	for entry, i in w.hedera_ids {
		if entry.chain == removed.chain && entry.index == removed.index {
			removed_id = entry
			removed_id_index = i
			break
		}
	}
	if removed_id_index >= 0 {
		ordered_remove(&w.hedera_ids, removed_id_index)
	}
	ordered_remove(&w.accounts, account)
	if rerr := refresh_metadata_mac(w); rerr != .None {
		// Restore the removed metadata in place so the previous MAC stays valid.
		inject_at(&w.accounts, int(account), removed)
		if removed_id_index >= 0 {
			inject_at(&w.hedera_ids, removed_id_index, removed_id)
		}
		return rerr
	}
	delete(removed.label, w.allocator)
	delete(removed.address_string, w.allocator)
	if removed_id_index >= 0 {
		delete(removed_id.account_id, w.allocator)
	}
	return .None
}

// account_address returns the account's native-format address as a
// borrowed string owned by the wallet:
//   Evm              EIP-55 "0x..." hex
//   Solana           Base58 pubkey
//   Sui              "0x" + 64 lowercase hex
//   Hedera_*         mapped Hedera account id when set, otherwise the raw
//                    public key hex (64 chars Ed25519, 66 chars ECDSA)
@(require_results)
account_address :: proc(w: ^Wallet, account: Account_Handle) -> (string, Error) {
	if w == nil || account < 0 || account >= len(w.accounts) {
		return "", .Invalid_Account
	}
	acc := w.accounts[account]
	switch acc.chain {
	case .Hedera_Ed25519, .Hedera_Ecdsa:
		for entry in w.hedera_ids {
			if entry.chain == acc.chain && entry.index == acc.index {
				return entry.account_id, .None
			}
		}
	case .Evm, .Solana, .Sui:
	}
	return acc.address_string, .None
}

// hedera_id_set sets or replaces the Hedera account-id mapping for a
// Hedera account. Requires an unlocked wallet. The account_id string is
// copied; empty strings and non-Hedera accounts are rejected.
@(require_results)
hedera_id_set :: proc(w: ^Wallet, account: Account_Handle, account_id: string) -> Error {
	if w == nil || account < 0 || account >= len(w.accounts) {
		return .Invalid_Account
	}
	if !w.unlocked {
		return .Locked
	}
	if len(account_id) == 0 || len(account_id) > 128 {
		return .Invalid_Payload
	}
	acc := w.accounts[account]
	switch acc.chain {
	case .Hedera_Ed25519, .Hedera_Ecdsa:
	case .Evm, .Solana, .Sui:
		return .Invalid_Chain
	}
	for &entry in w.hedera_ids {
		if entry.chain == acc.chain && entry.index == acc.index {
			copy_id, cerr := strings.clone(account_id, w.allocator)
			if cerr != nil {
				return .Out_Of_Memory
			}
			old_id := entry.account_id
			entry.account_id = copy_id
			if rerr := refresh_metadata_mac(w); rerr != .None {
				// Restore the previous id so the wallet MAC stays valid.
				entry.account_id = old_id
				delete(copy_id, w.allocator)
				return rerr
			}
			delete(old_id, w.allocator)
			return .None
		}
	}
	copy_id, cerr := strings.clone(account_id, w.allocator)
	if cerr != nil {
		return .Out_Of_Memory
	}
	_, aerr := append(&w.hedera_ids, Hedera_Account_Id{
		chain = acc.chain,
		index = acc.index,
		account_id = copy_id,
	})
	if aerr != nil {
		delete(copy_id, w.allocator)
		return .Out_Of_Memory
	}
	if rerr := refresh_metadata_mac(w); rerr != .None {
		// Remove the just-added mapping on MAC refresh failure.
		ordered_remove(&w.hedera_ids, len(w.hedera_ids) - 1)
		delete(copy_id, w.allocator)
		return rerr
	}
	return .None
}

// hedera_id_get returns the mapped Hedera account id for an account, or
// ("", false) when none is set. The string is borrowed from the wallet.
@(require_results)
hedera_id_get :: proc(w: ^Wallet, account: Account_Handle) -> (string, bool) {
	if w == nil || account < 0 || account >= len(w.accounts) {
		return "", false
	}
	acc := w.accounts[account]
	for entry in w.hedera_ids {
		if entry.chain == acc.chain && entry.index == acc.index {
			return entry.account_id, true
		}
	}
	return "", false
}

