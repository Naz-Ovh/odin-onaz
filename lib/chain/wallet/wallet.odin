// Multi-chain wallet state for EVM, Solana, Sui and Hedera (Ed25519 and
// ECDSA). Holds only state and secrets: no network, no RPC clients.
//
// A wallet is either backed by a BIP-39 seed (mnemonic wallets) or by a
// single imported 32-byte key. The seed/key is kept in memory only while
// unlocked and is wiped with mem.zero_explicit on lock and destroy. The
// persistent encrypted form lives in crypto/vault's authenticated binary
// blob; account metadata lives in the file's authenticated header (see
// storage.odin and README.md).
package wallet

import "core:mem"
import "core:strings"
import bip39 "onaz:crypto/bip39"
import vault "onaz:crypto/vault"

// Error is the result code of every fallible wallet operation. None is the
// zero value and means success. Secrets never appear in error values.
Error :: enum {
	None,
	Invalid_Password,
	Locked,
	Corrupt,
	Invalid_Chain,
	Invalid_Index,
	Invalid_Mnemonic,
	Invalid_Secret,
	Invalid_Public_Key,
	Invalid_Payload,
	Payload_Mismatch,
	Invalid_Account,
	Account_Exists,
	Account_Not_Found,
	No_Seed,
	Invalid_Params,
	Derivation_Failed,
	Crypto_Failed,
	Io_Error,
	Out_Of_Memory,
}

// Chain identifies a signing scheme and its derivation path:
//   Evm              secp256k1,  m/44'/60'/0'/0/i
//   Solana           Ed25519,    m/44'/501'/i'/0'
//   Sui              Ed25519,    m/44'/784'/i'/0'/0'
//   Hedera_Ed25519   Ed25519,    m/44'/3030'/0'/0'/i'
//   Hedera_Ecdsa     secp256k1,  m/44'/60'/0'/0/i
Chain :: enum u8 {
	Evm,
	Solana,
	Sui,
	Hedera_Ed25519,
	Hedera_Ecdsa,
}

// Account_Handle is an index into the wallet's account list. Handles are
// invalidated by account_remove (later entries shift down).
Account_Handle :: int

// Account is the non-secret metadata for one wallet account.
// address_string is the chain's native address: EIP-55 hex for EVM,
// Base58 for Solana, 0x-hex for Sui, and the raw public key hex for
// Hedera (account_address may substitute a mapped Hedera account id).
Account :: struct {
	chain:          Chain,
	index:          u32,
	label:          string,
	address_string: string,
}

// Hedera_Account_Id maps a Hedera account's (chain, derivation index) to
// its account id string (for example "0.0.1234" or with a HIP-15
// checksum). It is optional metadata stored alongside the account list.
Hedera_Account_Id :: struct {
	chain:      Chain,
	index:      u32,
	account_id: string,
}

// DEFAULT_KDF is the Argon2id cost used for new wallets outside tests and
// examples (64 MiB, 3 passes, 1 lane).
DEFAULT_KDF :: vault.Params{memory_kib = 64 * 1024, passes = 3, parallelism = 1}

// LIGHT_KDF is exclusively for tests and examples.
LIGHT_KDF :: vault.Params{memory_kib = 32, passes = 1, parallelism = 1}

// IMPORTED_LABEL is the default label of the single account created by
// wallet_import_key.
IMPORTED_LABEL :: "Imported"

// Wallet holds the wallet state. Fields are exported so tests (and audit
// tooling) can verify that secret material is zero while locked.
//
// The seed and imported_key fields are populated only while unlocked;
// mem.zero_explicit wipes them on lock and destroy. secret_blob is the
// password-sealed crypto/vault blob containing the seed or imported key;
// it stays in memory so a locked wallet can be unlocked again.
Wallet :: struct {
	unlocked:        bool,
	has_seed:        bool,
	seed:            bip39.Seed,
	has_imported:    bool,
	imported_chain:  Chain,
	imported_key:    [32]u8,
	accounts:        [dynamic]Account,
	hedera_ids:      [dynamic]Hedera_Account_Id,
	secret_blob:     []u8,
	metadata_mac:    [32]u8,
	kdf:             vault.Params,
	allocator:       mem.Allocator,
}

