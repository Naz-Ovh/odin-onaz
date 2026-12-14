// Deserialization, readers and sanitization for legacy and v0 messages.
package solana_core

import "core:mem"

@(private = "package")
Reader :: struct {
	data: []u8,
	pos:  int,
}

@(private = "package", require_results)
reader_remaining :: proc(r: ^Reader) -> int {
	if r.pos < 0 || r.pos > len(r.data) {
		return 0
	}
	return len(r.data) - r.pos
}

@(private = "package", require_results)
reader_byte :: proc(r: ^Reader) -> (u8, Error) {
	if r.pos < 0 || r.pos >= len(r.data) {
		return 0, .Invalid_Message
	}
	out := r.data[r.pos]
	r.pos += 1
	return out, .None
}

@(private = "package", require_results)
reader_bytes :: proc(r: ^Reader, n: int) -> ([]u8, Error) {
	if n < 0 || r.pos < 0 || r.pos > len(r.data) || n > len(r.data) - r.pos {
		return nil, .Invalid_Message
	}
	out := r.data[r.pos:r.pos + n]
	r.pos += n
	return out, .None
}

@(private = "package", require_results)
reader_shortvec :: proc(r: ^Reader) -> (u16, Error) {
	if reader_remaining(r) == 0 {
		return 0, .Invalid_Shortvec
	}
	value, consumed, err := shortvec_decode(r.data[r.pos:])
	if err != .None {
		return 0, err
	}
	r.pos += consumed
	return value, .None
}

@(private = "package", require_results)
reader_pubkey :: proc(r: ^Reader) -> (Pubkey, Error) {
	raw, err := reader_bytes(r, PUBKEY_BYTES)
	if err != .None {
		return {}, err
	}
	buf: [PUBKEY_BYTES]u8
	copy(buf[:], raw)
	return Pubkey(buf), .None
}

@(private = "package", require_results)
reader_hash :: proc(r: ^Reader) -> (Hash, Error) {
	raw, err := reader_bytes(r, HASH_BYTES)
	if err != .None {
		return {}, err
	}
	buf: [HASH_BYTES]u8
	copy(buf[:], raw)
	return Hash(buf), .None
}

@(private = "package", require_results)
read_header :: proc(r: ^Reader) -> (Message_Header, Error) {
	required, err := reader_byte(r)
	if err != .None {
		return {}, err
	}
	readonly_signed, err2 := reader_byte(r)
	if err2 != .None {
		return {}, err2
	}
	readonly_unsigned, err3 := reader_byte(r)
	if err3 != .None {
		return {}, err3
	}
	return Message_Header{
		num_required_signatures = required,
		num_readonly_signed_accounts = readonly_signed,
		num_readonly_unsigned_accounts = readonly_unsigned,
	}, .None
}

