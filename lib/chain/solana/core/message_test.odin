package solana_core

import "core:testing"

@(private = "package", require_results)
compiled_accounts_eq_test :: proc(a, b: []u8) -> bool {
	return bytes_eq_test(a, b)
}

@(test)
test_message_compile_legacy_ordering :: proc(t: ^testing.T) {
	payer := pubkey_with_prefix(0x05)
	k01 := pubkey_with_prefix(0x01)
	k02 := pubkey_with_prefix(0x02)
	k03 := pubkey_with_prefix(0x03)
	k04 := pubkey_with_prefix(0x04)
	k06 := pubkey_with_prefix(0x06)
	k07 := pubkey_with_prefix(0x07)
	k08 := pubkey_with_prefix(0x08)
	k09 := pubkey_with_prefix(0x09)
	k00 := pubkey_with_prefix(0x00)

	ix1_accounts := []Account_Meta{
		{pubkey = k01, is_signer = true, is_writable = true},
		{pubkey = k06, is_signer = false, is_writable = true},
		{pubkey = k06, is_signer = true, is_writable = false},
		{pubkey = k02, is_signer = true, is_writable = false},
		{pubkey = k08, is_signer = true, is_writable = false},
		{pubkey = k03, is_signer = false, is_writable = true},
		{pubkey = k07, is_signer = false, is_writable = false},
		{pubkey = k07, is_signer = false, is_writable = true},
		{pubkey = k09, is_signer = false, is_writable = false},
	}
	data1 := []u8{0xaa, 0xbb}
	data2 := []u8{0xcd}
	instructions := []Instruction{
		{program_id = k00, accounts = ix1_accounts, data = data1},
		{program_id = k04, accounts = nil, data = data2},
	}
	blockhash_raw: [32]u8
	for i in 0 ..< 32 {
		blockhash_raw[i] = u8(0x80 + i)
	}
	msg, err := message_compile(instructions, payer, Hash(blockhash_raw))
	testing.expect_value(t, err, Error.None)
	defer message_destroy_legacy(&msg)
	testing.expect_value(t, msg.header.num_required_signatures, u8(5))
	testing.expect_value(t, msg.header.num_readonly_signed_accounts, u8(2))
	testing.expect_value(t, msg.header.num_readonly_unsigned_accounts, u8(3))
	want_keys := []Pubkey{payer, k01, k06, k02, k08, k03, k07, k00, k04, k09}
	testing.expect_value(t, len(msg.account_keys), len(want_keys))
	for key, i in want_keys {
		testing.expectf(t, msg.account_keys[i] == key, "key %d mismatch", i)
	}
	testing.expect(t, msg.recent_blockhash == Hash(blockhash_raw))
	testing.expect_value(t, len(msg.instructions), 2)
	ci0 := msg.instructions[0]
	testing.expect_value(t, ci0.program_id_index, u8(7))
	want_accounts := []u8{1, 2, 2, 3, 4, 5, 6, 6, 9}
	testing.expect(t, compiled_accounts_eq_test(ci0.accounts, want_accounts))
	testing.expect(t, bytes_eq_test(ci0.data, data1))
	ci1 := msg.instructions[1]
	testing.expect_value(t, ci1.program_id_index, u8(8))
	testing.expect_value(t, len(ci1.accounts), 0)
	testing.expect(t, bytes_eq_test(ci1.data, data2))
	// Compiled data is owned; mutating the source does not affect the message.
	data1[0] = 0x00
	testing.expect_value(t, ci0.data[0], u8(0xaa))
}

