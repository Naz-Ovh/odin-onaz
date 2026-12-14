package vault

import "core:encoding/hex"
import "core:mem"
import "core:testing"

@(test)
test_scrypt_rfc7914 :: proc(t: ^testing.T) {
	vectors := []struct { password, salt, expected: string, n, r, p: u32 }{
		{"", "", "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906", 16, 1, 1},
		{"password", "NaCl", "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640", 1024, 8, 16},
		{"pleaseletmein", "SodiumChloride", "7023bdcb3afd7348461c06cd81fd38ebfda8fbba904f8e3ea9b543f6545da1f2d5432955613f0fcf62d49705242a9af9e61e85dc0d651e40dfcf017b45575887", 16384, 8, 1},
	}
	for v in vectors {
		out: [64]u8
		defer mem.zero_explicit(&out, size_of(out))
		want: [64]u8
		_, hex_ok := hex.decode_into_buffer(transmute([]u8)v.expected, want[:])
		testing.expect(t, hex_ok)
		err := scrypt(transmute([]u8)v.password, transmute([]u8)v.salt, v.n, v.r, v.p, out[:])
		testing.expect_value(t, err, .None)
		testing.expect(t, out == want)
	}
}

@(test)
test_scrypt_rejects_invalid :: proc(t: ^testing.T) {
	out: [32]u8
	testing.expect_value(t, scrypt(nil, nil, 1, 1, 1, out[:]), .Invalid_Params)
	testing.expect_value(t, scrypt(nil, nil, 3, 1, 1, out[:]), .Invalid_Params)
	testing.expect_value(t, scrypt(nil, nil, 16, 0, 1, out[:]), .Invalid_Params)
	testing.expect_value(t, scrypt(nil, nil, 16, 1, 0, out[:]), .Invalid_Params)
	testing.expect_value(t, scrypt(nil, nil, 1 << 20, 8, 1, out[:]), .Invalid_Params)
	testing.expect_value(t, pbkdf2_sha256(nil, nil, 0, out[:]), .Invalid_Params)
	testing.expect_value(t, scrypt(nil, nil, 1 << 20, 8, 64, out[:]), .Invalid_Params)
}
