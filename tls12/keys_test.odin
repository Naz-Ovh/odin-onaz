package tls12

import "core:crypto/aead"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:testing"

expect_hex :: proc(t: ^testing.T, got: []byte, want_hex: string) {
	want, derr := hex.decode(transmute([]byte)want_hex, context.allocator)
	defer delete(want)
	testing.expect(t, derr == nil, "bad test vector hex")
	match := len(got) == len(want)
	if match {
		for i in 0 ..< len(got) {
			if got[i] != want[i] {
				match = false
			}
		}
	}
	testing.expect(t, match, "vector mismatch")
}

@(test)
test_prf_sha256_kat :: proc(t: ^testing.T) {
	secret: [48]byte
	for i in 0 ..< 48 {
		secret[i] = byte(i)
	}
	out: [48]byte
	prf(.SHA256, secret[:], transmute([]byte)string("test label"), transmute([]byte)string("seedbytes"), out[:])
	expect_hex(t, out[:], "a9e3131235fbad63ec9f054e189a9653d910e8e307018302cb947b798835feb39fdedaf7970b244b634407cc2879f6df")
}

@(test)
test_prf_sha384_kat :: proc(t: ^testing.T) {
	secret: [48]byte
	for i in 0 ..< 48 {
		secret[i] = byte(i)
	}
	out: [48]byte
	prf(.SHA384, secret[:], transmute([]byte)string("test label"), transmute([]byte)string("seedbytes"), out[:])
	expect_hex(t, out[:], "0d3a3416560080b3f8ea183ee3976fde1c237a1407edd226c668e60fc2913543f9d46a96ea9a3399fa1a14ecce1169fc")
}

@(test)
test_master_and_keyblock :: proc(t: ^testing.T) {
	premaster: [32]byte
	for i in 0 ..< 32 {
		premaster[i] = 0x11
	}
	client_random: [32]byte
	server_random: [32]byte
	for i in 0 ..< 32 {
		client_random[i] = byte(i)
		server_random[i] = byte(32 + i)
	}
	master: [48]byte
	derive_master_secret(.SHA256, premaster[:], client_random[:], server_random[:], nil, master[:])
	expect_hex(t, master[:], "4573d7d22a22e5a04c57b3060f5d673db21b90cf1d4184b19e7a3ddab84ec1bf2ef3d5c7f6c2ccd511cac03e0aaf6b3d")

	info, ok := suite_info(.ECDHE_RSA_WITH_AES_128_GCM_SHA256)
	testing.expect(t, ok, "suite info missing")
	kb_buf: [128]byte
	kb := derive_key_block(.SHA256, info, master[:], client_random[:], server_random[:], kb_buf[:])
	// AES-128-GCM: client_key(16) server_key(16) client_iv(4) server_iv(4)
	expect_hex(t, kb.client_key, "330b0dc7ee8acf9a0cef8f0a0dfee932")
	expect_hex(t, kb.server_key, "7deabec275a5aceee670e4e1e188cafe")
	expect_hex(t, kb.client_iv, "86b69b19")
	expect_hex(t, kb.server_iv, "a05dccd6")
	// ChaCha key block shares the first bytes of the same stream.
	info_c, ok_c := suite_info(.ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256)
	testing.expect(t, ok_c, "chacha info missing")
	kb2_buf: [160]byte
	kb2 := derive_key_block(.SHA256, info_c, master[:], client_random[:], server_random[:], kb2_buf[:])
	expect_hex(t, kb2.client_key, "330b0dc7ee8acf9a0cef8f0a0dfee9327deabec275a5aceee670e4e1e188cafe")
	fin: [32]byte
	transcript := transmute([]byte)string("transcript-data-to-finish")
	finished_verify_data(.SHA256, master[:], "client finished", transcript, fin[:])
	// Not compared to a transcript hash here; KAT below uses the hashed form.
	_ = fin
}

