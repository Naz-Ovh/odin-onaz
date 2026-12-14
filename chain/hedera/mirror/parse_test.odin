package mirror

import "core:testing"
import core "onaz:chain/hedera/core"

@(test)
test_timestamp_parse_valid :: proc(t: ^testing.T) {
	cases := []struct {
		text:  string,
		secs:  i64,
		nanos: i32,
	}{
		{"1234567890.123456789", 1234567890, 123456789},
		{"1562591528.000123456", 1562591528, 123456},
		{"1234567890.5", 1234567890, 500000000},
		{"42", 42, 0},
		{"0.000002345", 0, 2345},
		{"1797282537.538204132", 1797282537, 538204132},
	}
	for c in cases {
		ts, err := timestamp_parse(c.text)
		testing.expect(t, err == nil, c.text)
		testing.expect_value(t, ts.seconds, c.secs)
		testing.expect_value(t, ts.nanos, c.nanos)
	}
}

@(test)
test_timestamp_parse_invalid :: proc(t: ^testing.T) {
	bad := []string{
		"",
		".5",
		"123.",
		"1.1234567890",
		"-1.5",
		"abc",
		"1.2.3",
		"12 3.5",
		"99999999999999999999.5",
		"9223372036854775808.5",
		"+42.5",
		"1e9.5",
	}
	for s in bad {
		_, err := timestamp_parse(s)
		testing.expect(t, err != nil, s)
	}
}

@(test)
test_timestamp_format_roundtrip :: proc(t: ^testing.T) {
	ts := core.Timestamp{seconds = 1234567890, nanos = 123456}
	text, err := timestamp_format(ts)
	testing.expect(t, err == nil)
	testing.expect_value(t, text, "1234567890.000123456")
	defer delete(text)
	back, perr := timestamp_parse(text)
	testing.expect(t, perr == nil)
	testing.expect_value(t, back.seconds, ts.seconds)
	testing.expect_value(t, back.nanos, ts.nanos)

	_, bad_err := timestamp_format(core.Timestamp{seconds = 1, nanos = 1_000_000_000})
	testing.expect(t, bad_err != nil)
	_, neg_err := timestamp_format(core.Timestamp{seconds = -1})
	testing.expect(t, neg_err != nil)
}

@(test)
test_transaction_id_parse_valid :: proc(t: ^testing.T) {
	tid, err := transaction_id_parse("0.0.123-1234567890-123456789")
	testing.expect(t, err == nil)
	testing.expect_value(t, tid.account.num, u64(123))
	testing.expect_value(t, tid.valid_start.seconds, i64(1234567890))
	testing.expect_value(t, tid.valid_start.nanos, i32(123456789))

	padded, perr := transaction_id_parse("0.0.8-1234567890-000000006")
	testing.expect(t, perr == nil)
	testing.expect_value(t, padded.valid_start.nanos, i32(6))

	checksummed, cerr := transaction_id_parse("0.0.123-abcde-1700000000-000000001")
	testing.expect(t, cerr == nil)
	testing.expect_value(t, checksummed.account.num, u64(123))
	testing.expect_value(t, checksummed.valid_start.seconds, i64(1700000000))

	zero_secs, zerr := transaction_id_parse("0.0.8-0-000000000")
	testing.expect(t, zerr == nil)
	testing.expect_value(t, zero_secs.valid_start.seconds, i64(0))
}

@(test)
test_transaction_id_parse_invalid :: proc(t: ^testing.T) {
	bad := []string{
		"",
		"0.0.123",
		"0.0.123-1234567890",
		"0.0.123-1234567890-",
		"0.0.123--123456789",
		"0.0.123-1234567890-1234567890",
		"0.0.123-0123456789-123456789",
		"0.0.123-1234567890-12345678a",
		"0.0.0123-1234567890-000000001",
		"0.0.123-ABCDE-1234567890-000000001",
		"0.0.123-abcd-1234567890-000000001",
		"0.0.123-9999999999999999999-000000001",
		"0.0.123--1-000000001",
		"0.0.123-1234567890--1",
		"1.2-1234567890-000000001",
		"0.0.123-1234567890-000000001-extra",
	}
	for s in bad {
		_, err := transaction_id_parse(s)
		testing.expect(t, err != nil, s)
	}
}

@(test)
test_transaction_id_format_roundtrip :: proc(t: ^testing.T) {
	tid, err := transaction_id_parse("0.0.8-1234567890-000000006")
	testing.expect(t, err == nil)
	text, ferr := transaction_id_format(tid)
	testing.expect(t, ferr == nil)
	testing.expect_value(t, text, "0.0.8-1234567890-000000006")
	defer delete(text)
	back, perr := transaction_id_parse(text)
	testing.expect(t, perr == nil)
	testing.expect_value(t, back.account.num, tid.account.num)
	testing.expect_value(t, back.valid_start.seconds, tid.valid_start.seconds)
	testing.expect_value(t, back.valid_start.nanos, tid.valid_start.nanos)

	// non-numeric account cannot be formatted
	evm_bytes: [20]u8
	evm_bytes[19] = 1
	evm_id := core.account_id_from_evm_address(0, 0, evm_bytes)
	bad_tid := core.Transaction_Id{account = evm_id, valid_start = core.Timestamp{seconds = 1}}
	_, bad_err := transaction_id_format(bad_tid, context.temp_allocator)
	testing.expect(t, bad_err != nil)
}

@(test)
test_entity_id_parse :: proc(t: ^testing.T) {
	full, e0 := parse_entity_id("0.0.1234")
	testing.expect(t, e0 == nil && full.num == 1234)
	bare, e1 := parse_entity_id("1234")
	testing.expect(t, e1 == nil && bare.num == 1234 && bare.shard == 0 && bare.realm == 0)
	summed, e2 := parse_entity_id("0.0.1234-abcde")
	testing.expect(t, e2 == nil && summed.num == 1234)
	_, e3 := parse_entity_id("0.0.1234-ABCDE")
	testing.expect(t, e3 != nil)
	_, e4 := parse_entity_id("0.0.1234-abc")
	testing.expect(t, e4 != nil)
	_, e5 := parse_entity_id("")
	testing.expect(t, e5 != nil)
	_, e6 := parse_entity_id("0.0.x")
	testing.expect(t, e6 != nil)
}

@(test)
test_account_ref_from_id :: proc(t: ^testing.T) {
	text, err := account_ref_from_id(core.Account_Id{num = 42})
	testing.expect(t, err == nil)
	testing.expect_value(t, text, "0.0.42")
	defer delete(text)

	addr: [20]u8
	addr[19] = 2
	evm_id := core.account_id_from_evm_address(0, 0, addr)
	evm_text, eerr := account_ref_from_id(evm_id)
	testing.expect(t, eerr == nil)
	testing.expect_value(t, evm_text, "0x0000000000000000000000000000000000000002")
	defer delete(evm_text)

	parsed, perr := parse_evm_address(evm_text)
	testing.expect(t, perr == nil && parsed == addr)
	_, bad_err := parse_evm_address("0x1234")
	testing.expect(t, bad_err != nil)
	_, bad_hex := decode_hex_bytes("0xzz", context.temp_allocator)
	testing.expect(t, bad_hex != nil)
	empty, herr := decode_hex_bytes("0x", context.temp_allocator)
	testing.expect(t, herr == nil && len(empty) == 0)
}