@(private, require_results)
map_bip39_error :: proc(err: bip39.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case:
		return .Invalid_Mnemonic
	}
}

@(private, require_results)
map_vault_open_error :: proc(err: vault.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Invalid_Mac:
		return .Invalid_Password
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Random_Failed:
		return .Crypto_Failed
	case:
		return .Corrupt
	}
}

@(private, require_results)
map_vault_seal_error :: proc(err: vault.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Invalid_Params:
		return .Invalid_Params
	case:
		return .Crypto_Failed
	}
}

@(private, require_results)
map_vault_file_error :: proc(err: vault.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Io_Error:
		return .Io_Error
	case:
		return .Crypto_Failed
	}
}

@(private, require_results)
chain_from_byte :: proc(v: u8) -> (Chain, Error) {
	if v > u8(Chain.Hedera_Ecdsa) {
		return .Evm, .Invalid_Chain
	}
	return Chain(v), .None
}

// wallet_init allocates the wallet's metadata containers.
@(private, require_results)
wallet_init :: proc(allocator: mem.Allocator, params: vault.Params) -> (w: Wallet, err: Error) {
	accounts, aerr := make([dynamic]Account, allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	hedera_ids, herr := make([dynamic]Hedera_Account_Id, allocator)
	if herr != nil {
		delete(accounts)
		return {}, .Out_Of_Memory
	}
	return Wallet{
		accounts = accounts,
		hedera_ids = hedera_ids,
		kdf = params,
		allocator = allocator,
	}, .None
}

// wallet_destroy wipes secrets and frees every wallet-owned allocation.
// Safe on nil and zero values.
wallet_destroy :: proc(w: ^Wallet) {
	if w == nil {
		return
	}
	mem.zero_explicit(&w.seed, size_of(w.seed))
	mem.zero_explicit(&w.imported_key, size_of(w.imported_key))
	alloc := w.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	for acc in w.accounts {
		delete(acc.label, alloc)
		delete(acc.address_string, alloc)
	}
	for entry in w.hedera_ids {
		delete(entry.account_id, alloc)
	}
	delete(w.accounts)
	delete(w.hedera_ids)
	delete(w.secret_blob, alloc)
	mem.zero_explicit(w, size_of(w^))
}

// wallet_create generates a fresh BIP-39 mnemonic, derives its seed with
// an empty passphrase, seals the seed into the vault with password and
// returns an unlocked wallet. The mnemonic string is caller-owned, is the
// only copy available for backup, and must be wiped before deletion:
// mem.zero_explicit(raw_data(mnemonic), len(mnemonic)); delete(mnemonic).
@(require_results)
wallet_create :: proc(
	password: string,
	word_count: bip39.Word_Count,
	allocator := context.allocator,
	params := DEFAULT_KDF,
) -> (w: Wallet, mnemonic: string, err: Error) {
	if !vault_params_valid(params) {
		return {}, "", .Invalid_Params
	}
	phrase, gerr := bip39.generate(word_count, allocator)
	if gerr != .None {
		return {}, "", map_bip39_error(gerr)
	}
	seed, serr := bip39.to_seed(phrase, "")
	defer mem.zero_explicit(&seed, size_of(seed))
	if serr != .None {
		mem.zero_explicit(raw_data(phrase), len(phrase))
		delete(phrase, allocator)
		return {}, "", map_bip39_error(serr)
	}
	w, err = wallet_from_seed(seed, password, allocator, params)
	if err != .None {
		mem.zero_explicit(raw_data(phrase), len(phrase))
		delete(phrase, allocator)
		return {}, "", err
	}
	return w, phrase, .None
}

// wallet_from_seed builds an unlocked seed-backed wallet and seals the seed
// into the vault. The seed is copied into the wallet and the caller still
// owns (and must wipe) its input.
@(private, require_results)
wallet_from_seed :: proc(
	seed: bip39.Seed,
	password: string,
	allocator: mem.Allocator,
	params: vault.Params,
) -> (Wallet, Error) {
	w, ierr := wallet_init(allocator, params)
	if ierr != .None {
		return {}, ierr
	}
	payload: [1 + 64]u8
	defer mem.zero_explicit(&payload, size_of(payload))
	payload[0] = 1 // seed kind
	seed_copy := seed
	defer mem.zero_explicit(&seed_copy, size_of(seed_copy))
	copy(payload[1:], seed_copy[:])
	blob, berr := vault.seal(payload[:], password, params, allocator)
	if berr != .None {
		wallet_destroy(&w)
		return {}, map_vault_seal_error(berr)
	}
	w.secret_blob = blob
	w.kdf = params
	w.has_seed = true
	w.seed = seed
	w.unlocked = true
	if rerr := refresh_metadata_mac(&w); rerr != .None {
		wallet_destroy(&w)
		return {}, rerr
	}
	return w, .None
}

// wallet_import_mnemonic validates phrase and passphrase, derives the
// BIP-39 seed, seals it and returns an unlocked wallet with no accounts.
@(require_results)
wallet_import_mnemonic :: proc(
	phrase: string,
	passphrase: string,
	password: string,
	allocator := context.allocator,
	params := DEFAULT_KDF,
) -> (Wallet, Error) {
	if !vault_params_valid(params) {
		return {}, .Invalid_Params
	}
	seed, serr := bip39.to_seed(phrase, passphrase)
	defer mem.zero_explicit(&seed, size_of(seed))
	if serr != .None {
		return {}, map_bip39_error(serr)
	}
	return wallet_from_seed(seed, password, allocator, params)
}

@(private, require_results)
validate_secret_for_chain :: proc(chain: Chain, secret: ^[32]u8) -> Error {
	switch chain {
	case .Evm, .Hedera_Ecdsa:
		if _, _, err := public_key_of_secret(chain, secret); err != .None {
			return .Invalid_Secret
		}
		return .None
	case .Solana, .Sui, .Hedera_Ed25519:
		return .None
	}
	return .Invalid_Chain
}

// wallet_import_key creates an unlocked single-key wallet with no seed.
// secret is the chain's 32-byte private key (secp256k1 scalar for EVM and
// Hedera ECDSA, Ed25519 seed for the other chains); the caller owns and
// should wipe its copy. The wallet has one account: chain, index 0, label
// IMPORTED_LABEL.
@(require_results)
wallet_import_key :: proc(
	chain: Chain,
	secret: [32]u8,
	password: string,
	allocator := context.allocator,
	params := DEFAULT_KDF,
) -> (Wallet, Error) {
	if !vault_params_valid(params) {
		return {}, .Invalid_Params
	}
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	if err := validate_secret_for_chain(chain, &key); err != .None {
		return {}, err
	}
	address, aerr := address_of_secret(chain, &key, allocator)
	if aerr != .None {
		return {}, aerr
	}
	label, lerr := strings.clone(IMPORTED_LABEL, allocator)
	if lerr != nil {
		delete(address, allocator)
		return {}, .Out_Of_Memory
	}
	w, ierr := wallet_init(allocator, params)
	if ierr != .None {
		delete(address, allocator)
		delete(label, allocator)
		return {}, ierr
	}
	payload: [1 + 1 + 32]u8
	defer mem.zero_explicit(&payload, size_of(payload))
	payload[0] = 2 // imported key kind
	payload[1] = u8(chain)
	copy(payload[2:], key[:])
	blob, berr := vault.seal(payload[:], password, params, allocator)
	if berr != .None {
		delete(address, allocator)
		delete(label, allocator)
		wallet_destroy(&w)
		return {}, map_vault_seal_error(berr)
	}
	w.secret_blob = blob
	w.kdf = params
	w.has_seed = false
	w.has_imported = true
	w.imported_chain = chain
	w.imported_key = key
	w.unlocked = true
	_, append_err := append(&w.accounts, Account{
		chain = chain,
		index = 0,
		label = label,
		address_string = address,
	})
	if append_err != nil {
		delete(address, allocator)
		delete(label, allocator)
		wallet_destroy(&w)
		return {}, .Out_Of_Memory
	}
	if rerr := refresh_metadata_mac(&w); rerr != .None {
		wallet_destroy(&w)
		return {}, rerr
	}
	return w, .None
}

// wallet_unlock decrypts the vault blob with password, verifies the
// metadata MAC against the recovered secret and populates the plaintext
// seed/key. Wrong password returns .Invalid_Password; a structurally valid
// but tampered file returns .Corrupt.
@(require_results)
wallet_unlock :: proc(w: ^Wallet, password: string) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	plain, perr := vault.open(w.secret_blob, password, w.allocator)
	if perr != .None {
		return map_vault_open_error(perr)
	}
	defer {
		mem.zero_explicit(raw_data(plain), len(plain))
		delete(plain, w.allocator)
	}
	kind := Secret_Kind.Seed
	seed: bip39.Seed
	imported_chain: Chain
	imported_key: [32]u8
	has_seed := false
	has_imported := false
	defer {
		mem.zero_explicit(&seed, size_of(seed))
		mem.zero_explicit(&imported_key, size_of(imported_key))
	}
	serr := parse_secret_payload(
		plain,
		&kind,
		&seed,
		&imported_chain,
		&imported_key,
	)
	if serr != .None {
		return .Corrupt
	}
	secret_bytes: []u8
	switch kind {
	case .Seed:
		has_seed = true
		secret_bytes = seed[:]
	case .Imported_Key:
		has_imported = true
		secret_bytes = imported_key[:]
	}
	if merr := verify_metadata_mac(w, secret_bytes); merr != .None {
		return merr
	}
	w.seed = seed
	w.imported_key = imported_key
	w.imported_chain = imported_chain
	w.has_seed = has_seed
	w.has_imported = has_imported
	w.unlocked = true
	return .None
}

