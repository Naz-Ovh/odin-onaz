package jwt

import "core:testing"

@(test)
test_unverified_header_into :: proc(t: ^testing.T) {
	buf: [256]u8
	h, err := unverified_header_into("eyJhbGciOiJIUzI1NiIsImtpZCI6ImtleS0xIn0.e30.c2ln", buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, h.alg, Algorithm.HS256)
	testing.expect_value(t, h.kid, "key-1")
	_, err = unverified_header_into("eyJhbGciOiJub25lIn0.e30.c2ln", buf[:])
	testing.expect_value(t, err, Error.Unsupported_Algorithm)
	_, err = unverified_header_into("bad", buf[:])
	testing.expect_value(t, err, Error.Malformed_Token)
	_, err = unverified_header_into("eyJhbGciOiJIUzI1NiIsImtpZCI6ImtleS0xIn0.e30.c2ln", buf[:1])
	testing.expect_value(t, err, Error.Buffer_Too_Small)
}
