// High-level Hedera HBAR transfer: build a Transaction_Body, sign
// it, wrap it in the outer Transaction, hash it, and the inverse
// inspection/verification paths.
package hedera_core

import "core:crypto/sha2"
import "core:mem"
import pb "onaz:encoding/protobuf"

// Transaction_Hash is the 48-byte SHA-384 transaction hash.
Transaction_Hash :: [48]u8

// copy_account_id deep-copies id's alias (evm_address is inline).
@(private = "package", require_results)
copy_account_id :: proc(id: Account_Id, allocator := context.allocator) -> (Account_Id, Error) {
	out := id
	if len(id.alias) > 0 {
		copied, err := dup_bytes(id.alias, allocator)
		if err != .None {
			return {}, err
		}
		out.alias = copied
	}
	return out, .None
}

// transfer_hbar builds a balanced two-entry CryptoTransfer
// Transaction_Body: from pays tinybars, to receives them. from is
// also the payer in the transaction ID. The valid duration is
// DEFAULT_VALID_DURATION_SECONDS. tinybars must be positive, from
// and to must differ, valid_start must be a valid Timestamp with
// seconds > 0, and memo must fit MAX_MEMO_BYTES.
//
// The returned body owns its allocations (deep copies of the from/to
// aliases and of memo): release it with transaction_body_destroy
// using allocator. The from/to Account_Id values themselves are
// borrowed inputs and are not modified.
@(require_results)
transfer_hbar :: proc(
	from, to: Account_Id,
	tinybars: i64,
	node: Account_Id,
	valid_start: Timestamp,
	fee: u64,
	memo: string,
	allocator := context.allocator,
) -> (Transaction_Body, Error) {
	if tinybars <= 0 {
		return {}, .Invalid_Amount
	}
	if err := account_id_validate(from); err != .None {
		return {}, err
	}
	if err := account_id_validate(to); err != .None {
		return {}, err
	}
	if err := account_id_validate(node); err != .None {
		return {}, err
	}
	if account_id_equal(from, to) {
		return {}, .Invalid_Account_Id
	}
	if valid_start.seconds <= 0 || timestamp_validate(valid_start) != .None {
		return {}, .Invalid_Timestamp
	}
	if len(memo) > MAX_MEMO_BYTES {
		return {}, .Invalid_Memo
	}
	// Each placement gets its own deep copy, so transaction_body_
	// destroy frees every slice exactly once. On any failure the
	// partially built body (owned slots only) is destroyed.
	body: Transaction_Body
	body.has_transaction_id = true
	body.transaction_id.valid_start = valid_start
	body.has_node_account_id = true
	body.transaction_fee = fee
	body.valid_duration = Duration{seconds = DEFAULT_VALID_DURATION_SECONDS}
	body.has_valid_duration = true
	body.has_crypto_transfer = true
	body.crypto_transfer.has_transfers = true
	amounts, aerr := make([]Account_Amount, 2, allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	body.crypto_transfer.transfers.account_amounts = amounts
	payer_copy, ferr := copy_account_id(from, allocator)
	if ferr != .None {
		transaction_body_destroy(&body, allocator)
		return {}, ferr
	}
	body.transaction_id.account = payer_copy
	node_copy, nerr := copy_account_id(node, allocator)
	if nerr != .None {
		transaction_body_destroy(&body, allocator)
		return {}, nerr
	}
	body.node_account_id = node_copy
	memo_copy, merr := dup_string(memo, allocator)
	if merr != .None {
		transaction_body_destroy(&body, allocator)
		return {}, merr
	}
	body.memo = memo_copy
	from_copy, ferr2 := copy_account_id(from, allocator)
	if ferr2 != .None {
		transaction_body_destroy(&body, allocator)
		return {}, ferr2
	}
	body.crypto_transfer.transfers.account_amounts[0] = Account_Amount{
		account_id = from_copy,
		amount = -tinybars,
	}
	to_copy, terr := copy_account_id(to, allocator)
	if terr != .None {
		transaction_body_destroy(&body, allocator)
		return {}, terr
	}
	body.crypto_transfer.transfers.account_amounts[1] = Account_Amount{
		account_id = to_copy,
		amount = tinybars,
	}
	return body, .None
}

// sign_body signs body_bytes with every key in keys and returns an
// owning Signed_Transaction (body_bytes copied, one Signature_Pair
// per key with the full raw public key as pubKeyPrefix). keys must
// be non-empty and no two keys may share a public key. Release the
// result with signed_transaction_destroy.
@(require_results)
sign_body :: proc(body_bytes: []u8, keys: []Key, allocator := context.allocator) -> (Signed_Transaction, Error) {
	if len(body_bytes) == 0 {
		return {}, .Invalid_Protobuf
	}
	if len(keys) == 0 {
		return {}, .Invalid_Key
	}
	stx: Signed_Transaction
	body_copy, berr := dup_bytes(body_bytes, allocator)
	if berr != .None {
		return {}, berr
	}
	stx.body_bytes = body_copy
	pairs, perr := make([]Signature_Pair, len(keys), allocator)
	if perr != nil {
		signed_transaction_destroy(&stx, allocator)
		return {}, .Alloc_Failed
	}
	stx.sig_map.sig_pairs = pairs
	for i in 0 ..< len(keys) {
		pub, kerr := key_public_key(keys[i])
		if kerr != .None {
			signed_transaction_destroy(&stx, allocator)
			return {}, kerr
		}
		pub_buf: [33]u8
		pub_len := public_key_raw_bytes(pub, pub_buf[:])
		for j in 0 ..< i {
			if public_keys_equal(stx.sig_map.sig_pairs[j].pub_key_prefix, pub_buf[:pub_len]) {
				signed_transaction_destroy(&stx, allocator)
				return {}, .Invalid_Key
			}
		}
		sig, serr := key_sign(keys[i], body_bytes)
		if serr != .None {
			signed_transaction_destroy(&stx, allocator)
			return {}, serr
		}
		prefix, derr := dup_bytes(pub_buf[:pub_len], allocator)
		if derr != .None {
			mem.zero_explicit(raw_data(&sig), size_of(sig))
			signed_transaction_destroy(&stx, allocator)
			return {}, derr
		}
		sig_copy, derr2 := dup_bytes(sig[:], allocator)
		mem.zero_explicit(raw_data(&sig), size_of(sig))
		if derr2 != .None {
			delete(prefix, allocator)
			signed_transaction_destroy(&stx, allocator)
			return {}, derr2
		}
		stx.sig_map.sig_pairs[i] = Signature_Pair{
			pub_key_prefix = prefix,
			signature = sig_copy,
			kind = key_kind(keys[i]),
		}
	}
	return stx, .None
}

// public_keys_equal compares two raw public-key byte slices.
@(private = "package", require_results)
public_keys_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// transaction_to_bytes wraps stx in the outer Transaction message
// (signedTransactionBytes, field 5). Caller deletes the result.
@(require_results)
transaction_to_bytes :: proc(stx: Signed_Transaction, allocator := context.allocator) -> ([]u8, Error) {
	inner, err := signed_transaction_to_bytes(stx, allocator)
	if err != .None {
		return nil, err
	}
	defer delete(inner, allocator)
	tx := Transaction{signed_transaction_bytes = inner}
	bytes, terr := transaction_message_to_bytes(tx, allocator)
	if terr != .None {
		return nil, terr
	}
	return bytes, .None
}

// transaction_message_to_bytes is the low-level Transaction message
// encoding to owned bytes (the field-5 wrapper alone).
@(require_results)
transaction_message_to_bytes :: proc(tx: Transaction, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 256, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := transaction_encode(&e, tx); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// transaction_hash returns SHA-384 of the signed transaction bytes.
transaction_hash :: proc(bytes: []u8) -> Transaction_Hash {
	ctx: sha2.Context_512
	sha2.init_384(&ctx)
	sha2.update(&ctx, bytes)
	out: Transaction_Hash
	sha2.final(&ctx, out[:])
	return out
}

// signature_pair_verify verifies pair over body_bytes. It requires
// the full raw public key in pub_key_prefix (32-byte Ed25519 /
// 33-byte ECDSA); a shorter prefix cannot be verified from the map
// alone and returns false.
signature_pair_verify :: proc(pair: Signature_Pair, body_bytes: []u8) -> bool {
	if len(pair.signature) != size_of(Signature) {
		return false
	}
	sig: Signature
	copy(sig[:], pair.signature)
	switch pair.kind {
	case .Ed25519:
		if len(pair.pub_key_prefix) != size_of(Ed25519_Public_Key) {
			return false
		}
		pub: Ed25519_Public_Key
		copy(pub[:], pair.pub_key_prefix)
		return ed25519_verify(pub, body_bytes, sig)
	case .Ecdsa_Secp256k1:
		if len(pair.pub_key_prefix) != size_of(Ecdsa_Public_Key) {
			return false
		}
		pub: Ecdsa_Public_Key
		copy(pub[:], pair.pub_key_prefix)
		return ecdsa_verify(pub, body_bytes, sig)
	}
	return false
}

// signed_transaction_verify reports whether stx has at least one
// signature pair and every pair verifies over stx.body_bytes.
signed_transaction_verify :: proc(stx: Signed_Transaction) -> bool {
	if len(stx.sig_map.sig_pairs) == 0 {
		return false
	}
	for pair in stx.sig_map.sig_pairs {
		if !signature_pair_verify(pair, stx.body_bytes) {
			return false
		}
	}
	return true
}

// transaction_inspect decodes outer transaction bytes into the
// signed transaction and its body, for verification or inspection.
// Both results own their allocations: release the body with
// transaction_body_destroy and the signed transaction with
// signed_transaction_destroy (same allocator).
@(require_results)
transaction_inspect :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Signed_Transaction, Transaction_Body, Error) {
	tx, terr := transaction_from_bytes(data, allocator)
	if terr != .None {
		return {}, {}, terr
	}
	defer transaction_destroy(&tx, allocator)
	stx, serr := signed_transaction_from_bytes(tx.signed_transaction_bytes, allocator)
	if serr != .None {
		return {}, {}, serr
	}
	body, berr := transaction_body_from_bytes(stx.body_bytes, allocator)
	if berr != .None {
		signed_transaction_destroy(&stx, allocator)
		return {}, {}, berr
	}
	return stx, body, .None
}

// transaction_verify reports whether data is a well-formed outer
// Transaction whose every signature verifies over its body.
transaction_verify :: proc(data: []u8, allocator := context.allocator) -> bool {
	stx, body, err := transaction_inspect(data, allocator)
	if err != .None {
		return false
	}
	defer {
		signed_transaction_destroy(&stx, allocator)
		transaction_body_destroy(&body, allocator)
	}
	return signed_transaction_verify(stx)
}
