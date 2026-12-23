// Signing dispatch and per-chain low-level signing procs.
package wallet

import "core:mem"
import types "onaz:chain/evm/types"
import evm_tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"
import signer "onaz:chain/evm/signer"
import solana "onaz:chain/solana/core"
import sui "onaz:chain/sui/core"
import hedera "onaz:chain/hedera/core"

// Message_Signature is the native signature of one chain's message-signing
// rule:
//   Evm    types.Signature (EIP-191 personal_sign, low-S recoverable)
//   Solana solana.Signature (raw Ed25519 over msg)
//   Sui    string (base64 serialized signature, personal-message intent)
//   Hedera hedera.Signature (raw Ed25519 or keccak256-prehashed ECDSA)
// Release the Sui string with message_signature_destroy.
Message_Signature :: union {
	types.Signature,
	solana.Signature,
	string,
	hedera.Signature,
}

// Evm_Signed_Tx is RLP-encoded signed EVM transaction bytes.
Evm_Signed_Tx :: struct {
	bytes: []u8,
}

// Solana_Signed_Tx is wire-format signed Solana transaction bytes, or the
// 64-byte signature when signing a Versioned_Message payload.
Solana_Signed_Tx :: struct {
	bytes: []u8,
}

// Sui_Tx_Signature is the base64 serialized Sui signature over
// TransactionData bytes.
Sui_Tx_Signature :: struct {
	signature: string,
}

// Hedera_Signed_Tx is the outer protobuf Transaction bytes.
Hedera_Signed_Tx :: struct {
	bytes: []u8,
}

// Signed_Transaction is the result of sign_transaction, tagged by variant.
Signed_Transaction :: union {
	Evm_Signed_Tx,
	Solana_Signed_Tx,
	Sui_Tx_Signature,
	Hedera_Signed_Tx,
}

// Sui_Transaction_Data wraps BCS TransactionData bytes for Tx_Payload.
Sui_Transaction_Data :: struct {
	bytes: []u8,
}

// Hedera_Body wraps protobuf TransactionBody bytes for Tx_Payload.
Hedera_Body :: struct {
	bytes: []u8,
}

// Tx_Payload is the chain transaction input accepted by sign_transaction.
// Slices are borrowed from the caller. The active variant must match the
// account's chain.
Tx_Payload :: union {
	evm_tx.Tx,
	solana.Transaction,
	solana.Versioned_Message,
	Sui_Transaction_Data,
	Hedera_Body,
}

@(private, require_results)
map_tx_error :: proc(err: evm_tx.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Alloc_Failed:
		return .Out_Of_Memory
	case:
		return .Crypto_Failed
	}
}

@(private, require_results)
map_solana_error :: proc(err: solana.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Alloc_Failed:
		return .Out_Of_Memory
	case .Invalid_Keypair, .Crypto_Failed:
		return .Crypto_Failed
	case:
		return .Invalid_Payload
	}
}

@(private, require_results)
map_sui_error :: proc(err: sui.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Alloc_Failed, .Bcs_Alloc_Failed:
		return .Out_Of_Memory
	case .Crypto_Failed, .Invalid_Derivation, .Invalid_Mnemonic:
		return .Crypto_Failed
	case:
		return .Invalid_Payload
	}
}

@(private, require_results)
map_hedera_error :: proc(err: hedera.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Alloc_Failed:
		return .Out_Of_Memory
	case .Crypto_Failed:
		return .Crypto_Failed
	case .Invalid_Key:
		return .Invalid_Secret
	case:
		return .Invalid_Payload
	}
}

@(private, require_results)
map_signer_error :: proc(err: signer.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Invalid_Secret, .Secp_Invalid_Secret_Key:
		return .Invalid_Secret
	case .Vault_Out_Of_Memory, .Bip39_Out_Of_Memory, .Tx_Alloc_Failed, .Eip712_Alloc_Failed:
		return .Out_Of_Memory
	case:
		return .Crypto_Failed
	}
}

