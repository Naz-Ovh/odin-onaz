// Hedera keys, account IDs and hand-built transfer transactions over
// onaz:encoding/protobuf, the Hedera equivalent of chain/evm/{types,
// tx,signer}.
//
// Field numbers come from hashgraph/hedera-protobufs (Apache-2.0):
// services/basic_types.proto (AccountID, TransactionID, AccountAmount,
// TransferList, Key, SignaturePair, SignatureMap), services/
// timestamp.proto, services/duration.proto, services/
// crypto_transfer.proto (CryptoTransferTransactionBody), services/
// transaction.proto (Transaction, TransactionBody; cryptoTransfer = 14)
// and services/transaction_contents.proto (SignedTransaction). Each
// message below cites its .proto file and field layout.
//
// Signing semantics follow the Hedera Rust/Java/Go SDKs: Ed25519 is
// pure EdDSA over the message bytes; ECDSA secp256k1 signs
// keccak256(message) and yields a 64-byte r||s signature. A
// Transaction's hash is SHA-384 of its signedTransactionBytes.
package hedera_core

import "core:mem"
import pb "onaz:encoding/protobuf"

// MAINNET_LEDGER_ID is the HIP-15 ledger ID of mainnet (0x00), as
// the one-byte Ledger_Id string the checksum procs accept.
MAINNET_LEDGER_ID :: "\x00"

// TESTNET_LEDGER_ID is the HIP-15 ledger ID of testnet (0x01).
TESTNET_LEDGER_ID :: "\x01"

// PREVIEWNET_LEDGER_ID is the HIP-15 ledger ID of previewnet (0x02).
PREVIEWNET_LEDGER_ID :: "\x02"

// TINYBARS_PER_HBAR is the number of tinybars in one hbar (10^-8).
TINYBARS_PER_HBAR :: 100_000_000

// DEFAULT_VALID_DURATION_SECONDS is the TransactionBody valid duration
// used by transfer_hbar when the caller does not supply one, matching
// the SDK default of 120 seconds.
DEFAULT_VALID_DURATION_SECONDS :: i64(120)

// MAX_MEMO_BYTES is the maximum encoded length of a transaction memo
// (transaction.maxMemoUtf8Bytes, default 100) in transaction.proto.
MAX_MEMO_BYTES :: 100

// DER prefix of an Ed25519 private key: hex
// 302e020100300506032b657004220420 (PKCS#8, OID 1.3.101.112).
ED25519_DER_PRIVATE_PREFIX :: [16]u8 {
	0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
}

// DER prefix of an Ed25519 public key: hex 302a300506032b6570032100
// (SubjectPublicKeyInfo, OID 1.3.101.112).
ED25519_DER_PUBLIC_PREFIX :: [12]u8 {
	0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
}

// DER prefix of an ECDSA secp256k1 private key: hex
// 3030020100300706052b8104000a04220420 (PKCS#8, OID 1.3.132.0.10).
ECDSA_DER_PRIVATE_PREFIX :: [18]u8 {
	0x30, 0x30, 0x02, 0x01, 0x00, 0x30, 0x07, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x0a, 0x04, 0x22,
	0x04, 0x20,
}

// DER prefix of an ECDSA secp256k1 public key: hex
// 302d300706052b8104000a032200 followed by the 33-byte compressed key.
ECDSA_DER_PUBLIC_PREFIX :: [14]u8 {
	0x30, 0x2d, 0x30, 0x07, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x0a, 0x03, 0x22, 0x00,
}

// Total DER sizes: prefix plus raw key bytes.
ED25519_DER_PRIVATE_SIZE :: 48
ED25519_DER_PUBLIC_SIZE :: 44
ECDSA_DER_PRIVATE_SIZE :: 50
ECDSA_DER_PUBLIC_SIZE :: 47

// Error is the result code of every fallible operation in this package.
// None (the zero value) means success, so a zero-initialised Error is
// valid.
Error :: enum {
	None,
	Invalid_Account_Id,
	Invalid_Checksum,
	Invalid_Format,
	Invalid_Timestamp,
	Invalid_Duration,
	Invalid_Memo,
	Invalid_Amount,
	Invalid_Der,
	Invalid_Key,
	Invalid_Hex,
	Invalid_Index,
	Invalid_Mnemonic,
	Derivation_Failed,
	Invalid_Signature,
	Invalid_Protobuf,
	Crypto_Failed,
	Alloc_Failed,
	Overflow,
}

// map_pb_error folds an onaz:encoding/protobuf error into this
// package's Error, preserving allocation failure.
@(private = "package", require_results)
map_pb_error :: proc(err: pb.Error) -> Error {
	if err == .None {
		return .None
	}
	if err == .Alloc_Failed {
		return .Alloc_Failed
	}
	return .Invalid_Protobuf
}

// dup_bytes copies src into a fresh allocator-owned slice.
@(private = "package", require_results)
dup_bytes :: proc(src: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, .None
	}
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

// wipe_bytes zeroes a byte slice in place with mem.zero_explicit.
wipe_bytes :: proc(data: []u8) {
	if len(data) > 0 {
		mem.zero_explicit(raw_data(data), len(data))
	}
}
