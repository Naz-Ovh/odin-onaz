// Transfer/body/signing tests.
//
// The golden TransactionBody bytes are an independent hand-annotated
// encoding (field tags and varints written out in the comment on
// EXPECTED_BODY_HEX), cross-checked with a from-scratch Python varint
// encoder implementing the same .proto field numbers. The ECDSA
// signature over the body is verified (not byte-compared) because
// sign_body signs the exact body bytes produced here.
package hedera_core

import "core:mem"
import "core:strings"
import "core:testing"

// Golden body for transfer_hbar(0.0.1234 -> 0.0.5678, 1000 tinybars,
// node 0.0.3, valid_start 1700000000.0, fee 100000, memo "hi"):
//   0a0d                      TransactionBody.transactionID (1, len 13)
//     0a06                    TransactionID.transactionValidStart (1, len 6)
//       08 80e2cfaa06         Timestamp.seconds (1) = 1700000000
//     1203 18 d209            TransactionID.accountID (2, len 3):
//                               AccountID.accountNum (3) = 1234
//   1202 1803                 nodeAccountID (2, len 2): accountNum = 3
//   18 a08d06                 transactionFee (3) = 100000
//   2202 0878                 transactionValidDuration (4, len 2):
//                               Duration.seconds (1) = 120
//   3202 6869                 memo (6) = "hi"
//   7216                      cryptoTransfer (14, len 22)
//     0a14                    CryptoTransfer.transfers (1, len 20)
//       0a08 ...              TransferList.accountAmounts[0] (1, len 8)
//         0a03 18 d209        accountID (1, len 3): accountNum = 1234
//         10 cf0f             amount (2, sint64) = -1000 (zigzag 1999)
//       0a08 ...              accountAmounts[1] (1, len 8)
//         0a03 18 ae2c        accountID: accountNum = 5678
//         10 d00f             amount = +1000 (zigzag 2000)
EXPECTED_BODY_HEX :: "0a0d0a060880e2cfaa06120318d2091202180318a08d06220208783202686972160a140a080a0318d20910cf0f0a080a0318ae2c10d00f"

test_body_and_key :: proc() -> (Transaction_Body, []u8, Key, Error) {
	body, err := transfer_hbar(
		Account_Id{num = 1234},
		Account_Id{num = 5678},
		1000,
		Account_Id{num = 3},
		Timestamp{seconds = 1700000000},
		100000,
		"hi",
	)
	if err != .None {
		return {}, nil, nil, err
	}
	wire, werr := body_to_bytes(body)
	if werr != .None {
		transaction_body_destroy(&body)
		return {}, nil, nil, werr
	}
	key := key_from_ed25519_seed(decode32_hex("db484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10"))
	return body, wire, key, .None
}

@(test)
test_transfer_body_golden_bytes :: proc(t: ^testing.T) {
	body, wire, key, err := test_body_and_key()
	testing.expect_value(t, err, .None)
	defer transaction_body_destroy(&body)
	defer delete(wire)
	defer key_wipe(&key)

	want: [55]u8
	decode_hex_bytes(EXPECTED_BODY_HEX, want[:])
	testing.expect(t, bytes_equal(wire, want[:]))

	// Field-level round-trip through the low tier.
	back, berr := transaction_body_from_bytes(wire)
	testing.expect_value(t, berr, .None)
	defer transaction_body_destroy(&back)
	testing.expect(t, back.has_transaction_id && back.has_node_account_id)
	testing.expect(t, back.has_valid_duration && back.valid_duration.seconds == 120)
	testing.expect(t, back.transaction_fee == 100000)
	testing.expect_value(t, back.memo, "hi")
	testing.expect(t, back.transaction_id.valid_start.seconds == 1700000000)
	amounts := back.crypto_transfer.transfers.account_amounts
	testing.expect(t, len(amounts) == 2)
	testing.expect(t, amounts[0].account_id.num == 1234 && amounts[0].amount == -1000)
	testing.expect(t, amounts[1].account_id.num == 5678 && amounts[1].amount == 1000)

	// Re-encoding the decoded body reproduces the golden bytes.
	wire2, werr := body_to_bytes(back)
	testing.expect_value(t, werr, .None)
	defer delete(wire2)
	testing.expect(t, bytes_equal(wire, wire2))
}