// sign_message_evm signs msg with EIP-191 personal_sign and returns the
// low-S recoverable signature. secret stays borrowed.
@(require_results)
sign_message_evm :: proc(secret: ^[32]u8, msg: []u8) -> (types.Signature, Error) {
	local, lerr := signer.from_secret(secret^)
	if lerr != .None {
		return {}, map_signer_error(lerr)
	}
	defer signer.local_destroy(&local)
	hash := eip712.personal_sign_hash(msg)
	sig, serr := signer.sign_digest_recoverable(&local.ctx, local.secret, hash)
	if serr != .None {
		return {}, map_signer_error(serr)
	}
	return sig, .None
}

// sign_message_solana signs msg with raw Ed25519. secret stays borrowed.
@(require_results)
sign_message_solana :: proc(secret: ^[32]u8, msg: []u8) -> (solana.Signature, Error) {
	kp, kerr := solana.keypair_from_seed(secret[:])
	if kerr != .None {
		return {}, map_solana_error(kerr)
	}
	defer solana.keypair_destroy(&kp)
	sig, serr := solana.sign_message(&kp, msg)
	if serr != .None {
		return {}, map_solana_error(serr)
	}
	return sig, .None
}

// sign_message_sui signs msg with the Sui personal-message intent and
// returns the base64 serialized signature (caller owns the string).
@(require_results)
sign_message_sui :: proc(
	secret: ^[32]u8,
	msg: []u8,
	allocator := context.allocator,
) -> (string, Error) {
	kp, kerr := sui.keypair_from_seed(secret^)
	if kerr != .None {
		return "", map_sui_error(kerr)
	}
	defer sui.keypair_wipe(&kp)
	sig, serr := sui.sign_personal_message(kp, msg, allocator)
	if serr != .None {
		return "", map_sui_error(serr)
	}
	return sig, .None
}

// sign_message_hedera_ed25519 signs msg with raw Ed25519.
@(require_results)
sign_message_hedera_ed25519 :: proc(secret: ^[32]u8, msg: []u8) -> (hedera.Signature, Error) {
	ed := hedera.ed25519_key_from_seed(secret^)
	defer mem.zero_explicit(&ed, size_of(ed))
	return hedera.ed25519_sign(ed, msg), .None
}

// sign_message_hedera_ecdsa signs msg with secp256k1 over keccak256(msg),
// as Hedera ECDSA requires.
@(require_results)
sign_message_hedera_ecdsa :: proc(secret: ^[32]u8, msg: []u8) -> (hedera.Signature, Error) {
	ek, kerr := hedera.ecdsa_key_from_secret(secret^)
	if kerr != .None {
		return {}, map_hedera_error(kerr)
	}
	defer mem.zero_explicit(&ek, size_of(ek))
	sig, serr := hedera.ecdsa_sign(ek, msg)
	if serr != .None {
		return {}, map_hedera_error(serr)
	}
	return sig, .None
}

// sign_message_secret dispatches message signing by chain with a borrowed
// secret pointer and returns a tagged native signature.
@(private, require_results)
sign_message_secret :: proc(
	chain: Chain,
	secret: ^[32]u8,
	msg: []u8,
	allocator := context.allocator,
) -> (Message_Signature, Error) {
	switch chain {
	case .Evm:
		sig, err := sign_message_evm(secret, msg)
		if err != .None {
			return nil, err
		}
		return Message_Signature(sig), .None
	case .Solana:
		sig, err := sign_message_solana(secret, msg)
		if err != .None {
			return nil, err
		}
		return Message_Signature(sig), .None
	case .Sui:
		sig, err := sign_message_sui(secret, msg, allocator)
		if err != .None {
			return nil, err
		}
		return Message_Signature(sig), .None
	case .Hedera_Ed25519:
		sig, err := sign_message_hedera_ed25519(secret, msg)
		if err != .None {
			return nil, err
		}
		return Message_Signature(sig), .None
	case .Hedera_Ecdsa:
		sig, err := sign_message_hedera_ecdsa(secret, msg)
		if err != .None {
			return nil, err
		}
		return Message_Signature(sig), .None
	}
	return nil, .Invalid_Chain
}

// sign_message_with_secret dispatches message signing by chain and returns
// a tagged native signature.
@(require_results)
sign_message_with_secret :: proc(
	chain: Chain,
	secret: [32]u8,
	msg: []u8,
	allocator := context.allocator,
) -> (Message_Signature, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	return sign_message_secret(chain, &key, msg, allocator)
}

