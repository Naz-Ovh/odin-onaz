package ono

import "core:testing"

@(test)
test_session_cookie_cipher :: proc(t: ^testing.T) {
	key: [32]u8
	for &b, i in key {
		b = u8(i)
	}
	other := key
	other[0] = 99
	encoded: [4096]u8
	n, ok := session_cookie_seal("session", key, 2000, transmute([]u8)string("private data"), encoded[:])
	if !testing.expect(t, ok, "seal cookie") {
		return
	}
	plain: [4096]u8
	keys := [2][32]u8{other, key}
	got, valid := session_cookie_open("session", string(encoded[:n]), keys[:], 1999, plain[:])
	testing.expect(t, valid && string(plain[:got]) == "private data", "open with rotated key")
	_, valid = session_cookie_open("other", string(encoded[:n]), keys[:], 1999, plain[:])
	testing.expect(t, !valid, "cookie name is authenticated")
	_, valid = session_cookie_open("session", string(encoded[:n]), keys[:], 2000, plain[:])
	testing.expect(t, !valid, "expiry is enforced")
	_, valid = session_cookie_open("session", string(encoded[:n - 1]), keys[:], 1999, plain[:])
	testing.expect(t, !valid, "truncated cookie is rejected")
	encoded[n / 2] = 'A' if encoded[n / 2] != 'A' else 'B'
	_, valid = session_cookie_open("session", string(encoded[:n]), keys[:], 1999, plain[:])
	testing.expect(t, !valid, "changed cookie is rejected")
}

@(test)
test_session_cookie_boundaries :: proc(t: ^testing.T) {
	key: [32]u8
	keys := [1][32]u8{key}
	first, second: [4096]u8
	data: [4096]u8
	n1, ok := session_cookie_seal("sid", key, 99, data[:128], first[:])
	if !testing.expect(t, ok, "seal first cookie") {
		return
	}
	n2: int
	n2, ok = session_cookie_seal("sid", key, 99, data[:128], second[:])
	testing.expect(t, ok && n1 == n2 && string(first[:n1]) != string(second[:n2]), "nonces differ")
	_, ok = session_cookie_seal("sid", key, 99, data[:], second[:])
	testing.expect(t, !ok, "oversized data is rejected")
	_, ok = session_cookie_open("sid", "%%%", keys[:], 1, data[:])
	testing.expect(t, !ok, "invalid encoding is rejected")
	_, ok = session_cookie_open("sid", string(first[:n1]), keys[:], 1, data[:1])
	testing.expect(t, !ok, "short output is rejected")
	first[0] = 'A' if first[0] != 'A' else 'B'
	_, ok = session_cookie_open("sid", string(first[:n1]), keys[:], 1, data[:])
	testing.expect(t, !ok, "modified expiry is rejected")
}