@(test)
test_sign_inspect_verify_ed25519 :: proc(t: ^testing.T) {
	body, wire, key, err := test_body_and_key()
	testing.expect_value(t, err, .None)
	defer transaction_body_destroy(&body)
	defer delete(wire)
	defer key_wipe(&key)

	keys := []Key{key}
	stx, serr := sign_body(wire, keys)
	testing.expect_value(t, serr, .None)
	defer signed_transaction_destroy(&stx)
	testing.expect(t, len(stx.sig_map.sig_pairs) == 1)
	testing.expect(t, stx.sig_map.sig_pairs[0].kind == .Ed25519)
	testing.expect(t, signed_transaction_verify(stx))

	raw, rerr := transaction_to_bytes(stx)
	testing.expect_value(t, rerr, .None)
	defer delete(raw)

	inspected, ibody, ierr := transaction_inspect(raw)
	testing.expect_value(t, ierr, .None)
	defer signed_transaction_destroy(&inspected)
	defer transaction_body_destroy(&ibody)
	testing.expect(t, signed_transaction_verify(inspected))
	testing.expect(t, transaction_verify(raw))
	testing.expect(t, ibody.transaction_fee == 100000)
	testing.expect(t, ibody.crypto_transfer.transfers.account_amounts[1].amount == 1000)

	// Tampering with the body breaks verification.
	tampered := make([]u8, len(raw))
	defer delete(tampered)
	copy(tampered, raw)
	tampered[len(tampered) - 1] = tampered[len(tampered) - 1] ~ 0xff
	testing.expect(t, !transaction_verify(tampered))
}

@(test)
test_sign_inspect_verify_ecdsa_and_both :: proc(t: ^testing.T) {
	body, wire, ed_key, err := test_body_and_key()
	testing.expect_value(t, err, .None)
	defer transaction_body_destroy(&body)
	defer delete(wire)
	defer key_wipe(&ed_key)

	ec_secret := decode32_hex("8776c6b831a1b61ac10dac0304a2843de4716f54b1919bb91a2685d0fe3f3048")
	ec_key, cerr := key_from_ecdsa_secret(ec_secret)
	mem.zero_explicit(rawptr(&ec_secret), size_of(ec_secret))
	testing.expect_value(t, cerr, .None)
	defer key_wipe(&ec_key)

	ec_keys := []Key{ec_key}
	stx, serr := sign_body(wire, ec_keys)
	testing.expect_value(t, serr, .None)
	defer signed_transaction_destroy(&stx)
	testing.expect(t, stx.sig_map.sig_pairs[0].kind == .Ecdsa_Secp256k1)
	testing.expect(t, len(stx.sig_map.sig_pairs[0].pub_key_prefix) == 33)
	testing.expect(t, signed_transaction_verify(stx))
	raw, rerr := transaction_to_bytes(stx)
	testing.expect_value(t, rerr, .None)
	defer delete(raw)
	testing.expect(t, transaction_verify(raw))

	// Both keys together: two pairs, both verify.
	both := []Key{ed_key, ec_key}
	stx2, serr2 := sign_body(wire, both)
	testing.expect_value(t, serr2, .None)
	defer signed_transaction_destroy(&stx2)
	testing.expect(t, len(stx2.sig_map.sig_pairs) == 2)
	testing.expect(t, signed_transaction_verify(stx2))

	// Duplicate keys are rejected.
	dup := []Key{ed_key, ed_key}
	_, derr := sign_body(wire, dup)
	testing.expect_value(t, derr, .Invalid_Key)
	_, eerr := sign_body(wire, nil)
	testing.expect_value(t, eerr, .Invalid_Key)
	_, berr := sign_body(nil, both)
	testing.expect_value(t, berr, .Invalid_Protobuf)
}