@(private = "package", require_results)
read_account_keys :: proc(r: ^Reader, allocator: mem.Allocator) -> ([]Pubkey, Error) {
	count, cerr := reader_shortvec(r)
	if cerr != .None {
		return nil, cerr
	}
	n := int(count)
	if n > reader_remaining(r) / PUBKEY_BYTES {
		return nil, .Invalid_Message
	}
	if n == 0 {
		return nil, .None
	}
	keys, aerr := make([]Pubkey, n, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for i in 0 ..< n {
		key, kerr := reader_pubkey(r)
		if kerr != .None {
			delete(keys, allocator)
			return nil, kerr
		}
		keys[i] = key
	}
	return keys, .None
}

@(private = "package", require_results)
read_instructions :: proc(
	r: ^Reader,
	allocator: mem.Allocator,
) -> ([]Compiled_Instruction, Error) {
	count, cerr := reader_shortvec(r)
	if cerr != .None {
		return nil, cerr
	}
	n := int(count)
	if n == 0 {
		return nil, .None
	}
	if n > reader_remaining(r) / 3 {
		return nil, .Invalid_Message
	}
	out, aerr := make([]Compiled_Instruction, n, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for &ci in out {
		ci = {}
	}
	for i in 0 ..< n {
		pid, perr := reader_byte(r)
		if perr != .None {
			destroy_compiled_instructions(out, allocator)
			return nil, perr
		}
		out[i].program_id_index = pid
		acount, aerr2 := reader_shortvec(r)
		if aerr2 != .None {
			destroy_compiled_instructions(out, allocator)
			return nil, aerr2
		}
		an := int(acount)
		if an > reader_remaining(r) {
			destroy_compiled_instructions(out, allocator)
			return nil, .Invalid_Message
		}
		if an > 0 {
			accounts, mErr := make([]u8, an, allocator)
			if mErr != nil {
				destroy_compiled_instructions(out, allocator)
				return nil, .Alloc_Failed
			}
			out[i].accounts = accounts
			raw, rErr := reader_bytes(r, an)
			if rErr != .None {
				destroy_compiled_instructions(out, allocator)
				return nil, rErr
			}
			copy(accounts, raw)
		}
		dcount, derr := reader_shortvec(r)
		if derr != .None {
			destroy_compiled_instructions(out, allocator)
			return nil, derr
		}
		dn := int(dcount)
		if dn > reader_remaining(r) {
			destroy_compiled_instructions(out, allocator)
			return nil, .Invalid_Message
		}
		if dn > 0 {
			data, mErr := make([]u8, dn, allocator)
			if mErr != nil {
				destroy_compiled_instructions(out, allocator)
				return nil, .Alloc_Failed
			}
			out[i].data = data
			raw, rErr := reader_bytes(r, dn)
			if rErr != .None {
				destroy_compiled_instructions(out, allocator)
				return nil, rErr
			}
			copy(data, raw)
		}
	}
	return out, .None
}

@(private = "package", require_results)
read_lookups :: proc(
	r: ^Reader,
	allocator: mem.Allocator,
) -> ([]Address_Table_Lookup, Error) {
	count, cerr := reader_shortvec(r)
	if cerr != .None {
		return nil, cerr
	}
	n := int(count)
	if n == 0 {
		return nil, .None
	}
	if n > reader_remaining(r) / 34 {
		return nil, .Invalid_Message
	}
	out, aerr := make([]Address_Table_Lookup, n, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for &lookup in out {
		lookup = {}
	}
	for i in 0 ..< n {
		key, kerr := reader_pubkey(r)
		if kerr != .None {
			destroy_lookups(out, allocator)
			return nil, kerr
		}
		out[i].account_key = key
		wcount, werr := reader_shortvec(r)
		if werr != .None {
			destroy_lookups(out, allocator)
			return nil, werr
		}
		wn := int(wcount)
		if wn > reader_remaining(r) {
			destroy_lookups(out, allocator)
			return nil, .Invalid_Message
		}
		if wn > 0 {
			writable, mErr := make([]u8, wn, allocator)
			if mErr != nil {
				destroy_lookups(out, allocator)
				return nil, .Alloc_Failed
			}
			out[i].writable_indexes = writable
			raw, rErr := reader_bytes(r, wn)
			if rErr != .None {
				destroy_lookups(out, allocator)
				return nil, rErr
			}
			copy(writable, raw)
		}
		rcount, rerr := reader_shortvec(r)
		if rerr != .None {
			destroy_lookups(out, allocator)
			return nil, rerr
		}
		rn := int(rcount)
		if rn > reader_remaining(r) {
			destroy_lookups(out, allocator)
			return nil, .Invalid_Message
		}
		if rn > 0 {
			readonly, mErr := make([]u8, rn, allocator)
			if mErr != nil {
				destroy_lookups(out, allocator)
				return nil, .Alloc_Failed
			}
			out[i].readonly_indexes = readonly
			raw, rErr := reader_bytes(r, rn)
			if rErr != .None {
				destroy_lookups(out, allocator)
				return nil, rErr
			}
			copy(readonly, raw)
		}
	}
	return out, .None
}

@(private = "package", require_results)
parse_message_legacy :: proc(
	r: ^Reader,
	allocator: mem.Allocator,
) -> (Message, Error) {
	header, herr := read_header(r)
	if herr != .None {
		return {}, herr
	}
	keys, kerr := read_account_keys(r, allocator)
	if kerr != .None {
		return {}, kerr
	}
	blockhash, berr := reader_hash(r)
	if berr != .None {
		delete(keys, allocator)
		return {}, berr
	}
	instructions, ierr := read_instructions(r, allocator)
	if ierr != .None {
		delete(keys, allocator)
		return {}, ierr
	}
	return Message{
		header = header,
		account_keys = keys,
		recent_blockhash = blockhash,
		instructions = instructions,
	}, .None
}

@(private = "package", require_results)
parse_message_v0_fields :: proc(
	r: ^Reader,
	allocator: mem.Allocator,
) -> (Message_V0, Error) {
	header, herr := read_header(r)
	if herr != .None {
		return {}, herr
	}
	keys, kerr := read_account_keys(r, allocator)
	if kerr != .None {
		return {}, kerr
	}
	blockhash, berr := reader_hash(r)
	if berr != .None {
		delete(keys, allocator)
		return {}, berr
	}
	instructions, ierr := read_instructions(r, allocator)
	if ierr != .None {
		delete(keys, allocator)
		return {}, ierr
	}
	lookups, lerr := read_lookups(r, allocator)
	if lerr != .None {
		delete(keys, allocator)
		destroy_compiled_instructions(instructions, allocator)
		return {}, lerr
	}
	return Message_V0{
		header = header,
		account_keys = keys,
		recent_blockhash = blockhash,
		instructions = instructions,
		address_table_lookups = lookups,
	}, .None
}

// message_deserialize_legacy strictly decodes one legacy message and rejects
// trailing bytes and messages failing sanitization.
@(require_results)
message_deserialize_legacy :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Message, Error) {
	if len(data) == 0 {
		return {}, .Invalid_Message
	}
	if (data[0] & MESSAGE_VERSION_PREFIX) != 0 {
		return {}, .Unsupported_Version
	}
	r := Reader{data = data}
	msg, err := parse_message_legacy(&r, allocator)
	if err != .None {
		return {}, err
	}
	if r.pos != len(data) {
		message_destroy_legacy(&msg, allocator)
		return {}, .Trailing_Bytes
	}
	if verr := message_validate_legacy(msg); verr != .None {
		message_destroy_legacy(&msg, allocator)
		return {}, verr
	}
	return msg, .None
}

// message_deserialize_v0 strictly decodes one v0 message (expecting its 0x80
// prefix), rejecting trailing bytes and messages failing sanitization.
@(require_results)
message_deserialize_v0 :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Message_V0, Error) {
	if len(data) == 0 || data[0] != MESSAGE_VERSION_PREFIX {
		return {}, .Unsupported_Version
	}
	r := Reader{data = data, pos = 1}
	msg, err := parse_message_v0_fields(&r, allocator)
	if err != .None {
		return {}, err
	}
	if r.pos != len(data) {
		message_v0_destroy(&msg, allocator)
		return {}, .Trailing_Bytes
	}
	if verr := message_validate_v0(msg); verr != .None {
		message_v0_destroy(&msg, allocator)
		return {}, verr
	}
	return msg, .None
}

// message_deserialize decodes a legacy or v0 message, auto-detecting the
// version prefix. Returned slices are owned by allocator.
@(require_results)
message_deserialize :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Versioned_Message, Error) {
	if len(data) == 0 {
		return {}, .Invalid_Message
	}
	if (data[0] & MESSAGE_VERSION_PREFIX) != 0 {
		msg, err := message_deserialize_v0(data, allocator)
		if err != .None {
			return {}, err
		}
		out: Versioned_Message = msg
		return out, .None
	}
	msg, err := message_deserialize_legacy(data, allocator)
	if err != .None {
		return {}, err
	}
	out: Versioned_Message = msg
	return out, .None
}

