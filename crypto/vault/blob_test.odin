package vault

import "core:mem"
import "core:testing"

@(test)
test_blob_round_trip_and_authentication :: proc(t: ^testing.T) {
	params := Params{memory_kib = 32, passes = 2, parallelism = 1}
	secret := []u8{1, 2, 3, 4, 5}
	defer mem.zero_explicit(raw_data(secret), len(secret))
	blob, err := seal(secret, "password", params)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	defer delete(blob)
	plain, open_err := open(blob, "password")
	testing.expect_value(t, open_err, .None)
	if open_err == .None {
		defer delete(plain)
		defer mem.zero_explicit(raw_data(plain), len(plain))
		testing.expect_value(t, string(plain), string(secret))
	}
	_, wrong_err := open(blob, "wrong")
	testing.expect_value(t, wrong_err, .Invalid_Mac)
	blob[17] ~= 1
	_, changed_err := open(blob, "password")
	testing.expect_value(t, changed_err, .Invalid_Mac)
}

@(test)
test_blob_rejects_invalid_headers :: proc(t: ^testing.T) {
	_, err := header_parse(nil)
	testing.expect_value(t, err, .Invalid_Format)
	blob: [BLOB_HEADER_SIZE + BLOB_TAG_SIZE]u8
	h := Header{params = Params{memory_kib = 32, passes = 1, parallelism = 1}}
	testing.expect_value(t, header_encode(h, blob[:BLOB_HEADER_SIZE]), .None)
	blob[4] = 2
	_, version_err := header_parse(blob[:])
	testing.expect_value(t, version_err, .Unsupported_Version)
	blob[4] = 1
	blob[5] = 0xff
	blob[6] = 0xff
	blob[7] = 0xff
	blob[8] = 0xff
	_, params_err := header_parse(blob[:])
	testing.expect_value(t, params_err, .Invalid_Params)
}
