// Solana transactions: construction, signing, serialization, strict
// deserialization and verification.
package solana_core

// Transaction is a signature list plus a legacy or v0 message.
Transaction :: struct {
	signatures: []Signature,
	message:    Versioned_Message,
}

@(private = "package", require_results)
check_signature_count :: proc(count: int) -> (u16, Error) {
	if count < 0 || count > 0xffff {
		return 0, .Invalid_Transaction
	}
	return u16(count), .None
}

@(private = "package", require_results)
transaction_signature_allocation :: proc(
	required: int,
	allocator := context.allocator,
) -> ([]Signature, Error) {
	if required <= 0 {
		return nil, .Invalid_Transaction
	}
	sigs, aerr := make([]Signature, required, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for &sig in sigs {
		sig = {}
	}
	return sigs, .None
}

// transaction_new compiles legacy instructions into an unsigned transaction
// with zeroed signature slots for every required signer. Release the result
// with transaction_destroy using the same allocator.
@(require_results)
transaction_new :: proc(
	instructions: []Instruction,
	payer: Pubkey,
	recent_blockhash: Hash,
	allocator := context.allocator,
) -> (Transaction, Error) {
	msg, merr := message_compile(instructions, payer, recent_blockhash, allocator)
	if merr != .None {
		return {}, merr
	}
	required := int(msg.header.num_required_signatures)
	sigs, aerr := transaction_signature_allocation(required, allocator)
	if aerr != .None {
		message_destroy_legacy(&msg, allocator)
		return {}, aerr
	}
	out := Transaction{
		signatures = sigs,
		message = msg,
	}
	return out, .None
}

// transaction_new_v0 compiles instructions into an unsigned v0 transaction,
// moving eligible accounts into address lookup tables.
@(require_results)
transaction_new_v0 :: proc(
	instructions: []Instruction,
	payer: Pubkey,
	recent_blockhash: Hash,
	lookup_tables: []Address_Lookup_Table,
	allocator := context.allocator,
) -> (Transaction, Error) {
	msg, merr := message_compile_v0(
		instructions, payer, recent_blockhash, lookup_tables, allocator,
	)
	if merr != .None {
		return {}, merr
	}
	required := int(msg.header.num_required_signatures)
	sigs, aerr := transaction_signature_allocation(required, allocator)
	if aerr != .None {
		message_v0_destroy(&msg, allocator)
		return {}, aerr
	}
	out := Transaction{
		signatures = sigs,
		message = msg,
	}
	return out, .None
}

// transaction_sign signs the serialized message with the matching keypairs,
// filling each required signer slot. Every required signer must be present;
// otherwise .Missing_Signer is returned.
@(require_results)
transaction_sign :: proc(
	tx: ^Transaction,
	keypairs: []Keypair,
	allocator := context.allocator,
) -> Error {
	if tx == nil {
		return .Invalid_Transaction
	}
	if verr := versioned_message_validate(tx.message); verr != .None {
		return verr
	}
	header := versioned_message_header(tx.message)
	required := int(header.num_required_signatures)
	if len(tx.signatures) != required {
		return .Invalid_Transaction
	}
	keys := versioned_message_account_keys(tx.message)
	if len(keys) < required {
		return .Invalid_Message
	}
	message_bytes, serr := message_serialize_versioned(tx.message, allocator)
	if serr != .None {
		return serr
	}
	defer delete(message_bytes, allocator)
	for i in 0 ..< required {
		want := keys[i]
		found := false
		for j in 0 ..< len(keypairs) {
			if keypairs[j].pubkey != want {
				continue
			}
			sig, sign_err := sign_message_ptr(&keypairs[j], message_bytes)
			if sign_err != .None {
				return sign_err
			}
			tx.signatures[i] = sig
			found = true
			break
		}
		if !found {
			return .Missing_Signer
		}
	}
	return .None
}

// transaction_serialize encodes the signed transaction as
// shortvec(signature_count) || signatures || message. The returned bytes are
// owned by the caller; free with delete(raw, allocator).
@(require_results)
transaction_serialize :: proc(
	tx: Transaction,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if verr := versioned_message_validate(tx.message); verr != .None {
		return nil, verr
	}
	header := versioned_message_header(tx.message)
	if len(tx.signatures) != int(header.num_required_signatures) {
		return nil, .Invalid_Transaction
	}
	sig_count, cerr := check_signature_count(len(tx.signatures))
	if cerr != .None {
		return nil, cerr
	}
	msg_size, merr := versioned_message_serialized_size(tx.message)
	if merr != .None {
		return nil, merr
	}
	total := 0
	if err := size_accumulate(&total, shortvec_encoded_len(sig_count)); err != .None {
		return nil, err
	}
	if err := size_accumulate(&total, len(tx.signatures) * SIGNATURE_BYTES); err != .None {
		return nil, err
	}
	if err := size_accumulate(&total, msg_size); err != .None {
		return nil, err
	}
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	w := Writer{dst = out}
	if err := writer_shortvec(&w, sig_count); err != .None {
		delete(out, allocator)
		return nil, err
	}
	for sig in tx.signatures {
		raw := ([SIGNATURE_BYTES]u8)(sig)
		if err := writer_bytes(&w, raw[:]); err != .None {
			delete(out, allocator)
			return nil, err
		}
	}
	if err := write_message_versioned(&w, tx.message); err != .None {
		delete(out, allocator)
		return nil, err
	}
	if w.pos != len(out) {
		delete(out, allocator)
		return nil, .Invalid_Transaction
	}
	return out, .None
}

// transaction_deserialize strictly decodes serialized legacy or v0
// transaction bytes, rejecting trailing bytes and inconsistent signature
// counts. Returned slices are owned by the caller.
@(require_results)
transaction_deserialize :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Transaction, Error) {
	r := Reader{data = data}
	sig_count, serr := reader_shortvec(&r)
	if serr != .None {
		return {}, serr
	}
	n := int(sig_count)
	if n > reader_remaining(&r) / SIGNATURE_BYTES {
		return {}, .Invalid_Transaction
	}
	var_sigs: []Signature
	if n > 0 {
		sigs, aerr := make([]Signature, n, allocator)
		if aerr != nil {
			return {}, .Alloc_Failed
		}
		for &sig in sigs {
			sig = {}
		}
		for i in 0 ..< n {
			raw, rerr := reader_bytes(&r, SIGNATURE_BYTES)
			if rerr != .None {
				delete(sigs, allocator)
				return {}, rerr
			}
			buf: [SIGNATURE_BYTES]u8
			copy(buf[:], raw)
			sigs[i] = Signature(buf)
		}
		var_sigs = sigs
	}
	if reader_remaining(&r) == 0 {
		delete(var_sigs, allocator)
		return {}, .Invalid_Message
	}
	msg: Versioned_Message
	first := data[r.pos]
	if (first & MESSAGE_VERSION_PREFIX) != 0 {
		if first != MESSAGE_VERSION_PREFIX {
			delete(var_sigs, allocator)
			return {}, .Unsupported_Version
		}
		r.pos += 1
		v0, verr := parse_message_v0_fields(&r, allocator)
		if verr != .None {
			delete(var_sigs, allocator)
			return {}, verr
		}
		if r.pos != len(data) {
			message_v0_destroy(&v0, allocator)
			delete(var_sigs, allocator)
			return {}, .Trailing_Bytes
		}
		if val_err := message_validate_v0(v0); val_err != .None {
			message_v0_destroy(&v0, allocator)
			delete(var_sigs, allocator)
			return {}, val_err
		}
		msg = v0
	} else {
		legacy, lerr := parse_message_legacy(&r, allocator)
		if lerr != .None {
			delete(var_sigs, allocator)
			return {}, lerr
		}
		if r.pos != len(data) {
			message_destroy_legacy(&legacy, allocator)
			delete(var_sigs, allocator)
			return {}, .Trailing_Bytes
		}
		if val_err := message_validate_legacy(legacy); val_err != .None {
			message_destroy_legacy(&legacy, allocator)
			delete(var_sigs, allocator)
			return {}, val_err
		}
		msg = legacy
	}
	header := versioned_message_header(msg)
	if n != int(header.num_required_signatures) {
		versioned_message_destroy(&msg, allocator)
		delete(var_sigs, allocator)
		return {}, .Invalid_Transaction
	}
	return Transaction{signatures = var_sigs, message = msg}, .None
}

// transaction_verify returns true when the message is structurally valid and
// every required signature verifies over the serialized message.
@(require_results)
transaction_verify :: proc(tx: Transaction) -> bool {
	if versioned_message_validate(tx.message) != .None {
		return false
	}
	header := versioned_message_header(tx.message)
	required := int(header.num_required_signatures)
	if len(tx.signatures) != required {
		return false
	}
	keys := versioned_message_account_keys(tx.message)
	if len(keys) < required {
		return false
	}
	message_bytes, serr := message_serialize_versioned(tx.message, context.allocator)
	if serr != .None {
		return false
	}
	defer delete(message_bytes, context.allocator)
	for i in 0 ..< required {
		if !signature_verify(keys[i], message_bytes, tx.signatures[i]) {
			return false
		}
	}
	return true
}

// transaction_destroy releases every slice owned by tx and zeroes it. Safe on
// nil and zero values.
transaction_destroy :: proc(tx: ^Transaction, allocator := context.allocator) {
	if tx == nil {
		return
	}
	delete(tx.signatures, allocator)
	versioned_message_destroy(&tx.message, allocator)
	tx.signatures = nil
	tx.message = Message{}
}
