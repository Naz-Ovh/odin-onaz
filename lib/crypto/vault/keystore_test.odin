package vault

import "core:encoding/hex"
import "core:mem"
import "core:strings"
import "core:testing"

PBKDF_VECTOR :: `{"crypto":{"cipher":"aes-128-ctr","cipherparams":{"iv":"6087dab2f9fdbbfaddc31a909735c1e6"},"ciphertext":"5318b4d5bcd28de64ee5559e671353e16f075ecae9f99c7a79a38af5f869aa46","kdf":"pbkdf2","kdfparams":{"c":262144,"dklen":32,"prf":"hmac-sha256","salt":"ae3cd4e7013836a3df6bd7241b12db061dbe2c6785853cce422d148a624ce0bd"},"mac":"517ead924a9d0dc3124507e3393d175ce3ff7c1e96529c6c555ce9e51205e9b2"},"id":"3198bc9c-6672-5ab3-d995-4942343ae5b6","version":3}`
SCRYPT_VECTOR :: `{"Crypto":{"cipher":"aes-128-ctr","cipherparams":{"iv":"83dbcc02d8ccb40e466191a123791e0e"},"ciphertext":"d172bf743a674da9cdad04534d56926ef8358534d458fffccd4e6ad2fbde479c","kdf":"scrypt","kdfparams":{"dklen":32,"n":262144,"p":8,"r":1,"salt":"ab0c7876052600dd703518d6fc3fe8984592145b591fc8fb5c6d43190334ba19"},"mac":"2103ac29920d71da29f15d75b4a16dbe95cfd7ff8faea1056c33131d846e3097"},"id":"3198bc9c-6672-5ab3-d995-4942343ae5b6","version":3}`

@(test)
test_keystore_vectors :: proc(t: ^testing.T) {
	want: [32]u8
	_, valid := hex.decode_into_buffer(transmute([]u8)string("7a28b5ba57c53603b0b07b56bba752f7784bf506fa95edc395f5cf6c7514fe9d"), want[:])
	testing.expect(t, valid)
	defer mem.zero_explicit(&want, size_of(want))
	for vector, index in ([]string{PBKDF_VECTOR, SCRYPT_VECTOR}) {
		secret, err := keystore_decrypt(vector, "testpassword")
		testing.expectf(t, err == .None, "vector %d error %v", index, err)
		testing.expectf(t, secret == want, "vector %d secret mismatch", index)
		mem.zero_explicit(&secret, size_of(secret))
	}
	wrong, err := keystore_decrypt(PBKDF_VECTOR, "wrong")
	defer mem.zero_explicit(&wrong, size_of(wrong))
	testing.expect_value(t, err, .Invalid_Mac)
}

@(test)
test_keystore_round_trip :: proc(t: ^testing.T) {
	secret: [32]u8
	secret[31] = 1
	defer mem.zero_explicit(&secret, size_of(secret))
	encoded, err := keystore_encrypt(secret, "test", KEYSTORE_LIGHT)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	defer delete(encoded)
	testing.expect(t, strings.contains(encoded, `"address":"7e5f4552091a69125d5dfcb7b8c2659029395bdf"`))
	parsed, parse_err := keystore_parse(encoded)
	testing.expect_value(t, parse_err, .None)
	testing.expect_value(t, parsed.n, KEYSTORE_LIGHT.n)
	out, out_err := keystore_decrypt(encoded, "test")
	defer mem.zero_explicit(&out, size_of(out))
	testing.expect_value(t, out_err, .None)
	testing.expect(t, out == secret)
	altered, altered_alloc_err := strings.replace_all(encoded, "7e5f4552091a69125d5dfcb7b8c2659029395bdf", "0000000000000000000000000000000000000000", context.allocator)
	testing.expect(t, altered_alloc_err)
	if altered_alloc_err {
		defer delete(altered)
		ignored, ignored_err := keystore_decrypt(altered, "test")
		defer mem.zero_explicit(&ignored, size_of(ignored))
		testing.expect_value(t, ignored_err, .None)
		testing.expect(t, ignored == secret)
	}
	bad, bad_err := keystore_decrypt(encoded, "wrong")
	defer mem.zero_explicit(&bad, size_of(bad))
	testing.expect_value(t, bad_err, .Invalid_Mac)
}

@(test)
test_keystore_rejects_bad_inputs :: proc(t: ^testing.T) {
	_, invalid_json := keystore_parse("{")
	testing.expect_value(t, invalid_json, .Invalid_Json)
	bad_cipher, _ := strings.replace_all(PBKDF_VECTOR, "aes-128-ctr", "aes-128-cbc", context.allocator)
	defer delete(bad_cipher)
	_, cipher_err := keystore_parse(bad_cipher)
	testing.expect_value(t, cipher_err, .Unsupported_Cipher)
	bad_kdf, _ := strings.replace_all(PBKDF_VECTOR, "hmac-sha256", "hmac-sha1", context.allocator)
	defer delete(bad_kdf)
	_, kdf_err := keystore_parse(bad_kdf)
	testing.expect_value(t, kdf_err, .Unsupported_Kdf)
	bad_rounds, _ := strings.replace_all(PBKDF_VECTOR, `"c":262144`, `"c":0`, context.allocator)
	defer delete(bad_rounds)
	_, rounds_err := keystore_parse(bad_rounds)
	testing.expect_value(t, rounds_err, .Invalid_Params)
	_, mac_err := keystore_mac(nil, nil)
	testing.expect_value(t, mac_err, .Invalid_Params)
}
