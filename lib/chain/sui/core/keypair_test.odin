package sui_core

import "core:testing"

// Mnemonic -> suiprivkey -> address vectors from @mysten/sui
// packages/sui/test/unit/cryptography/ed25519-keypair.test.ts (Apache-2.0),
// also mirrored in MystenLabs/sui crates/sui/src/unit_tests/keytool_tests.rs.
Mnemonic_Vector :: struct {
	mnemonic:   string,
	suiprivkey: string,
	address:    string,
}

MNEMONIC_VECTORS :: []Mnemonic_Vector{
	{
		"film crazy soon outside stand loop subway crumble thrive popular green nuclear struggle pistol arm wife phrase warfare march wheat nephew ask sunny firm",
		"suiprivkey1qrwsjvr6gwaxmsvxk4cfun99ra8uwxg3c9pl0nhle7xxpe4s80y05ctazer",
		"0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133",
	},
	{
		"require decline left thought grid priority false tiny gasp angle royal system attack beef setup reward aunt skill wasp tray vital bounce inflict level",
		"suiprivkey1qzdvpa77ct272ultqcy20dkw78dysnfyg90fhcxkdm60el0qht9mvzlsh4j",
		"0x1ada6e6f3f3e4055096f606c746690f1108fcc2ca479055cc434a3e1d3f758aa",
	},
	{
		"organ crash swim stick traffic remember army arctic mesh slice swear summer police vast chaos cradle squirrel hood useless evidence pet hub soap lake",
		"suiprivkey1qqqscjyyr64jea849dfv9cukurqj2swx0m3rr4hr7sw955jy07tzgcde5ut",
		"0xe69e896ca10f5a77732769803cc2b5707f0ab9d4407afb5e4b4464b89769af14",
	},
}

@(test)
test_keypair_mnemonic_and_suiprivkey_vectors :: proc(t: ^testing.T) {
	for v in MNEMONIC_VECTORS {
		kp, err := keypair_from_mnemonic(v.mnemonic, "")
		testing.expect_value(t, err, Error.None)
		if err != .None {
			continue
		}
		expect_address_hex(t, kp.address, v.address)
		exported, xerr := keypair_to_suiprivkey(kp)
		testing.expect_value(t, xerr, Error.None)
		if xerr == .None {
			testing.expect_value(t, exported, v.suiprivkey)
			wipe_string(exported)
			delete(exported)
		}
		parsed, perr := keypair_from_suiprivkey(v.suiprivkey)
		testing.expect_value(t, perr, Error.None)
		if perr == .None {
			testing.expect(t, parsed.secret == kp.secret)
			testing.expect(t, parsed.public_key == kp.public_key)
			expect_address_hex(t, parsed.address, v.address)
			keypair_wipe(&parsed)
		}
		expect_wipe(t, &kp)
	}
}