// wallet_lock wipes the plaintext seed and imported key and marks the
// wallet locked. Non-secret metadata and the encrypted vault blob remain.
wallet_lock :: proc(w: ^Wallet) {
	if w == nil {
		return
	}
	mem.zero_explicit(&w.seed, size_of(w.seed))
	mem.zero_explicit(&w.imported_key, size_of(w.imported_key))
	w.unlocked = false
}

// wallet_change_password re-seals the vault blob with new_password after
// authenticating old_password. Works both locked and unlocked; the KDF
// parameters recorded in the current blob are reused. Wrong old password
// returns .Invalid_Password.
@(require_results)
wallet_change_password :: proc(w: ^Wallet, old_password, new_password: string) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	plain, perr := vault.open(w.secret_blob, old_password, w.allocator)
	if perr != .None {
		return map_vault_open_error(perr)
	}
	defer {
		mem.zero_explicit(raw_data(plain), len(plain))
		delete(plain, w.allocator)
	}
	kind := Secret_Kind.Seed
	seed: bip39.Seed
	imported_chain: Chain
	imported_key: [32]u8
	defer {
		mem.zero_explicit(&seed, size_of(seed))
		mem.zero_explicit(&imported_key, size_of(imported_key))
	}
	if serr := parse_secret_payload(plain, &kind, &seed, &imported_chain, &imported_key); serr != .None {
		return .Corrupt
	}
	secret_bytes: []u8
	switch kind {
	case .Seed:
		secret_bytes = seed[:]
	case .Imported_Key:
		secret_bytes = imported_key[:]
	}
	if merr := verify_metadata_mac(w, secret_bytes); merr != .None {
		return merr
	}
	params := w.kdf
	header, herr := vault.header_parse(w.secret_blob)
	if herr != .None {
		return .Corrupt
	}
	params = header.params
	new_blob, berr := vault.seal(plain, new_password, params, w.allocator)
	if berr != .None {
		return map_vault_seal_error(berr)
	}
	metadata, serr := metadata_serialize(w, w.allocator)
	if serr != .None {
		delete(new_blob, w.allocator)
		return serr
	}
	defer delete(metadata, w.allocator)
	new_mac, merr := metadata_mac_compute(secret_bytes, metadata, new_blob)
	if merr != .None {
		delete(new_blob, w.allocator)
		return merr
	}
	delete(w.secret_blob, w.allocator)
	w.secret_blob = new_blob
	w.metadata_mac = new_mac
	w.kdf = params
	return .None
}