@(test)
test_transaction_hash_vectors :: proc(t: ^testing.T) {
	// SHA-384 known answers (NIST examples): "abc" and empty.
	got_abc := transaction_hash(transmute([]u8)string("abc"))
	want_abc: Transaction_Hash
	decode_hex_bytes("cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7", want_abc[:])
	testing.expect(t, got_abc == want_abc)
	empty := transaction_hash(nil)
	want_empty: Transaction_Hash
	decode_hex_bytes("38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b", want_empty[:])
	testing.expect(t, empty == want_empty)
}

@(test)
test_transfer_rejections_and_truncation :: proc(t: ^testing.T) {
	from := Account_Id{num = 1234}
	to := Account_Id{num = 5678}
	node := Account_Id{num = 3}
	ts := Timestamp{seconds = 1700000000}
	_, e1 := transfer_hbar(from, to, 0, node, ts, 100000, "")
	testing.expect_value(t, e1, .Invalid_Amount)
	_, e2 := transfer_hbar(from, to, -5, node, ts, 100000, "")
	testing.expect_value(t, e2, .Invalid_Amount)
	_, e3 := transfer_hbar(from, from, 5, node, ts, 100000, "")
	testing.expect_value(t, e3, .Invalid_Account_Id)
	_, e4 := transfer_hbar(from, to, 5, node, Timestamp{seconds = 0}, 100000, "")
	testing.expect_value(t, e4, .Invalid_Timestamp)
	long_memo := strings.repeat("x", MAX_MEMO_BYTES + 1)
	defer delete(long_memo)
	_, e5 := transfer_hbar(from, to, 5, node, ts, 100000, long_memo)
	testing.expect_value(t, e5, .Invalid_Memo)

	body, wire, key, err := test_body_and_key()
	testing.expect_value(t, err, .None)
	defer transaction_body_destroy(&body)
	defer delete(wire)
	defer key_wipe(&key)

	// Truncated protobuf at every layer is an error, never a crash.
	_, terr := transaction_body_from_bytes(wire[:len(wire) - 3])
	testing.expect_value(t, terr, .Invalid_Protobuf)
	_, terr2 := transaction_from_bytes(wire[:10])
	testing.expect_value(t, terr2, .Invalid_Protobuf)
	testing.expect(t, !transaction_verify(wire))
	// An empty SignedTransaction is a valid empty message; a
	// SignaturePair with no signature field is the invalid case:
	_, terr4 := signature_pair_from_bytes([]u8{0x0a, 0x02, 1, 2})
	testing.expect_value(t, terr4, .Invalid_Signature)
	_ = body
}

@(test)
test_low_level_message_roundtrips :: proc(t: ^testing.T) {
	aa := Account_Amount{account_id = Account_Id{num = 7}, amount = -42, is_approval = true}
	wire, err := account_amount_to_bytes(aa)
	testing.expect_value(t, err, .None)
	defer delete(wire)
	back, berr := account_amount_from_bytes(wire)
	testing.expect_value(t, berr, .None)
	defer account_amount_destroy(&back)
	testing.expect(t, back.amount == -42 && back.is_approval && back.account_id.num == 7)

	// Signature pair/map/signed/transaction standalone round-trips.
	pair := Signature_Pair{pub_key_prefix = []u8{1, 2, 3}, signature = make([]u8, 64), kind = .Ed25519}
	defer delete(pair.signature)
	for i in 0 ..< 64 {
		pair.signature[i] = u8(i)
	}
	pwire, perr := signature_pair_to_bytes(pair)
	testing.expect_value(t, perr, .None)
	defer delete(pwire)
	pback, pberr := signature_pair_from_bytes(pwire)
	testing.expect_value(t, pberr, .None)
	defer signature_pair_destroy(&pback)
	testing.expect(t, pback.kind == .Ed25519 && bytes_equal(pback.signature, pair.signature))

	// Bad signature length is refused on encode.
	short := Signature_Pair{signature = []u8{1, 2}, kind = .Ed25519}
	_, serr := signature_pair_to_bytes(short)
	testing.expect_value(t, serr, .Invalid_Signature)
}