// message_validate_legacy applies solana-program's legacy sanitization rules.
@(require_results)
message_validate_legacy :: proc(msg: Message) -> Error {
	n := len(msg.account_keys)
	if n > MAX_ACCOUNT_KEYS {
		return .Invalid_Message
	}
	if int(msg.header.num_required_signatures) +
		int(msg.header.num_readonly_unsigned_accounts) > n {
		return .Invalid_Message
	}
	if msg.header.num_readonly_signed_accounts >= msg.header.num_required_signatures {
		return .Invalid_Message
	}
	for ci in msg.instructions {
		if int(ci.program_id_index) >= n || ci.program_id_index == 0 {
			return .Invalid_Message
		}
		for account_index in ci.accounts {
			if int(account_index) >= n {
				return .Invalid_Message
			}
		}
	}
	return .None
}

// message_validate_v0 applies solana-program's v0 sanitization rules, including
// the 256 total static+dynamic account limit and static-only program ids.
@(require_results)
message_validate_v0 :: proc(msg: Message_V0) -> Error {
	static_n := len(msg.account_keys)
	if static_n == 0 || static_n > MAX_ACCOUNT_KEYS {
		return .Invalid_Message
	}
	if int(msg.header.num_required_signatures) +
		int(msg.header.num_readonly_unsigned_accounts) > static_n {
		return .Invalid_Message
	}
	if msg.header.num_readonly_signed_accounts >= msg.header.num_required_signatures {
		return .Invalid_Message
	}
	total := static_n
	for lookup in msg.address_table_lookups {
		count := len(lookup.writable_indexes) + len(lookup.readonly_indexes)
		if count == 0 {
			return .Invalid_Message
		}
		if count > MAX_ACCOUNT_KEYS - total {
			return .Invalid_Message
		}
		total += count
	}
	max_account_index := total - 1
	max_program_index := static_n - 1
	for ci in msg.instructions {
		if ci.program_id_index == 0 || int(ci.program_id_index) > max_program_index {
			return .Invalid_Message
		}
		for account_index in ci.accounts {
			if int(account_index) > max_account_index {
				return .Invalid_Message
			}
		}
	}
	return .None
}

@(require_results)
versioned_message_validate :: proc(msg: Versioned_Message) -> Error {
	switch v in msg {
	case Message:
		return message_validate_legacy(v)
	case Message_V0:
		return message_validate_v0(v)
	}
	return .Invalid_Message
}

// message_validate dispatches sanitization on Message, Message_V0 or
// Versioned_Message.
@(require_results)
message_validate :: proc{
	message_validate_legacy,
	message_validate_v0,
	versioned_message_validate,
}
