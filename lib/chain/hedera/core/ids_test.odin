// HIP-15 checksum vectors: the mainnet (ledger 0x00) and example
// (ledger 0xa1ff01) rows are the ones published in HIP-15 / the
// reference AddressChecksums.java; the testnet (0x01) and previewnet
// (0x02) rows are computed from the same published algorithm (and
// reproduce the published rows for 0x00 / 0xa1ff01).
package hedera_core

import "core:testing"

check_vector :: proc(t: ^testing.T, ledger: Ledger_Id, text: string, shard, realm, num: i64) {
	id, err := account_id_parse(text, ledger)
	testing.expect_value(t, err, .None)
	testing.expect(t, id.shard == shard && id.realm == realm && id.num == u64(num))
	testing.expect(t, account_id_is_numeric(id))
	formatted, ferr := account_id_format_with_checksum(id, ledger)
	testing.expect_value(t, ferr, .None)
	defer delete(formatted)
	testing.expect_value(t, formatted, text)
	plain, perr := account_id_format(id)
	testing.expect_value(t, perr, .None)
	defer delete(plain)
}

@(test)
test_hip15_mainnet_vectors :: proc(t: ^testing.T) {
	ledger := MAINNET_LEDGER_ID
	check_vector(t, ledger, "0.0.1-dfkxr", 0, 0, 1)
	check_vector(t, ledger, "0.0.4-cjcuq", 0, 0, 4)
	check_vector(t, ledger, "0.0.5-ktach", 0, 0, 5)
	check_vector(t, ledger, "0.0.6-tcxjy", 0, 0, 6)
	check_vector(t, ledger, "0.0.12-uuuup", 0, 0, 12)
	check_vector(t, ledger, "0.0.123-vfmkw", 0, 0, 123)
	check_vector(t, ledger, "0.0.1234567890-zbhlt", 0, 0, 1234567890)
	check_vector(t, ledger, "12.345.6789-aoyyt", 12, 345, 6789)
	check_vector(t, ledger, "1.23.456-adpbr", 1, 23, 456)
	check_vector(t, ledger, "0.0.1234-pikcw", 0, 0, 1234)
}

@(test)
test_hip15_example_ledger_vectors :: proc(t: ^testing.T) {
	ledger := Ledger_Id("\xa1\xff\x01")
	check_vector(t, ledger, "0.0.1-xzlgq", 0, 0, 1)
	check_vector(t, ledger, "0.0.123-pzmtv", 0, 0, 123)
	check_vector(t, ledger, "12.345.6789-vizhs", 12, 345, 6789)
	bad, err := account_id_parse("0.0.123-vfmkw", ledger)
	testing.expect_value(t, err, .Invalid_Checksum)
	testing.expect(t, account_id_equal(bad, {}))
}

@(test)
test_hip15_testnet_previewnet_vectors :: proc(t: ^testing.T) {
	check_vector(t, TESTNET_LEDGER_ID, "0.0.123-esxsf", 0, 0, 123)
	check_vector(t, TESTNET_LEDGER_ID, "0.0.1234-yvvkf", 0, 0, 1234)
	check_vector(t, PREVIEWNET_LEDGER_ID, "0.0.123-ogizo", 0, 0, 123)
	check_vector(t, PREVIEWNET_LEDGER_ID, "0.0.1234-ijgro", 0, 0, 1234)
	// The same numeric id has a different checksum per ledger.
	main_id, merr := account_id_parse("0.0.123-vfmkw", MAINNET_LEDGER_ID)
	testing.expect_value(t, merr, .None)
	_, werr := account_id_parse("0.0.123-vfmkw", TESTNET_LEDGER_ID)
	testing.expect_value(t, werr, .Invalid_Checksum)
	_ = main_id
}

@(test)
test_account_id_plain_and_bad_forms :: proc(t: ^testing.T) {
	plain, err := account_id_parse("0.0.1234", MAINNET_LEDGER_ID)
	testing.expect_value(t, err, .None)
	testing.expect(t, plain.num == 1234)
	bad_texts := []string{
		"0.0.123-abcde",
		"0.00.123",
		"0.0.0123-vfmkw",
		"0.0.123-VFMKW",
		"0.0.123-vFmKw",
		"0.0.123#vfmkw",
		"0.0.123vfmkw",
		"0.0.123 - vfmkw",
		"0.123",
		"0.0.123.",
		"0.0.123-vf",
		"0.0.123-vfm-kw",
		"0.0.123-vfmkwxxxx",
		"",
		"0.0",
		"0..123",
		"-1.0.1",
		"0.0.99999999999999999999999",
	}
	for bad_text in bad_texts {
		_, berr := account_id_parse(bad_text, MAINNET_LEDGER_ID)
		testing.expect(t, berr != .None)
	}
	_, cerr := account_id_parse("0.0.123-abcde", MAINNET_LEDGER_ID)
	testing.expect_value(t, cerr, .Invalid_Checksum)
}

