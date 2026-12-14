// Serialization and size calculation for legacy and v0 messages.
package solana_core

@(private = "package", require_results)
size_accumulate :: proc(total: ^int, amount: int) -> Error {
	if amount < 0 || total^ < 0 || total^ > max(int) - amount {
		return .Invalid_Message
	}
	total^ += amount
	return .None
}

@(private = "package", require_results)
base_message_size :: proc(
	account_keys: []Pubkey,
	instructions: []Compiled_Instruction,
) -> (int, Error) {
	if len(account_keys) > 0xffff || len(instructions) > 0xffff {
		return 0, .Invalid_Message
	}
	size := 3
	if err := size_accumulate(&size, shortvec_encoded_len(u16(len(account_keys)))); err != .None {
		return 0, err
	}
	if err := size_accumulate(&size, len(account_keys) * PUBKEY_BYTES); err != .None {
		return 0, err
	}
	if err := size_accumulate(&size, HASH_BYTES); err != .None {
		return 0, err
	}
	if err := size_accumulate(&size, shortvec_encoded_len(u16(len(instructions)))); err != .None {
		return 0, err
	}
	for ci in instructions {
		if len(ci.accounts) > 0xffff || len(ci.data) > 0xffff {
			return 0, .Invalid_Message
		}
		if err := size_accumulate(&size, 1); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, shortvec_encoded_len(u16(len(ci.accounts)))); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, len(ci.accounts)); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, shortvec_encoded_len(u16(len(ci.data)))); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, len(ci.data)); err != .None {
			return 0, err
		}
	}
	return size, .None
}

// message_serialized_size_legacy returns the exact serialized byte length of a
// legacy message.
@(require_results)
message_serialized_size_legacy :: proc(msg: Message) -> (int, Error) {
	return base_message_size(msg.account_keys, msg.instructions)
}

// message_serialized_size_v0 returns the exact serialized byte length of a v0
// message, including the 0x80 version prefix.
@(require_results)
message_serialized_size_v0 :: proc(msg: Message_V0) -> (int, Error) {
	base, base_err := base_message_size(msg.account_keys, msg.instructions)
	if base_err != .None {
		return 0, base_err
	}
	if len(msg.address_table_lookups) > 0xffff {
		return 0, .Invalid_Message
	}
	size := 1
	if err := size_accumulate(&size, base); err != .None {
		return 0, err
	}
	if err := size_accumulate(
		&size,
		shortvec_encoded_len(u16(len(msg.address_table_lookups))),
	); err != .None {
		return 0, err
	}
	for lookup in msg.address_table_lookups {
		if len(lookup.writable_indexes) > 0xffff || len(lookup.readonly_indexes) > 0xffff {
			return 0, .Invalid_Message
		}
		if err := size_accumulate(&size, PUBKEY_BYTES); err != .None {
			return 0, err
		}
		if err := size_accumulate(
			&size,
			shortvec_encoded_len(u16(len(lookup.writable_indexes))),
		); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, len(lookup.writable_indexes)); err != .None {
			return 0, err
		}
		if err := size_accumulate(
			&size,
			shortvec_encoded_len(u16(len(lookup.readonly_indexes))),
		); err != .None {
			return 0, err
		}
		if err := size_accumulate(&size, len(lookup.readonly_indexes)); err != .None {
			return 0, err
		}
	}
	return size, .None
}

// versioned_message_serialized_size returns the exact serialized length of
// either message variant.
@(require_results)
versioned_message_serialized_size :: proc(msg: Versioned_Message) -> (int, Error) {
	switch v in msg {
	case Message:
		return message_serialized_size_legacy(v)
	case Message_V0:
		return message_serialized_size_v0(v)
	}
	return 0, .Invalid_Message
}

@(private = "package")
Writer :: struct {
	dst: []u8,
	pos: int,
}

@(private = "package", require_results)
writer_byte :: proc(w: ^Writer, b: u8) -> Error {
	if w.pos < 0 || w.pos >= len(w.dst) {
		return .Buffer_Too_Small
	}
	w.dst[w.pos] = b
	w.pos += 1
	return .None
}

@(private = "package", require_results)
writer_bytes :: proc(w: ^Writer, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if w.pos < 0 || w.pos > len(w.dst) || len(data) > len(w.dst) - w.pos {
		return .Buffer_Too_Small
	}
	copy(w.dst[w.pos:], data)
	w.pos += len(data)
	return .None
}

@(private = "package", require_results)
writer_shortvec :: proc(w: ^Writer, value: u16) -> Error {
	buf: [3]u8
	n, err := shortvec_encode_into(buf[:], value)
	if err != .None {
		return err
	}
	return writer_bytes(w, buf[:n])
}

@(private = "package", require_results)
writer_pubkey :: proc(w: ^Writer, key: Pubkey) -> Error {
	raw := ([PUBKEY_BYTES]u8)(key)
	return writer_bytes(w, raw[:])
}

