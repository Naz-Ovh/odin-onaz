package dht

import "core:testing"

fixed_secret :: proc() -> [TOKEN_SECRET_SIZE]u8 {
	secret: [TOKEN_SECRET_SIZE]u8
	for i in 0 ..< TOKEN_SECRET_SIZE {
		secret[i] = u8(i + 1)
	}
	return secret
}

@(test)
test_tokens_rotate_and_valid_ten_minutes :: proc(t: ^testing.T) {
	now := at_secs(0)
	tm: Token_Manager
	ip := make_address(192, 0, 2, 1, 6881).ip
	testing.expect(t, token_manager_init_with_secret(&tm, now, fixed_secret()), "token init failed")
	token: [TOKEN_SIZE]u8
	testing.expect(t, token_issue(&tm, ip, at_secs(299), token[:]), "issue failed")
	testing.expect(t, token_verify(&tm, ip, token[:], at_secs(300)), "verify at 300 failed")
	testing.expect(t, token_verify(&tm, ip, token[:], at_secs(600)), "verify at 600 failed")
	testing.expect(t, token_verify(&tm, ip, token[:], at_secs(899)), "verify at 899 failed")
	testing.expect(t, !token_verify(&tm, ip, token[:], at_secs(900)), "expired token verified")
	testing.expect(t, tm.slot_len <= TOKEN_SLOTS, "too many secrets kept")
}

@(test)
test_token_binds_ip_and_rejects_tampering :: proc(t: ^testing.T) {
	now := at_secs(0)
	tm: Token_Manager
	ip := make_address(127, 0, 0, 1, 6881).ip
	other := make_address(127, 0, 0, 2, 6881).ip
	testing.expect(t, token_manager_init_with_secret(&tm, now, fixed_secret()), "token init failed")
	token: [TOKEN_SIZE]u8
	testing.expect(t, token_issue(&tm, ip, now, token[:]), "issue failed")
	testing.expect(t, token_verify(&tm, ip, token[:], now), "self verify failed")
	testing.expect(t, !token_verify(&tm, other, token[:], now), "wrong ip verified")
	token[10] ~= 1
	testing.expect(t, !token_verify(&tm, ip, token[:], now), "tampered token verified")
	future: [TOKEN_SIZE]u8
	testing.expect(t, token_issue(&tm, ip, at_secs(5), future[:]), "future issue failed")
	testing.expect(t, !token_verify(&tm, ip, future[:], now), "future token verified")
	testing.expect(t, !token_verify(&tm, ip, []u8{'s', 'h', 'o', 'r', 't'}, now), "short token verified")
}