@(test)
test_account_id_evm_and_alias_forms :: proc(t: ^testing.T) {
	numeric := Account_Id{shard = 0, realm = 0, num = 1234}
	evm, err := account_id_evm_address(numeric)
	testing.expect_value(t, err, .None)
	// Long-zero: 4-byte BE shard, 8-byte BE realm, 8-byte BE num.
	want: [20]u8
	want[18] = 0x04
	want[19] = 0xd2
	testing.expect(t, evm == want)

	addr: [20]u8
	for i in 0 ..< 20 {
		addr[i] = u8(i + 1)
	}
	evm_id := account_id_from_evm_address(0, 0, addr)
	got, gerr := account_id_evm_address(evm_id)
	testing.expect_value(t, gerr, .None)
	testing.expect(t, got == addr)
	testing.expect(t, !account_id_is_numeric(evm_id))

	// Wire form: basic_types.proto AccountID carries an EVM address in
	// alias=4 (tag 0x22, length 0x14), not a field 5.
	wire, werr := account_id_to_bytes(evm_id)
	testing.expect_value(t, werr, .None)
	defer delete(wire)
	want_wire: [22]u8
	want_wire[0] = 0x22
	want_wire[1] = 0x14
	for i in 0 ..< 20 {
		want_wire[2 + i] = u8(i + 1)
	}
	testing.expect_value(t, len(wire), len(want_wire))
	testing.expect(t, string(wire) == string(want_wire[:]))
	back, berr := account_id_from_bytes(wire)
	testing.expect_value(t, berr, .None)
	defer account_id_destroy(&back)
	testing.expect(t, account_id_equal(back, evm_id))

	alias_bytes := []u8{0x30, 0x2a, 1, 2, 3}
	alias_id := Account_Id{shard = 0, realm = 0, alias = alias_bytes}
	awire, awerr := account_id_to_bytes(alias_id)
	testing.expect_value(t, awerr, .None)
	defer delete(awire)
	aback, aberr := account_id_from_bytes(awire)
	testing.expect_value(t, aberr, .None)
	defer account_id_destroy(&aback)
	testing.expect(t, account_id_equal(aback, alias_id))
	// Format is numeric-only.
	_, ferr := account_id_format(alias_id)
	testing.expect_value(t, ferr, .Invalid_Account_Id)
}

@(test)
test_timestamp_duration_roundtrip :: proc(t: ^testing.T) {
	ts := Timestamp{seconds = 1700000000, nanos = 123456789}
	wire, err := timestamp_to_bytes(ts)
	testing.expect_value(t, err, .None)
	defer delete(wire)
	back, berr := timestamp_from_bytes(wire)
	testing.expect_value(t, berr, .None)
	testing.expect(t, back == ts)

	dur := Duration{seconds = 120}
	dwire, derr := duration_to_bytes(dur)
	testing.expect_value(t, derr, .None)
	defer delete(dwire)
	dback, dberr := duration_from_bytes(dwire)
	testing.expect_value(t, dberr, .None)
	testing.expect(t, dback == dur)

	_, terr := timestamp_to_bytes(Timestamp{seconds = 1, nanos = 1_000_000_000})
	testing.expect_value(t, terr, .Invalid_Timestamp)
	_, nerr := duration_to_bytes(Duration{seconds = -1})
	testing.expect_value(t, nerr, .Invalid_Duration)
	// Truncated standalone messages fail.
	_, xerr := timestamp_from_bytes([]u8{0x08, 0x80})
	testing.expect_value(t, xerr, .Invalid_Protobuf)
}

@(test)
test_transaction_id_roundtrip :: proc(t: ^testing.T) {
	tid := Transaction_Id{
		account = Account_Id{num = 42},
		valid_start = Timestamp{seconds = 1700000000, nanos = 5},
	}
	wire, err := transaction_id_to_bytes(tid)
	testing.expect_value(t, err, .None)
	defer delete(wire)
	back, berr := transaction_id_from_bytes(wire)
	testing.expect_value(t, berr, .None)
	defer transaction_id_destroy(&back)
	testing.expect(t, back.valid_start == tid.valid_start)
	testing.expect(t, account_id_equal(back.account, tid.account))
	testing.expect(t, !back.scheduled && back.nonce == 0)
}