// wallet_unlocked reports whether secret material is currently in memory.
wallet_unlocked :: proc(w: ^Wallet) -> bool {
	return w != nil && w.unlocked
}

// wallet_bound_chain reports whether the wallet has a secret for chain.
wallet_has_chain :: proc(w: ^Wallet, chain: Chain) -> bool {
	if w == nil {
		return false
	}
	if w.has_seed {
		return true
	}
	return w.has_imported && w.imported_chain == chain
}

@(private, require_results)
secret_for_account :: proc(
	w: ^Wallet,
	account: Account_Handle,
	secret: ^[32]u8,
) -> (chain: Chain, err: Error) {
	if w == nil {
		return .Evm, .Invalid_Account
	}
	if !w.unlocked {
		return .Evm, .Locked
	}
	if account < 0 || account >= len(w.accounts) {
		return .Evm, .Invalid_Account
	}
	acc := w.accounts[account]
	if w.has_seed {
		derived, derr := derive_secret(w.seed[:], acc.chain, acc.index)
		defer mem.zero_explicit(&derived, size_of(derived))
		if derr != .None {
			return acc.chain, derr
		}
		secret^ = derived
		return acc.chain, .None
	}
	if w.has_imported {
		if acc.chain != w.imported_chain || acc.index != 0 {
			return acc.chain, .No_Seed
		}
		secret^ = w.imported_key
		return acc.chain, .None
	}
	return acc.chain, .No_Seed
}

