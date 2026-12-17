package sui_core

import "core:encoding/base64"
import "core:testing"

// Published Ed25519 signing vectors from @mysten/sui
// packages/sui/test/unit/cryptography/keypair.test.ts (Apache-2.0): the
// keypair is Ed25519Keypair.fromSecretKey(VALID_SECP256K1_SECRET_KEY) and
// `data` is [0, 0, 0, 5, 'H', 'e', 'l', 'l', 'o'].
EXPECTED_PERSONAL_SIG :: "ADXvYCSZk+ZtVL6VfB4+5zson++q0uWYINW4u1QKbbPisLUnNgYPFieiwXxp2SroKzqrULJOXdkPiDESw+IWJgVa4iC0svZel3wS7eYVef9RcLbCLABhaMN7XnxhrwGAgw=="
EXPECTED_TX_SIG :: "AKu3E+/SrcDpRHQYYljHAxkcUBzXHwkXtdi7X57rYd3f/VeckrWHfU6GgFiwFLEvLexGWNYPGSJKL12VJTCzFQpa4iC0svZel3wS7eYVef9RcLbCLABhaMN7XnxhrwGAgw=="

@(private = "package")
sign_vector_keypair :: proc() -> Keypair {
	secret: [32]u8 = {
		59, 148, 11, 85, 134, 130, 61, 253, 2, 174, 59, 70, 27, 180, 51,
		107, 94, 203, 174, 253, 102, 39, 170, 146, 46, 252, 4, 143, 236,
		12, 136, 28,
	}
	kp, _ := keypair_from_seed(secret)
	return kp
}

@(test)
test_published_personal_and_transaction_signatures :: proc(t: ^testing.T) {
	kp := sign_vector_keypair()
	defer keypair_wipe(&kp)
	expect_address_hex(t, kp.address,
		"0xafedf3bc60bd296aa6830d7c48ca44e0f7a32478ae4bd7b9a6ac1dc81ff7b29b")

	msg := [9]u8{0x00, 0x00, 0x00, 0x05, 'H', 'e', 'l', 'l', 'o'}

	personal_sig, perr := sign_personal_message(kp, msg[:])
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		testing.expect_value(t, personal_sig, EXPECTED_PERSONAL_SIG)
		ok, verr := verify_personal_message_signature(kp.public_key, msg[:], personal_sig)
		testing.expect_value(t, verr, Error.None)
		testing.expect(t, ok)
		wrong := [1]u8{0x00}
		bad, bverr := verify_personal_message_signature(kp.public_key, wrong[:], personal_sig)
		testing.expect_value(t, bverr, Error.None)
		testing.expect(t, !bad)
		delete(personal_sig)
	}

	tx_sig, terr := sign_transaction(kp, msg[:])
	testing.expect_value(t, terr, Error.None)
	if terr == .None {
		testing.expect_value(t, tx_sig, EXPECTED_TX_SIG)
		ok, verr := verify_transaction_signature(kp.public_key, msg[:], tx_sig)
		testing.expect_value(t, verr, Error.None)
		testing.expect(t, ok)
		delete(tx_sig)
	}

	// Low-level path: digest, raw signature, serialized encoding.
	tx_digest := transaction_message_digest(msg[:])
	sig64, serr := sign_digest(kp, tx_digest)
	testing.expect_value(t, serr, Error.None)
	low_tx_sig, lerr := serialized_signature_encode(kp, sig64)
	testing.expect_value(t, lerr, Error.None)
	if lerr == .None {
		testing.expect_value(t, low_tx_sig, EXPECTED_TX_SIG)
		delete(low_tx_sig)
	}
	personal_digest, derr := personal_message_digest(msg[:])
	testing.expect_value(t, derr, Error.None)
	psig64, pserr := sign_digest(kp, personal_digest)
	testing.expect_value(t, pserr, Error.None)
	low_personal_sig, plerr := serialized_signature_encode(kp, psig64)
	testing.expect_value(t, plerr, Error.None)
	if plerr == .None {
		testing.expect_value(t, low_personal_sig, EXPECTED_PERSONAL_SIG)
		delete(low_personal_sig)
	}
	parsed, parse_err := serialized_signature_decode(EXPECTED_TX_SIG)
	testing.expect_value(t, parse_err, Error.None)
	if parse_err == .None {
		testing.expect(t, verify_digest_signature(kp.public_key, tx_digest, parsed))
	}
}

@(test)
test_signature_negative_cases :: proc(t: ^testing.T) {
	kp := sign_vector_keypair()
	defer keypair_wipe(&kp)
	msg := [5]u8{'h', 'e', 'l', 'l', 'o'}
	digest := transaction_message_digest(msg[:])
	sig64, serr := sign_digest(kp, digest)
	testing.expect_value(t, serr, Error.None)
	serialized := serialized_signature_bytes(kp, sig64)

	// Bad signature scheme flag.
	bad := serialized
	bad[0] = 0x01
	bad_b64, berr := base64.encode(bad[:], base64.ENC_TABLE)
	testing.expect(t, berr == nil)
	if berr == nil {
		ok, verr := verify_transaction_signature(kp.public_key, msg[:], bad_b64)
		testing.expect_value(t, verr, Error.Signature_Bad_Flag)
		testing.expect(t, !ok)
		delete(bad_b64)
	}

	// Decoded length not 97 bytes.
	short_b64, short_err := base64.encode([]u8{0x00, 0x01, 0x02}, base64.ENC_TABLE)
	testing.expect(t, short_err == nil)
	if short_err == nil {
		ok, verr := verify_transaction_signature(kp.public_key, msg[:], short_b64)
		testing.expect_value(t, verr, Error.Signature_Bad_Length)
		testing.expect(t, !ok)
		delete(short_b64)
	}

	// Invalid base64 text.
	ok, verr := verify_transaction_signature(kp.public_key, msg[:], "!!!!")
	testing.expect_value(t, verr, Error.Invalid_Base64)
	testing.expect(t, !ok)

	// A different public key must not verify.
	other_pub: [32]u8
	ok, verr = verify_transaction_signature(other_pub, msg[:], EXPECTED_TX_SIG)
	testing.expect_value(t, verr, Error.None)
	testing.expect(t, !ok)
}