@(test)
test_message_legacy_serialize_roundtrip :: proc(t: ^testing.T) {
	payer := pubkey_with_prefix(0x11)
	to := pubkey_with_prefix(0x22)
	ix, ix_err := system_transfer(payer, to, 500)
	testing.expect_value(t, ix_err, Error.None)
	defer instruction_destroy(&ix)
	instructions := [1]Instruction{ix}
	blockhash_raw: [32]u8
	blockhash_raw[0] = 1
	blockhash_raw[1] = 2
	blockhash_raw[2] = 3
	blockhash_raw[3] = 4
	blockhash := Hash(blockhash_raw)
	msg, err := message_compile(instructions[:], payer, blockhash)
	testing.expect_value(t, err, Error.None)
	defer message_destroy_legacy(&msg)

	raw, serr := message_serialize(msg)
	testing.expect_value(t, serr, Error.None)
	defer delete(raw)
	decoded_union, derr := message_deserialize(raw)
	testing.expect_value(t, derr, Error.None)
	defer versioned_message_destroy(&decoded_union)
	switch msg_back in decoded_union {
	case Message:
		testing.expect(t, msg_back.header == msg.header)
		testing.expect(t, msg_back.recent_blockhash == msg.recent_blockhash)
		testing.expect_value(t, len(msg_back.account_keys), len(msg.account_keys))
		for key, i in msg.account_keys {
			testing.expect(t, msg_back.account_keys[i] == key)
		}
		testing.expect_value(t, len(msg_back.instructions), 1)
		testing.expect(t, bytes_eq_test(msg_back.instructions[0].data, msg.instructions[0].data))
	case Message_V0:
		testing.expect(t, false)
	}
	// Versioned serialization of a legacy message is identical.
	versioned := Versioned_Message(msg)
	raw2, verr := message_serialize_versioned(versioned)
	testing.expect_value(t, verr, Error.None)
	defer delete(raw2)
	testing.expect(t, bytes_eq_test(raw, raw2))
	// Trailing bytes are rejected.
	with_trailing, aerr := make([]u8, len(raw) + 1)
	testing.expect_value(t, aerr, nil)
	defer delete(with_trailing)
	copy(with_trailing, raw)
	with_trailing[len(raw)] = 0
	_, trail_err := message_deserialize(with_trailing)
	testing.expect_value(t, trail_err, Error.Trailing_Bytes)
}