// sign_transaction_evm signs an EVM transaction envelope and returns its
// RLP-encoded signed bytes (caller owns the slice).
@(require_results)
sign_transaction_evm :: proc(
	secret: ^[32]u8,
	t: evm_tx.Tx,
	allocator := context.allocator,
) -> ([]u8, Error) {
	local, lerr := signer.from_secret(secret^)
	if lerr != .None {
		return nil, map_signer_error(lerr)
	}
	defer signer.local_destroy(&local)
	signed, serr := evm_tx.tx_sign(&local.ctx, t, local.secret, allocator)
	if serr != .None {
		return nil, map_tx_error(serr)
	}
	raw, eerr := evm_tx.signed_tx_encode(signed, allocator)
	if eerr != .None {
		return nil, map_tx_error(eerr)
	}
	return raw, .None
}

// sign_transaction_solana signs a Solana transaction with the keypair and
// returns the serialized wire transaction. The input transaction is not
// mutated.
@(require_results)
sign_transaction_solana :: proc(
	secret: ^[32]u8,
	t: solana.Transaction,
	allocator := context.allocator,
) -> ([]u8, Error) {
	kp, kerr := solana.keypair_from_seed(secret[:])
	if kerr != .None {
		return nil, map_solana_error(kerr)
	}
	defer solana.keypair_destroy(&kp)
	if len(t.signatures) == 0 {
		return nil, .Invalid_Payload
	}
	sigs, aerr := make([]solana.Signature, len(t.signatures), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(sigs, allocator)
	copy_tx := t
	copy_tx.signatures = sigs
	keypairs := [1]solana.Keypair{kp}
	serr := solana.transaction_sign(&copy_tx, keypairs[:], allocator)
	solana.keypair_destroy(&keypairs[0])
	if serr != .None {
		return nil, map_solana_error(serr)
	}
	raw, rerr := solana.transaction_serialize(copy_tx, allocator)
	if rerr != .None {
		return nil, map_solana_error(rerr)
	}
	return raw, .None
}

// sign_solana_message signs the serialized bytes of a legacy or v0 message
// and returns the 64-byte signature (caller owns the slice).
@(require_results)
sign_solana_message :: proc(
	secret: ^[32]u8,
	msg: solana.Versioned_Message,
	allocator := context.allocator,
) -> ([]u8, Error) {
	kp, kerr := solana.keypair_from_seed(secret[:])
	if kerr != .None {
		return nil, map_solana_error(kerr)
	}
	defer solana.keypair_destroy(&kp)
	raw_msg, merr := solana.message_serialize_versioned(msg, allocator)
	if merr != .None {
		return nil, map_solana_error(merr)
	}
	defer delete(raw_msg, allocator)
	sig, serr := solana.sign_message(&kp, raw_msg)
	if serr != .None {
		return nil, map_solana_error(serr)
	}
	out, aerr := make([]u8, solana.SIGNATURE_BYTES, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	raw_sig := ([solana.SIGNATURE_BYTES]u8)(sig)
	copy(out, raw_sig[:])
	return out, .None
}

// sign_transaction_sui signs Sui TransactionData bytes (scope 0) and
// returns the base64 serialized signature (caller owns the string).
@(require_results)
sign_transaction_sui :: proc(
	secret: ^[32]u8,
	tx_bytes: []u8,
	allocator := context.allocator,
) -> (string, Error) {
	kp, kerr := sui.keypair_from_seed(secret^)
	if kerr != .None {
		return "", map_sui_error(kerr)
	}
	defer sui.keypair_wipe(&kp)
	sig, serr := sui.sign_transaction(kp, tx_bytes, allocator)
	if serr != .None {
		return "", map_sui_error(serr)
	}
	return sig, .None
}

// sign_transaction_hedera signs a Hedera TransactionBody with the chain's
// key scheme (chain must be Hedera_Ed25519 or Hedera_Ecdsa) and returns
// the outer protobuf Transaction bytes (caller owns the slice).
@(require_results)
sign_transaction_hedera :: proc(
	chain: Chain,
	secret: ^[32]u8,
	body: []u8,
	allocator := context.allocator,
) -> ([]u8, Error) {
	keys: [1]hedera.Key
	defer hedera.key_wipe(&keys[0])
	switch chain {
	case .Hedera_Ed25519:
		keys[0] = hedera.key_from_ed25519_seed(secret^)
	case .Hedera_Ecdsa:
		ek, kerr := hedera.key_from_ecdsa_secret(secret^)
		if kerr != .None {
			return nil, map_hedera_error(kerr)
		}
		keys[0] = ek
		hedera.key_wipe(&ek)
	case .Evm, .Solana, .Sui:
		return nil, .Invalid_Chain
	}
	stx, serr := hedera.sign_body(body, keys[:], allocator)
	if serr != .None {
		return nil, map_hedera_error(serr)
	}
	defer hedera.signed_transaction_destroy(&stx, allocator)
	raw, terr := hedera.transaction_to_bytes(stx, allocator)
	if terr != .None {
		return nil, map_hedera_error(terr)
	}
	return raw, .None
}

// sign_transaction_secret dispatches a Tx_Payload with a borrowed secret
// pointer. The payload variant must match chain.
@(private, require_results)
sign_transaction_secret :: proc(
	chain: Chain,
	secret: ^[32]u8,
	payload: Tx_Payload,
	allocator := context.allocator,
) -> (Signed_Transaction, Error) {
	switch chain {
	case .Evm:
		t, ok := payload.(evm_tx.Tx)
		if !ok {
			return nil, .Payload_Mismatch
		}
		raw, err := sign_transaction_evm(secret, t, allocator)
		if err != .None {
			return nil, err
		}
		return Signed_Transaction(Evm_Signed_Tx{bytes = raw}), .None
	case .Solana:
		switch v in payload {
		case solana.Transaction:
			raw, err := sign_transaction_solana(secret, v, allocator)
			if err != .None {
				return nil, err
			}
			return Signed_Transaction(Solana_Signed_Tx{bytes = raw}), .None
		case solana.Versioned_Message:
			raw, err := sign_solana_message(secret, v, allocator)
			if err != .None {
				return nil, err
			}
			return Signed_Transaction(Solana_Signed_Tx{bytes = raw}), .None
		case evm_tx.Tx, Sui_Transaction_Data, Hedera_Body:
			return nil, .Payload_Mismatch
		}
	case .Sui:
		v, ok := payload.(Sui_Transaction_Data)
		if !ok {
			return nil, .Payload_Mismatch
		}
		sig, err := sign_transaction_sui(secret, v.bytes, allocator)
		if err != .None {
			return nil, err
		}
		return Signed_Transaction(Sui_Tx_Signature{signature = sig}), .None
	case .Hedera_Ed25519, .Hedera_Ecdsa:
		v, ok := payload.(Hedera_Body)
		if !ok {
			return nil, .Payload_Mismatch
		}
		raw, err := sign_transaction_hedera(chain, secret, v.bytes, allocator)
		if err != .None {
			return nil, err
		}
		return Signed_Transaction(Hedera_Signed_Tx{bytes = raw}), .None
	}
	return nil, .Invalid_Chain
}

// sign_transaction_with_secret dispatches a Tx_Payload to the chain
// package. The payload variant must match chain.
@(require_results)
sign_transaction_with_secret :: proc(
	chain: Chain,
	secret: [32]u8,
	payload: Tx_Payload,
	allocator := context.allocator,
) -> (Signed_Transaction, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	return sign_transaction_secret(chain, &key, payload, allocator)
}

// message_signature_destroy frees the Sui base64 string, if any, and
// clears the union. Safe on nil.
message_signature_destroy :: proc(sig: ^Message_Signature, allocator := context.allocator) {
	if sig == nil {
		return
	}
	switch &v in sig^ {
	case types.Signature, solana.Signature, hedera.Signature:
		_ = v
	case string:
		delete(v, allocator)
	}
	mem.zero_explicit(sig, size_of(sig^))
}

// signed_transaction_destroy frees the bytes/string owned by the union and
// clears it. Safe on nil.
signed_transaction_destroy :: proc(tx: ^Signed_Transaction, allocator := context.allocator) {
	if tx == nil {
		return
	}
	switch &v in tx^ {
	case Evm_Signed_Tx:
		delete(v.bytes, allocator)
	case Solana_Signed_Tx:
		delete(v.bytes, allocator)
	case Sui_Tx_Signature:
		delete(v.signature, allocator)
	case Hedera_Signed_Tx:
		delete(v.bytes, allocator)
	}
	mem.zero_explicit(tx, size_of(tx^))
}