@(private = "package", require_results)
writer_compiled_instructions :: proc(
	w: ^Writer,
	instructions: []Compiled_Instruction,
) -> Error {
	for ci in instructions {
		if err := writer_byte(w, ci.program_id_index); err != .None {
			return err
		}
		if err := writer_shortvec(w, u16(len(ci.accounts))); err != .None {
			return err
		}
		if err := writer_bytes(w, ci.accounts); err != .None {
			return err
		}
		if err := writer_shortvec(w, u16(len(ci.data))); err != .None {
			return err
		}
		if err := writer_bytes(w, ci.data); err != .None {
			return err
		}
	}
	return .None
}

@(private = "package", require_results)
write_message_legacy_fields :: proc(
	w: ^Writer,
	header: Message_Header,
	account_keys: []Pubkey,
	recent_blockhash: Hash,
	instructions: []Compiled_Instruction,
) -> Error {
	if err := writer_byte(w, header.num_required_signatures); err != .None {
		return err
	}
	if err := writer_byte(w, header.num_readonly_signed_accounts); err != .None {
		return err
	}
	if err := writer_byte(w, header.num_readonly_unsigned_accounts); err != .None {
		return err
	}
	if err := writer_shortvec(w, u16(len(account_keys))); err != .None {
		return err
	}
	for key in account_keys {
		if err := writer_pubkey(w, key); err != .None {
			return err
		}
	}
	hash_raw := ([HASH_BYTES]u8)(recent_blockhash)
	if err := writer_bytes(w, hash_raw[:]); err != .None {
		return err
	}
	if err := writer_shortvec(w, u16(len(instructions))); err != .None {
		return err
	}
	return writer_compiled_instructions(w, instructions)
}

@(private = "package", require_results)
write_message_versioned :: proc(w: ^Writer, msg: Versioned_Message) -> Error {
	switch v in msg {
	case Message:
		return write_message_legacy_fields(
			w, v.header, v.account_keys, v.recent_blockhash, v.instructions,
		)
	case Message_V0:
		if err := writer_byte(w, MESSAGE_VERSION_PREFIX); err != .None {
			return err
		}
		if err := write_message_legacy_fields(
			w, v.header, v.account_keys, v.recent_blockhash, v.instructions,
		); err != .None {
			return err
		}
		if err := writer_shortvec(w, u16(len(v.address_table_lookups))); err != .None {
			return err
		}
		for lookup in v.address_table_lookups {
			if err := writer_pubkey(w, lookup.account_key); err != .None {
				return err
			}
			if err := writer_shortvec(w, u16(len(lookup.writable_indexes))); err != .None {
				return err
			}
			if err := writer_bytes(w, lookup.writable_indexes); err != .None {
				return err
			}
			if err := writer_shortvec(w, u16(len(lookup.readonly_indexes))); err != .None {
				return err
			}
			if err := writer_bytes(w, lookup.readonly_indexes); err != .None {
				return err
			}
		}
		return .None
	}
	return .Invalid_Message
}

// message_serialize_legacy serializes a legacy Message (no version prefix).
// The returned slice is owned by the caller; free with delete(result, allocator).
@(require_results)
message_serialize_legacy :: proc(
	msg: Message,
	allocator := context.allocator,
) -> ([]u8, Error) {
	size, serr := message_serialized_size_legacy(msg)
	if serr != .None {
		return nil, serr
	}
	out, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	w := Writer{dst = out}
	if werr := write_message_legacy_fields(
		&w, msg.header, msg.account_keys, msg.recent_blockhash, msg.instructions,
	); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	if w.pos != len(out) {
		delete(out, allocator)
		return nil, .Invalid_Message
	}
	return out, .None
}

// message_serialize_v0 serializes a v0 Message including the 0x80 prefix.
@(require_results)
message_serialize_v0 :: proc(
	msg: Message_V0,
	allocator := context.allocator,
) -> ([]u8, Error) {
	size, serr := message_serialized_size_v0(msg)
	if serr != .None {
		return nil, serr
	}
	out, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	w := Writer{dst = out}
	vmsg: Versioned_Message = msg
	if werr := write_message_versioned(&w, vmsg); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	if w.pos != len(out) {
		delete(out, allocator)
		return nil, .Invalid_Message
	}
	return out, .None
}

// message_serialize_versioned serializes either message variant.
@(require_results)
message_serialize_versioned :: proc(
	msg: Versioned_Message,
	allocator := context.allocator,
) -> ([]u8, Error) {
	switch v in msg {
	case Message:
		return message_serialize_legacy(v, allocator)
	case Message_V0:
		return message_serialize_v0(v, allocator)
	}
	return nil, .Invalid_Message
}

// message_serialize serializes a Message, Message_V0 or Versioned_Message.
@(require_results)
message_serialize :: proc{
	message_serialize_legacy,
	message_serialize_v0,
	message_serialize_versioned,
}

