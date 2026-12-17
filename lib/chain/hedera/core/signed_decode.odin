// Protobuf decoding for Signature_Pair, Signature_Map,
// Signed_Transaction and Transaction (mirror of signed.odin).
// *_from_bytes outputs own their allocations; errors free the
// partial value. Deprecated Transaction fields (1-4) and unsupported
// SignaturePair oneof variants are skipped; a pair with no supported
// signature is .Invalid_Signature.
package hedera_core

import pb "onaz:encoding/protobuf"

// signature_pair_decode reads a Signature_Pair from cursor d.
@(require_results)
signature_pair_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Signature_Pair, Error) {
	pair := Signature_Pair{kind = .Ed25519}
	seen_sig := false
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			signature_pair_destroy(&pair, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			raw, err := pb.get_bytes(d)
			if err != .None {
				signature_pair_destroy(&pair, allocator)
				return {}, map_pb_error(err)
			}
			copied, derr := dup_bytes(raw, allocator)
			if derr != .None {
				signature_pair_destroy(&pair, allocator)
				return {}, derr
			}
			delete(pair.pub_key_prefix, allocator)
			pair.pub_key_prefix = copied
		case 3, 6:
			raw, err := pb.get_bytes(d)
			if err != .None {
				signature_pair_destroy(&pair, allocator)
				return {}, map_pb_error(err)
			}
			copied, derr := dup_bytes(raw, allocator)
			if derr != .None {
				signature_pair_destroy(&pair, allocator)
				return {}, derr
			}
			delete(pair.signature, allocator)
			pair.signature = copied
			pair.kind = .Ed25519 if field == 3 else .Ecdsa_Secp256k1
			seen_sig = true
		case:
			if err := pb.skip(d); err != .None {
				signature_pair_destroy(&pair, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	if !seen_sig {
		signature_pair_destroy(&pair, allocator)
		return {}, .Invalid_Signature
	}
	if err := signature_pair_validate(pair); err != .None {
		signature_pair_destroy(&pair, allocator)
		return {}, err
	}
	return pair, .None
}

// signature_map_decode reads a Signature_Map from cursor d.
@(require_results)
signature_map_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Signature_Map, Error) {
	m: Signature_Map
	dyn: [dynamic]Signature_Pair
	dyn.allocator = allocator
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			signature_map_destroy(&m, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				signature_map_destroy(&m, allocator)
				return {}, map_pb_error(serr)
			}
			pair, derr := signature_pair_decode(&sub, allocator)
			if derr != .None {
				signature_map_destroy(&m, allocator)
				return {}, derr
			}
			if _, aerr := append(&dyn, pair); aerr != nil {
				signature_pair_destroy(&pair, allocator)
				signature_map_destroy(&m, allocator)
				return {}, .Alloc_Failed
			}
			// Pairs appended so far live in dyn, not m; keep dyn as
			// the single owner until success below.
			m.sig_pairs = dyn[:]
		case:
			if err := pb.skip(d); err != .None {
				signature_map_destroy(&m, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	m.sig_pairs = dyn[:]
	return m, .None
}

// signed_transaction_decode reads a Signed_Transaction from cursor d.
@(require_results)
signed_transaction_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Signed_Transaction, Error) {
	stx: Signed_Transaction
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			signed_transaction_destroy(&stx, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			raw, err := pb.get_bytes(d)
			if err != .None {
				signed_transaction_destroy(&stx, allocator)
				return {}, map_pb_error(err)
			}
			copied, derr := dup_bytes(raw, allocator)
			if derr != .None {
				signed_transaction_destroy(&stx, allocator)
				return {}, derr
			}
			delete(stx.body_bytes, allocator)
			stx.body_bytes = copied
		case 2:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				signed_transaction_destroy(&stx, allocator)
				return {}, map_pb_error(serr)
			}
			sig_map, derr := signature_map_decode(&sub, allocator)
			if derr != .None {
				signed_transaction_destroy(&stx, allocator)
				return {}, derr
			}
			signature_map_destroy(&stx.sig_map, allocator)
			stx.sig_map = sig_map
		case:
			if err := pb.skip(d); err != .None {
				signed_transaction_destroy(&stx, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	return stx, .None
}

// transaction_decode reads a Transaction from cursor d. Only
// signedTransactionBytes (field 5) is retained.
@(require_results)
transaction_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Transaction, Error) {
	tx: Transaction
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			transaction_destroy(&tx, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 5:
			raw, err := pb.get_bytes(d)
			if err != .None {
				transaction_destroy(&tx, allocator)
				return {}, map_pb_error(err)
			}
			copied, derr := dup_bytes(raw, allocator)
			if derr != .None {
				transaction_destroy(&tx, allocator)
				return {}, derr
			}
			delete(tx.signed_transaction_bytes, allocator)
			tx.signed_transaction_bytes = copied
		case:
			if err := pb.skip(d); err != .None {
				transaction_destroy(&tx, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	return tx, .None
}

// signature_pair_from_bytes decodes a standalone SignaturePair.
@(require_results)
signature_pair_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Signature_Pair, Error) {
	d := pb.decoder_init(data)
	return signature_pair_decode(&d, allocator)
}

// signature_map_from_bytes decodes a standalone SignatureMap.
@(require_results)
signature_map_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Signature_Map, Error) {
	d := pb.decoder_init(data)
	return signature_map_decode(&d, allocator)
}

// signed_transaction_from_bytes decodes a standalone
// SignedTransaction. The result owns its allocations.
@(require_results)
signed_transaction_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Signed_Transaction, Error) {
	d := pb.decoder_init(data)
	return signed_transaction_decode(&d, allocator)
}

// transaction_from_bytes decodes a standalone outer Transaction.
@(require_results)
transaction_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Transaction, Error) {
	d := pb.decoder_init(data)
	return transaction_decode(&d, allocator)
}
