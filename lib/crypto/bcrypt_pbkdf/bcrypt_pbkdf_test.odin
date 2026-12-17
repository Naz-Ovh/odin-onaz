// bcrypt_pbkdf tests: OpenSSH/Go golden vectors, multiple rounds and
// key lengths, bcrypt_hash seed vector, and invalid inputs.
package bcrypt_pbkdf

import "core:testing"

@(private, require_results)
hex_value :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return 10 + (c - 'a'), true
	}
	if c >= 'A' && c <= 'F' {
		return 10 + (c - 'A'), true
	}
	return 0, false
}

@(private, require_results)
hex_fill :: proc(s: string, dst: []u8) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_value(s[2 * i])
		lo, ok_lo := hex_value(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

@(private, require_results)
bytes_match :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
run_vector :: proc(t: ^testing.T, password, salt: string, rounds: u32, expected: string) {
	want := make([]u8, len(expected) / 2)
	defer delete(want)
	testing.expect(t, hex_fill(expected, want))
	got := make([]u8, len(want))
	defer delete(got)
	err := derive_into(got, transmute([]u8)password, transmute([]u8)salt, rounds)
	testing.expect_value(t, err, Error.None)
	testing.expectf(t, bytes_match(got, want), "derive_into mismatch\n got %X\nwant %X", got, want)

	allocated, derr := derive(transmute([]u8)password, transmute([]u8)salt, rounds, len(want))
	defer delete(allocated)
	testing.expect_value(t, derr, Error.None)
	testing.expectf(t, bytes_match(allocated, want), "derive mismatch\n got %X\nwant %X", allocated, want)
}

@(test)
test_golden_vectors :: proc(t: ^testing.T) {
	run_vector(t, "password", "salt", 12,
		"1ae42c05d487bc02f64921a4ebe4ea93bcacfe135fda99974c06b7b01fae149a")
	run_vector(t, "passwordy\x00PASSWORD\x00", "salty\x00SALT\x00", 3,
		"7f310bd3e78c3280c59ce4595211a2928e8d4ec744c1ed2efc9f764e3388e0ad")
	run_vector(t, "секретное слово", "посолить немножко", 8,
		"8df43fc6fe131fc47f0c9e39224bd94c70b6fcc8ee8135faddf61156e6cb2733" +
		"ea765f315a3e1e4afc35bf8687d189254c1e05a6fe80c0617f9183d67260d6a1" +
		"15c6c94e3603e2303fbb43a76a64523ffda686b1d4518543")
}

@(test)
test_key_lengths_and_rounds :: proc(t: ^testing.T) {
	run_vector(t, "password", "salt", 4,
		"5bbf0cc293587f1c3635555c27796598")
	run_vector(t, "password", "salt", 4,
		"5bbf0cc293587f1c3635555c27796598d47e579071bf427e9d8fbe842aba34d9")
	run_vector(t, "passphrase", "0123456789abcdef", 16,
		"136363279c7d48ddc5e10a95c17522d2ab5a84a3d4dd5b772393b97eb9af0e59" +
		"132df39b0f072fdc261704fd1356cf0a")
	run_vector(t, "password", "salt", 8,
		"e1367ec5151a33faac4cc1c144cd23fa15d5548493ecc99b9b5d9c0d3b27bec7" +
		"6227ea66088b849b20ab7aa478010246e74bba51723fefa9f9474d6508845e8d")
	run_vector(t, "correct horse battery staple", "OpenSSH salt 123", 8,
		"60dc2278d504db6267e78ee33d1d89ddb9e3ad8ab6a08c4decd41a7fdf91f79c")
	run_vector(t, "пароль", "соль", 4,
		"7ad2f0a94ad21821d53e39103a0993a08003bb495894fe31799d11b3a959897e" +
		"e79e95ac11d29f6a63f13b53861395f44addf9b40f8e2c649743ea8e2ff02c8a")
}

@(test)
test_bcrypt_hash_vector :: proc(t: ^testing.T) {
	pass: [64]u8
	salt: [64]u8
	for i in 0 ..< 64 {
		pass[i] = u8(i)
		salt[i] = u8(i + 64)
	}
	got: [32]u8
	bcrypt_hash(&got, pass[:], salt[:])
	want: [32]u8
	testing.expect(t, hex_fill("87904870eef9deddf8e7611a140106e6aaf1a363d9a2c504db356443721eb555", want[:]))
	testing.expectf(t, bytes_match(got[:], want[:]), "bcrypt_hash mismatch: %X", got)
}

@(test)
test_invalid_inputs :: proc(t: ^testing.T) {
	out: [32]u8
	testing.expect_value(t, derive_into(out[:], nil, []u8{1}, 4), Error.Empty_Passphrase)
	testing.expect_value(t, derive_into(out[:], []u8{1}, nil, 4), Error.Empty_Salt)
	testing.expect_value(t, derive_into(out[:], []u8{1}, []u8{1}, 0), Error.Invalid_Rounds)
	testing.expect_value(t, derive_into(nil, []u8{1}, []u8{1}, 4), Error.Invalid_Output_Length)
	big := make([]u8, MAX_KEY_LEN + 1)
	defer delete(big)
	testing.expect_value(t, derive_into(big, []u8{1}, []u8{1}, 4), Error.Invalid_Output_Length)

	k, err := derive(nil, []u8{1}, 4, 32)
	testing.expect(t, k == nil && err == .Empty_Passphrase)
	k, err = derive([]u8{1}, nil, 4, 32)
	testing.expect(t, k == nil && err == .Empty_Salt)
	k, err = derive([]u8{1}, []u8{1}, 0, 32)
	testing.expect(t, k == nil && err == .Invalid_Rounds)
	k, err = derive([]u8{1}, []u8{1}, 4, 0)
	testing.expect(t, k == nil && err == .Invalid_Output_Length)
	k, err = derive([]u8{1}, []u8{1}, 4, -1)
	testing.expect(t, k == nil && err == .Invalid_Output_Length)
	k, err = derive([]u8{1}, []u8{1}, 4, MAX_KEY_LEN + 1)
	testing.expect(t, k == nil && err == .Invalid_Output_Length)
}

@(test)
test_max_output_length :: proc(t: ^testing.T) {
	out: [MAX_KEY_LEN]u8
	err := derive_into(out[:], []u8{'p'}, []u8{'s'}, 1)
	testing.expect_value(t, err, Error.None)
	nonzero := false
	for b in out {
		if b != 0 {
			nonzero = true
			break
		}
	}
	testing.expect(t, nonzero)
}