@(test)
test_ems_and_finished_kats :: proc(t: ^testing.T) {
	premaster: [32]byte
	for i in 0 ..< 32 {
		premaster[i] = 0x11
	}
	cr: [32]byte
	sr: [32]byte
	for i in 0 ..< 32 {
		cr[i] = byte(i)
		sr[i] = byte(32 + i)
	}
	// session hash = SHA256("clienthello-bytes" || "serverhello-bytes")
	hctx: hash.Context
	hash.init(&hctx, .SHA256)
	hash.update(&hctx, transmute([]byte)string("clienthello-bytes"))
	hash.update(&hctx, transmute([]byte)string("serverhello-bytes"))
	session_hash: [32]byte
	hash.final(&hctx, session_hash[:])
	master: [48]byte
	derive_master_secret(.SHA256, premaster[:], cr[:], sr[:], session_hash[:], master[:])
	expect_hex(t, master[:], "935280f383e99fa000a1a0954aeb179eafd88bd41cd5b45d04a9ab9fc2cfe057d46d751c53c8841ffe8c44076c614534")

	// Finished vectors over Hash("transcript-data-to-finish").
	th: hash.Context
	hash.init(&th, .SHA256)
	hash.update(&th, transmute([]byte)string("transcript-data-to-finish"))
	transcript_hash: [32]byte
	hash.final(&th, transcript_hash[:])
	plain_master: [48]byte
	derive_master_secret(.SHA256, premaster[:], cr[:], sr[:], nil, plain_master[:])
	cfin: [32]byte
	sfin: [32]byte
	finished_verify_data(.SHA256, plain_master[:], "client finished", transcript_hash[:], cfin[:FINISHED_VERIFY_SIZE])
	finished_verify_data(.SHA256, plain_master[:], "server finished", transcript_hash[:], sfin[:FINISHED_VERIFY_SIZE])
	expect_hex(t, cfin[:FINISHED_VERIFY_SIZE], "045ff9cc19968790b3353ad0")
	expect_hex(t, sfin[:FINISHED_VERIFY_SIZE], "fc784d6a0b0733c4c3db169a")
}

@(test)
test_record_aead_kats :: proc(t: ^testing.T) {
	// AES-128-GCM: key 0..15, nonce 0..11, aad seq0+type23+0303+len5.
	st: State
	info, ok := suite_info(.ECDHE_RSA_WITH_AES_128_GCM_SHA256)
	testing.expect(t, ok, "suite missing")
	st.info = info
	for i in 0 ..< 16 {
		st.client_key[i] = byte(i)
	}
	for i in 0 ..< 4 {
		st.client_iv[i] = byte(i)
	}
	aead.init(&st.tx_ctx, info.aead_algo, st.client_key[:16])
	wire: [64]byte
	n, err := encrypt_record(&st, CONTENT_APPLICATION_DATA, transmute([]byte)string("hello"), wire[:])
	testing.expect(t, err == nil, "encrypt failed")
	// header(5) explicit seq(8) ciphertext(5) tag(16) = 34
	testing.expect_value(t, n, 34)
	expect_hex(t, wire[13:18], "7760cef495")
	expect_hex(t, wire[18:34], "6a6f4d4de208ed0c7eb7fa41fc3e31d6")

	// ChaCha20-Poly1305: key 0..31, IV 0..11, seq 0.
	st2: State
	info2, ok2 := suite_info(.ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256)
	testing.expect(t, ok2, "chacha missing")
	st2.info = info2
	for i in 0 ..< 32 {
		st2.client_key[i] = byte(i)
	}
	for i in 0 ..< 12 {
		st2.client_iv[i] = byte(i)
	}
	aead.init(&st2.tx_ctx, info2.aead_algo, st2.client_key[:32])
	wire2: [64]byte
	n2, err2 := encrypt_record(&st2, CONTENT_APPLICATION_DATA, transmute([]byte)string("hello"), wire2[:])
	testing.expect(t, err2 == nil, "chacha encrypt failed")
	testing.expect_value(t, n2, 5 + 5 + 16)
	expect_hex(t, wire2[5:10], "e19e646c46")
	expect_hex(t, wire2[10:26], "275a0992c7190a59e4d0eac6c3159967")

	// Tamper: flipping a ciphertext byte must fail decryption.
	st2.rx_seq = 0
	bad := wire2[:n2]
	bad_copy: [40]byte
	copy(bad_copy[:], bad)
	bad_copy[6] ~= 1
	for i in 0 ..< 32 {
		st2.server_key[i] = st2.client_key[i]
	}
	for i in 0 ..< 12 {
		st2.server_iv[i] = st2.client_iv[i]
	}
	aead.init(&st2.rx_ctx, info2.aead_algo, st2.server_key[:32])
	out: [16]byte
	_, derr := decrypt_record(&st2, CONTENT_APPLICATION_DATA, VERSION_1_2, bad_copy[5:n2], out[:])
	testing.expect(t, derr == Protocol_Error.Bad_Record_Mac, "tamper not rejected")
}