// sign_message signs msg for the selected account using the chain's rule:
// EVM EIP-191 personal_sign, Solana raw Ed25519, Sui personal-message
// intent (BCS vector<u8>, scope 3, base64 serialized signature), and Hedera
// raw Ed25519 or keccak256-prehashed ECDSA. Every derived secret is wiped
// immediately after signing; the unlocked seed stays the only long-lived
// secret. Release a Sui signature with message_signature_destroy.
@(require_results)
sign_message :: proc(
	w: ^Wallet,
	account: Account_Handle,
	msg: []u8,
	allocator := context.allocator,
) -> (Message_Signature, Error) {
	if w == nil {
		return nil, .Invalid_Account
	}
	if !w.unlocked {
		return nil, .Locked
	}
	secret: [32]u8
	defer mem.zero_explicit(&secret, size_of(secret))
	chain, serr := secret_for_account(w, account, &secret)
	if serr != .None {
		return nil, serr
	}
	return sign_message_secret(chain, &secret, msg, allocator)
}

// sign_transaction signs a chain payload with the selected account and
// dispatches to the chain package:
//   Evm_Tx                tx.Tx -> RLP-encoded signed transaction bytes
//   Solana_Tx             Transaction -> wire-format signed transaction
//   Solana_Message        Versioned_Message -> 64-byte signature
//   Sui_Transaction_Data  bytes -> base64 Sui serialized signature
//   Hedera_Body           TransactionBody bytes -> outer Transaction bytes
// The payload must match the account chain or .Payload_Mismatch is
// returned. Release the result with signed_transaction_destroy.
@(require_results)
sign_transaction :: proc(
	w: ^Wallet,
	account: Account_Handle,
	payload: Tx_Payload,
	allocator := context.allocator,
) -> (Signed_Transaction, Error) {
	if w == nil {
		return nil, .Invalid_Account
	}
	if !w.unlocked {
		return nil, .Locked
	}
	secret: [32]u8
	defer mem.zero_explicit(&secret, size_of(secret))
	chain, serr := secret_for_account(w, account, &secret)
	if serr != .None {
		return nil, serr
	}
	return sign_transaction_secret(chain, &secret, payload, allocator)
}

@(private, require_results)
vault_params_valid :: proc(params: vault.Params) -> bool {
	return params.parallelism > 0 &&
		params.parallelism <= vault.MAX_ARGON_PARALLELISM &&
		params.passes > 0 &&
		params.passes <= vault.MAX_ARGON_PASSES &&
		params.memory_kib >= 8 * params.parallelism &&
		params.memory_kib <= vault.MAX_ARGON_MEMORY_KIB
}