@(test)
test_keypair_seed_vector_and_keytool_export :: proc(t: ^testing.T) {
	// @mysten/sui ed25519-keypair.test.ts VALID_SECRET_KEY (base64
	// mdqVWeFekT7pqy5T49+tV12jO0m+ESW7ki4zSU9JiCg=) has public key base64
	// Gy9JCW4+Xb0Pz6nAwM2S2as7IVRLNNXdSmXZi4eLmSI=.
	valid_secret: [32]u8 = {
		153, 218, 149, 89, 225, 94, 145, 62, 233, 171, 46, 83, 227, 223,
		173, 87, 93, 163, 59, 73, 190, 17, 37, 187, 146, 46, 51, 73, 79,
		73, 136, 40,
	}
	valid_kp, verr := keypair_from_seed(valid_secret)
	testing.expect_value(t, verr, Error.None)
	valid_pub_hex := bytes_hex(valid_kp.public_key[:])
	testing.expect_value(t, valid_pub_hex,
		"1b2f49096e3e5dbd0fcfa9c0c0cd92d9ab3b21544b34d5dd4a65d98b878b9922")
	delete(valid_pub_hex)
	keypair_wipe(&valid_kp)

	// @mysten/sui keypair.test.ts / publickey.test.ts Ed25519 keypair: the
	// secret is VALID_SECP256K1_SECRET_KEY reused as an Ed25519 seed, the
	// published public key is pk1.toSuiBytes()[1..], and the address is
	// 0xafedf3bc...b29b.
	secret: [32]u8 = {
		59, 148, 11, 85, 134, 130, 61, 253, 2, 174, 59, 70, 27, 180, 51,
		107, 94, 203, 174, 253, 102, 39, 170, 146, 46, 252, 4, 143, 236,
		12, 136, 28,
	}
	kp, err := keypair_from_seed(secret)
	testing.expect_value(t, err, Error.None)
	expect_address_hex(t, kp.address,
		"0xafedf3bc60bd296aa6830d7c48ca44e0f7a32478ae4bd7b9a6ac1dc81ff7b29b")
	pub_hex := bytes_hex(kp.public_key[:])
	defer delete(pub_hex)
	testing.expect_value(t, pub_hex,
		"5ae220b4b2f65e977c12ede61579ff5170b6c22c006168c37b5e7c61af018083")
	keypair_wipe(&kp)

	// Rust keytool_tests.rs test_private_keys_import_export vector:
	// bech32 secret -> hex address.
	parsed, perr := keypair_from_suiprivkey(
		"suiprivkey1qzwant3kaegmjy4qxex93s0jzvemekkjmyv3r2sjwgnv2y479pgsywhveae")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		expect_address_hex(t, parsed.address,
			"0x90f3e6d73b5730f16974f4df1d3441394ebae62186baf83608599f226455afa7")
		keypair_wipe(&parsed)
	}
}

@(test)
test_keypair_negative_cases :: proc(t: ^testing.T) {
	_, merr := keypair_from_mnemonic("aaa", "")
	testing.expect(t, merr != .None)

	// Bad flag in a well-formed suiprivkey payload.
	payload: [33]u8
	payload[0] = 0x01
	bad_flag_key, berr := bech32_encode("suiprivkey", payload[:])
	testing.expect_value(t, berr, Error.None)
	if berr == .None {
		_, ferr := keypair_from_suiprivkey(bad_flag_key)
		testing.expect_value(t, ferr, Error.Invalid_Privkey_Flag)
		wipe_string(bad_flag_key)
		delete(bad_flag_key)
	}

	// Wrong payload length (32 bytes instead of flag + 32 seed).
	short_payload: [32]u8
	short_key, serr := bech32_encode("suiprivkey", short_payload[:])
	testing.expect_value(t, serr, Error.None)
	if serr == .None {
		_, lerr := keypair_from_suiprivkey(short_key)
		testing.expect_value(t, lerr, Error.Invalid_Privkey_Length)
		wipe_string(short_key)
		delete(short_key)
	}

	// Wrong HRP.
	good_payload: [33]u8
	wrong_hrp, herr := bech32_encode("sui", good_payload[:])
	testing.expect_value(t, herr, Error.None)
	if herr == .None {
		_, perr := keypair_from_suiprivkey(wrong_hrp)
		testing.expect_value(t, perr, Error.Invalid_Privkey_Prefix)
		wipe_string(wrong_hrp)
		delete(wrong_hrp)
	}

	// Bech32 checksum error: corrupt the last character of a valid vector.
	valid := MNEMONIC_VECTORS[0].suiprivkey
	mutated := make([]u8, len(valid))
	defer delete(mutated)
	copy(mutated, transmute([]u8)valid)
	mutated[len(mutated) - 1] = 'q' if mutated[len(mutated) - 1] != 'q' else 'p'
	_, cerr := keypair_from_suiprivkey(string(mutated))
	testing.expect_value(t, cerr, Error.Invalid_Bech32_Checksum)

	_, aerr := keypair_from_mnemonic(MNEMONIC_VECTORS[0].mnemonic, "", 0x8000_0000)
	testing.expect_value(t, aerr, Error.Slip10_Invalid_Index)
}