@(test)
test_message_v0_compile_and_roundtrip :: proc(t: ^testing.T) {
	// Mirrors solana-program's v0::Message::test_try_compile with
	// deterministic public keys.
	k0 := pubkey_with_prefix(0x00)
	k1 := pubkey_with_prefix(0x01)
	k2 := pubkey_with_prefix(0x02)
	k3 := pubkey_with_prefix(0x03)
	k4 := pubkey_with_prefix(0x04)
	k5 := pubkey_with_prefix(0x05)
	k6 := pubkey_with_prefix(0x06)
	accounts := []Account_Meta{
		{pubkey = k1, is_signer = true, is_writable = true},
		{pubkey = k2, is_signer = true, is_writable = false},
		{pubkey = k3, is_signer = false, is_writable = true},
		{pubkey = k4, is_signer = false, is_writable = true},
		{pubkey = k5, is_signer = false, is_writable = false},
	}
	instructions := []Instruction{
		{program_id = k6, accounts = accounts, data = nil},
	}
	table_key := pubkey_with_prefix(0x90)
	table_addresses := []Pubkey{k4, k5, k6}
	tables := []Address_Lookup_Table{
		{key = table_key, addresses = table_addresses},
		{key = pubkey_with_prefix(0x91), addresses = nil},
	}
	blockhash_raw: [32]u8
	blockhash_raw[0] = 9
	blockhash_raw[1] = 8
	blockhash_raw[2] = 7
	blockhash_raw[3] = 6
	blockhash := Hash(blockhash_raw)
	msg, err := message_compile_v0(instructions, k0, blockhash, tables)
	testing.expect_value(t, err, Error.None)
	defer message_v0_destroy(&msg)
	testing.expect_value(t, msg.header.num_required_signatures, u8(3))
	testing.expect_value(t, msg.header.num_readonly_signed_accounts, u8(1))
	testing.expect_value(t, msg.header.num_readonly_unsigned_accounts, u8(1))
	want_static := []Pubkey{k0, k1, k2, k3, k6}
	testing.expect_value(t, len(msg.account_keys), len(want_static))
	for key, i in want_static {
		testing.expect(t, msg.account_keys[i] == key)
	}
	testing.expect_value(t, len(msg.address_table_lookups), 1)
	lookup := msg.address_table_lookups[0]
	testing.expect(t, lookup.account_key == table_key)
	testing.expect(t, bytes_eq_test(lookup.writable_indexes, []u8{0}))
	testing.expect(t, bytes_eq_test(lookup.readonly_indexes, []u8{1}))
	testing.expect_value(t, len(msg.instructions), 1)
	ci := msg.instructions[0]
	testing.expect_value(t, ci.program_id_index, u8(4))
	testing.expect(t, bytes_eq_test(ci.accounts, []u8{1, 2, 3, 5, 6}))

	raw, serr := message_serialize(msg)
	testing.expect_value(t, serr, Error.None)
	defer delete(raw)
	testing.expect_value(t, raw[0], MESSAGE_VERSION_PREFIX)
	decoded, derr := message_deserialize(raw)
	testing.expect_value(t, derr, Error.None)
	defer versioned_message_destroy(&decoded)
	switch back in decoded {
	case Message:
		testing.expect(t, false)
	case Message_V0:
		testing.expect(t, back.header == msg.header)
		testing.expect(t, back.recent_blockhash == msg.recent_blockhash)
		testing.expect_value(t, len(back.account_keys), len(msg.account_keys))
		for key, i in msg.account_keys {
			testing.expect(t, back.account_keys[i] == key)
		}
		testing.expect_value(t, len(back.address_table_lookups), 1)
		testing.expect(t, back.address_table_lookups[0].account_key == table_key)
		testing.expect(t, bytes_eq_test(back.address_table_lookups[0].writable_indexes, []u8{0}))
		testing.expect(t, bytes_eq_test(back.address_table_lookups[0].readonly_indexes, []u8{1}))
		testing.expect_value(t, len(back.instructions), 1)
		testing.expect(t, bytes_eq_test(back.instructions[0].accounts, []u8{1, 2, 3, 5, 6}))
	}
	raw_again, serr2 := message_serialize_versioned(decoded)
	testing.expect_value(t, serr2, Error.None)
	defer delete(raw_again)
	testing.expect(t, bytes_eq_test(raw, raw_again))
	// Unsupported version prefix.
	bad_version := []u8{0x81, 0, 0, 0}
	_, bverr := message_deserialize(bad_version)
	testing.expect_value(t, bverr, Error.Unsupported_Version)
}

@(test)
test_message_validate_rejects_bad_indexes :: proc(t: ^testing.T) {
	key := pubkey_with_prefix(0x01)
	msg := Message{
		header = Message_Header{
			num_required_signatures = 1,
			num_readonly_signed_accounts = 0,
			num_readonly_unsigned_accounts = 1,
		},
		account_keys = []Pubkey{key, key},
		instructions = []Compiled_Instruction{
			{program_id_index = 0, accounts = nil, data = nil},
		},
	}
	testing.expect_value(t, message_validate_legacy(msg), Error.Invalid_Message)
	msg.instructions[0].program_id_index = 2
	testing.expect_value(t, message_validate_legacy(msg), Error.Invalid_Message)
	msg.instructions[0].program_id_index = 1
	msg.instructions[0].accounts = []u8{2}
	testing.expect_value(t, message_validate_legacy(msg), Error.Invalid_Message)
	msg.instructions[0].accounts = []u8{0}
	testing.expect_value(t, message_validate_legacy(msg), Error.None)
	bad_header := msg
	bad_header.header.num_readonly_signed_accounts = 1
	testing.expect_value(t, message_validate_legacy(bad_header), Error.Invalid_Message)
}
