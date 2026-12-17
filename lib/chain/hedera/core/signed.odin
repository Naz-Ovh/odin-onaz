// Signature, signed-transaction and outer-transaction types with
// hand-built protobuf encoding.
//
// Proto layout (hashgraph/hedera-protobufs):
//   basic_types.proto          SignaturePair { pubKeyPrefix=1 bytes,
//     oneof signature { contract=2, ed25519=3, RSA_3072=4,
//     ECDSA_384=5, ECDSA_secp256k1=6 } }; SignatureMap
//     { repeated sigPair=1 }
//   transaction_contents.proto SignedTransaction { bodyBytes=1 bytes,
//     sigMap=2 SignatureMap }
//   transaction.proto          Transaction { body=1, sigs=2, sigMap=3,
//     bodyBytes=4 (all deprecated), signedTransactionBytes=5 bytes }
//
// sign_body stores the full raw public key as pubKeyPrefix (32-byte
// Ed25519 / 33-byte compressed ECDSA). Shorter prefixes would save
// wire bytes but are ambiguous for multi-signer transactions and
// cannot be verified from the map alone; verification/inspection
// therefore requires the full key.
package hedera_core

import "core:mem"
import pb "onaz:encoding/protobuf"

// Signature_Pair is a proto SignaturePair restricted to the two
// supported schemes. signature is always 64 bytes on encode.
Signature_Pair :: struct {
	pub_key_prefix: []u8,
	signature:      []u8,
	kind:           Key_Kind,
}

// Signature_Map is a proto SignatureMap.
Signature_Map :: struct {
	sig_pairs: []Signature_Pair,
}

// Signed_Transaction is a proto SignedTransaction. body_bytes is the
// serialized Transaction_Body the signatures sign.
Signed_Transaction :: struct {
	body_bytes: []u8,
	sig_map:    Signature_Map,
}

// Transaction is a proto Transaction carrying only
// signedTransactionBytes (field 5); the deprecated fields are never
// set and are skipped on decode.
Transaction :: struct {
	signed_transaction_bytes: []u8,
}

// signature_pair_destroy frees the slices owned by pair.
signature_pair_destroy :: proc(pair: ^Signature_Pair, allocator := context.allocator) {
	if pair == nil {
		return
	}
	delete(pair.pub_key_prefix, allocator)
	delete(pair.signature, allocator)
	mem.zero(pair, size_of(Signature_Pair))
}

// signature_map_destroy frees every pair in m and the pair slice.
signature_map_destroy :: proc(m: ^Signature_Map, allocator := context.allocator) {
	if m == nil {
		return
	}
	for i in 0 ..< len(m.sig_pairs) {
		signature_pair_destroy(&m.sig_pairs[i], allocator)
	}
	delete(m.sig_pairs, allocator)
	mem.zero(m, size_of(Signature_Map))
}

// signed_transaction_destroy frees body_bytes and the signature map.
signed_transaction_destroy :: proc(stx: ^Signed_Transaction, allocator := context.allocator) {
	if stx == nil {
		return
	}
	delete(stx.body_bytes, allocator)
	signature_map_destroy(&stx.sig_map, allocator)
	mem.zero(stx, size_of(Signed_Transaction))
}

// transaction_destroy frees the signed transaction bytes.
transaction_destroy :: proc(tx: ^Transaction, allocator := context.allocator) {
	if tx == nil {
		return
	}
	delete(tx.signed_transaction_bytes, allocator)
	mem.zero(tx, size_of(Transaction))
}

// signature_pair_validate checks the fixed supported signature shape:
// a 64-byte signature and a prefix no longer than the full raw public
// key of its kind.
@(require_results)
signature_pair_validate :: proc(pair: Signature_Pair) -> Error {
	if len(pair.signature) != size_of(Signature) {
		return .Invalid_Signature
	}
	switch pair.kind {
	case .Ed25519:
		if len(pair.pub_key_prefix) > size_of(Ed25519_Public_Key) {
			return .Invalid_Signature
		}
	case .Ecdsa_Secp256k1:
		if len(pair.pub_key_prefix) > size_of(Ecdsa_Public_Key) {
			return .Invalid_Signature
		}
	}
	return .None
}

// signature_pair_encode appends pair's fields to e.
@(require_results)
signature_pair_encode :: proc(e: ^pb.Encoder, pair: Signature_Pair) -> Error {
	if err := signature_pair_validate(pair); err != .None {
		return err
	}
	if err := pb.put_bytes_field(e, 1, pair.pub_key_prefix); err != .None {
		return map_pb_error(err)
	}
	switch pair.kind {
	case .Ed25519:
		if err := pb.put_bytes(e, 3, pair.signature); err != .None {
			return map_pb_error(err)
		}
	case .Ecdsa_Secp256k1:
		if err := pb.put_bytes(e, 6, pair.signature); err != .None {
			return map_pb_error(err)
		}
	}
	return .None
}

// signature_map_encode appends m's fields to e (repeated sigPair=1).
@(require_results)
signature_map_encode :: proc(e: ^pb.Encoder, m: Signature_Map) -> Error {
	for pair in m.sig_pairs {
		mark, berr := pb.message_begin(e, 1)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := signature_pair_encode(e, pair); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	return .None
}

// signed_transaction_encode appends stx's fields to e.
@(require_results)
signed_transaction_encode :: proc(e: ^pb.Encoder, stx: Signed_Transaction) -> Error {
	if err := pb.put_bytes_field(e, 1, stx.body_bytes); err != .None {
		return map_pb_error(err)
	}
	if len(stx.sig_map.sig_pairs) > 0 {
		mark, berr := pb.message_begin(e, 2)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := signature_map_encode(e, stx.sig_map); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	return .None
}

// transaction_encode appends tx's fields to e. Only
// signedTransactionBytes (field 5) is emitted.
@(require_results)
transaction_encode :: proc(e: ^pb.Encoder, tx: Transaction) -> Error {
	if err := pb.put_bytes_field(e, 5, tx.signed_transaction_bytes); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// signature_pair_to_bytes encodes pair alone; caller deletes it.
@(require_results)
signature_pair_to_bytes :: proc(pair: Signature_Pair, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 96, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := signature_pair_encode(&e, pair); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// signature_map_to_bytes encodes m alone; caller deletes it.
@(require_results)
signature_map_to_bytes :: proc(m: Signature_Map, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 128, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := signature_map_encode(&e, m); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// signed_transaction_to_bytes encodes stx alone; caller deletes it.
@(require_results)
signed_transaction_to_bytes :: proc(stx: Signed_Transaction, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 256, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := signed_transaction_encode(&e, stx); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}
