package webauthn

import "core:crypto/ecdsa"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"

@(private)
WA_ORIGIN :: "https://example.com"

@(private)
WA_CREDENTIAL_ID :: "cred-01"

@(private)
WA_RP_HASH_HEX :: "a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce1947"

@(private)
WA_CHALLENGE_HEX :: "0102030405060708090a0b0c0d0e0f10"

@(private)
WA_C1 :: `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false}`

@(private)
WA_AD1_HEX :: "a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce19471d0000002a"

@(private)
WA_SIG1_HEX :: "304402201f2e0d6b27851bc279649a1e9255b9920eb2f2a29ce98808c9ce384a18be4a4b022024f266d9859f3ad345abdd6be81c446d990dda8805d1241f6f33e3b355d095e6"

@(private)
WA_C2 :: `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`

@(private)
WA_AD2_HEX :: "a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce19470100000000"

@(private)
WA_SIG2_HEX :: "304502203b8b2676129f53728f970e01c4d8fb23becf5ee68c27bfc278b68c993d92761c022100929e08a07a2ddddea868ae3c852c7a0924f67dd335dade5308192e1bf1471ae2"

@(private)
WA_PUB1_HEX :: "043f7062eb0f7a522fb49d0ad356c29ace98b8ba952f1a1c8c62075cf045fa6083c17700f011be0b82a353ca3ab3ee7d8741beb24bb57cf3018e24179daad98a0f"

@(private)
WA_PUB2_HEX :: "0402872b46ce39d2ebe1336c94659adbfb43a5ae48ff8f4e90f206c4fb2253c86c74020e588c9d1daca3f5cd07aba819c4d5a88d0ae629aae2c9d8d48a5966c020"

@(private)
WA_Fixture :: struct {
	pub:      ecdsa.Public_Key,
	pub2:     ecdsa.Public_Key,
	rp_hash:  [32]u8,
	challenge: [16]u8,
	ad1:      [37]u8,
	ad2:      [37]u8,
	sig1:     [80]u8,
	sig1_len: int,
	sig2:     [80]u8,
	sig2_len: int,
}

@(private, require_results)
wa_hex_nibble :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private)
wa_hex_decode :: proc(hex: string, dst: []u8) -> []u8 {
	assert(len(hex) % 2 == 0)
	n := len(hex) / 2
	assert(len(dst) >= n)
	for i in 0 ..< n {
		hi, hi_ok := wa_hex_nibble(hex[2 * i])
		lo, lo_ok := wa_hex_nibble(hex[2 * i + 1])
		assert(hi_ok && lo_ok)
		dst[i] = (hi << 4) | lo
	}
	return dst[:n]
}

@(private, require_results)
wa_fixture_init :: proc(f: ^WA_Fixture) -> bool {
	wa_hex_decode(WA_RP_HASH_HEX, f.rp_hash[:])
	wa_hex_decode(WA_CHALLENGE_HEX, f.challenge[:])
	wa_hex_decode(WA_AD1_HEX, f.ad1[:])
	wa_hex_decode(WA_AD2_HEX, f.ad2[:])
	sig1 := wa_hex_decode(WA_SIG1_HEX, f.sig1[:])
	sig2 := wa_hex_decode(WA_SIG2_HEX, f.sig2[:])
	f.sig1_len = len(sig1)
	f.sig2_len = len(sig2)
	pub1: [65]u8
	pub2: [65]u8
	wa_hex_decode(WA_PUB1_HEX, pub1[:])
	wa_hex_decode(WA_PUB2_HEX, pub2[:])
	if !ecdsa.public_key_set_bytes(&f.pub, .SECP256R1, pub1[:]) {
		return false
	}
	return ecdsa.public_key_set_bytes(&f.pub2, .SECP256R1, pub2[:])
}

@(private, require_results)
wa_options :: proc(
	f: ^WA_Fixture,
	previous: u32 = 0,
	policy: Counter_Policy = .Reject_Rollback,
	uv: User_Verification = .Required,
) -> Assertion_Options {
	return Assertion_Options{
		public_key          = &f.pub,
		rp_id_hash          = f.rp_hash,
		origin              = WA_ORIGIN,
		challenge           = f.challenge[:],
		credential_id       = transmute([]u8)string(WA_CREDENTIAL_ID),
		previous_sign_count = previous,
		counter_policy      = policy,
		user_verification   = uv,
	}
}

@(private, require_results)
wa_response1 :: proc(f: ^WA_Fixture) -> Assertion_Response {
	return Assertion_Response{
		credential_id      = transmute([]u8)string(WA_CREDENTIAL_ID),
		authenticator_data = f.ad1[:],
		client_data_json   = transmute([]u8)string(WA_C1),
		signature          = f.sig1[:f.sig1_len],
	}
}

@(private, require_results)
wa_response2 :: proc(f: ^WA_Fixture) -> Assertion_Response {
	return Assertion_Response{
		credential_id      = transmute([]u8)string(WA_CREDENTIAL_ID),
		authenticator_data = f.ad2[:],
		client_data_json   = transmute([]u8)string(WA_C2),
		signature          = f.sig2[:f.sig2_len],
	}
}

@(test)
test_webauthn_assertion_es256_valid_fixtures_and_policy :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	testing.expect(t, rp_id_hash("example.com") == f.rp_hash)

	opts := wa_options(&f, previous = 10)
	res, err := verify_assertion_es256(opts, wa_response1(&f))
	testing.expect_value(t, err, Assertion_Error.None)
	testing.expect_value(t, res.sign_count, u32(42))
	testing.expect_value(t, res.flags, u8(0x1d))
	testing.expect(t, res.user_present && res.user_verified)
	testing.expect(t, res.backup_eligible && res.backup_state)

	opts2 := wa_options(&f, previous = 0, uv = .Optional)
	res2, err2 := verify_assertion(opts2, wa_response2(&f))
	testing.expect_value(t, err2, Assertion_Error.None)
	testing.expect_value(t, res2.sign_count, u32(0))
	testing.expect_value(t, res2.flags, u8(0x01))
	testing.expect(t, res2.user_present && !res2.user_verified)
	testing.expect(t, !res2.backup_eligible && !res2.backup_state)

	default_uv := wa_options(&f)
	_, uv_err := verify_assertion(default_uv, wa_response2(&f))
	testing.expect_value(t, uv_err, Assertion_Error.User_Verification_Required)
	optional_uv := wa_options(&f, uv = .Optional)
	_, optional_err := verify_assertion(optional_uv, wa_response2(&f))
	testing.expect_value(t, optional_err, Assertion_Error.None)

	// Counter policies, including explicit zero/rollback behavior.
	_, rollback := verify_assertion(
		wa_options(&f, previous = 42, policy = .Reject_Rollback),
		wa_response1(&f),
	)
	testing.expect_value(t, rollback, Assertion_Error.Counter_Rollback)
	_, increase := verify_assertion(
		wa_options(&f, previous = 41, policy = .Require_Increase),
		wa_response1(&f),
	)
	testing.expect_value(t, increase, Assertion_Error.None)
	_, zero_rollback := verify_assertion(
		wa_options(&f, previous = 10, policy = .Reject_Rollback, uv = .Optional),
		wa_response2(&f),
	)
	testing.expect_value(t, zero_rollback, Assertion_Error.Counter_Rollback)
	_, zero_strict := verify_assertion(
		wa_options(&f, previous = 10, policy = .Require_Increase, uv = .Optional),
		wa_response2(&f),
	)
	testing.expect_value(t, zero_strict, Assertion_Error.Counter_Rollback)
	_, both_zero_relaxed := verify_assertion(
		wa_options(&f, previous = 0, policy = .Reject_Rollback, uv = .Optional),
		wa_response2(&f),
	)
	testing.expect_value(t, both_zero_relaxed, Assertion_Error.None)
	_, both_zero_strict := verify_assertion(
		wa_options(&f, previous = 0, policy = .Require_Increase, uv = .Optional),
		wa_response2(&f),
	)
	testing.expect_value(t, both_zero_strict, Assertion_Error.Counter_Rollback)
	_, first_nonzero := verify_assertion(
		wa_options(&f, previous = 0, policy = .Reject_Rollback),
		wa_response1(&f),
	)
	testing.expect_value(t, first_nonzero, Assertion_Error.None)
}

@(private, require_results)
wa_verify_client_text :: proc(raw: string, opts: Assertion_Options) -> Assertion_Error {
	return assertion_verify_client_data(transmute([]u8)string(raw), opts)
}

@(test)
test_webauthn_assertion_client_data_strict :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	opts := wa_options(&f)
	testing.expect_value(t, wa_verify_client_text(WA_C1, opts), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(WA_C2, opts), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"\u0077ebauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https:\/\/example.com"}`, opts,
	), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(
		`{"\u0074ype":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`, opts,
	), Assertion_Error.None)

	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`, opts,
	), Assertion_Error.Client_Type_Mismatch)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://evil.example"}`, opts,
	), Assertion_Error.Origin_Mismatch)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PFQ","origin":"https://example.com"}`, opts,
	), Assertion_Error.Challenge_Mismatch)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA=","origin":"https://example.com"}`, opts,
	), Assertion_Error.Challenge_Mismatch)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":true}`, opts,
	), Assertion_Error.Cross_Origin)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","topOrigin":"https://top.example"}`, opts,
	), Assertion_Error.Cross_Origin)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`, opts,
	), Assertion_Error.Duplicate_Field)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","origin":"https://example.com"}`, opts,
	), Assertion_Error.Duplicate_Field)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false,"crossOrigin":false}`, opts,
	), Assertion_Error.Duplicate_Field)
	testing.expect_value(t, wa_verify_client_text(
		`{"\u0074ype":"webauthn.get","type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`, opts,
	), Assertion_Error.Duplicate_Field)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA"}`, opts,
	), Assertion_Error.Invalid_Client_Data)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"} trailing`, opts,
	), Assertion_Error.Invalid_Client_Data)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","tokenBinding":{"status":"present"}}`, opts,
	), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","extra":1}`, opts,
	), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","chromium":{"nested":[1,true,null,"x",{"y":-2.5e+3}]}}`, opts,
	), Assertion_Error.None)
	testing.expect_value(t, wa_verify_client_text(
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","dupUnknown":1,"dupUnknown":2}`, opts,
	), Assertion_Error.None)
	nested_bad := []string{
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":{"a":1,}}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":[1,]}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":01}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"bad\q"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":[1,2}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]}`,
	}
	for raw in nested_bad {
		testing.expect_value(t, wa_verify_client_text(raw, opts), Assertion_Error.Invalid_Client_Data)
	}

	// Canonical base64url trailing-bit enforcement for a 16-byte zero challenge.
	zero_challenge_opts := opts
	zero_challenge: [16]u8
	zero_challenge_opts.challenge = zero_challenge[:]
	testing.expect_value(t, assertion_verify_client_data(
		transmute([]u8)string(
			`{"type":"webauthn.get","challenge":"AAAAAAAAAAAAAAAAAAAAAA","origin":"https://example.com"}`,
		),
		zero_challenge_opts,
	), Assertion_Error.None)
	testing.expect_value(t, assertion_verify_client_data(
		transmute([]u8)string(
			`{"type":"webauthn.get","challenge":"AAAAAAAAAAAAAAAAAAAAAB","origin":"https://example.com"}`,
		),
		zero_challenge_opts,
	), Assertion_Error.Challenge_Mismatch)
}

@(test)
test_webauthn_assertion_flags_credentials_and_signature_rejections :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	base_opts := wa_options(&f)

	cred_bad := wa_response1(&f)
	cred_bad.credential_id = transmute([]u8)string("cred-02")
	_, cerr := verify_assertion(base_opts, cred_bad)
	testing.expect_value(t, cerr, Assertion_Error.Credential_Mismatch)

	rp_bad_opts := base_opts
	rp_bad_opts.rp_id_hash[0] ~= 0xff
	_, rperr := verify_assertion(rp_bad_opts, wa_response1(&f))
	testing.expect_value(t, rperr, Assertion_Error.Rp_Id_Mismatch)

	_, short_err := verify_assertion(
		base_opts,
		Assertion_Response{
			credential_id      = transmute([]u8)string(WA_CREDENTIAL_ID),
			authenticator_data = f.ad1[:36],
			client_data_json   = transmute([]u8)string(WA_C1),
			signature          = f.sig1[:f.sig1_len],
		},
	)
	testing.expect_value(t, short_err, Assertion_Error.Invalid_Authenticator_Data)

	long_ad: [38]u8
	copy(long_ad[:37], f.ad1[:])
	long_resp := wa_response1(&f)
	long_resp.authenticator_data = long_ad[:]
	_, long_err := verify_assertion(base_opts, long_resp)
	testing.expect_value(t, long_err, Assertion_Error.Invalid_Authenticator_Data)

	flag_cases := []struct {
		flags: u8,
		want:  Assertion_Error,
	}{
		{0x1c, .User_Presence_Required},
		{0x5d, .Invalid_Flags}, // AT set
		{0x9d, .Unsupported_Extension}, // ED set
		{0x1f, .Invalid_Flags}, // reserved bit
		{0x15, .Invalid_Flags}, // BS without BE
	}
	for tc in flag_cases {
		ad := f.ad1
		ad[32] = tc.flags
		resp := wa_response1(&f)
		resp.authenticator_data = ad[:]
		_, ferr := verify_assertion(base_opts, resp)
		testing.expect_value(t, ferr, tc.want)
	}

	ed_long: [38]u8
	copy(ed_long[:37], f.ad1[:])
	ed_long[32] = 0x9d
	ed_resp := wa_response1(&f)
	ed_resp.authenticator_data = ed_long[:]
	_, ed_err := verify_assertion(base_opts, ed_resp)
	testing.expect_value(t, ed_err, Assertion_Error.Unsupported_Extension)

	sig_bad := wa_response1(&f)
	sig_buf := f.sig1
	sig_buf[10] ~= 0x01
	sig_bad.signature = sig_buf[:f.sig1_len]
	_, sig_err := verify_assertion(base_opts, sig_bad)
	testing.expect_value(t, sig_err, Assertion_Error.Invalid_Signature)

	empty_sig := wa_response1(&f)
	empty_sig.signature = nil
	_, empty_sig_err := verify_assertion(base_opts, empty_sig)
	testing.expect_value(t, empty_sig_err, Assertion_Error.Invalid_Signature)

	wrong_key_opts := base_opts
	wrong_key_opts.public_key = &f.pub2
	_, wrong_key_err := verify_assertion(wrong_key_opts, wa_response1(&f))
	testing.expect_value(t, wrong_key_err, Assertion_Error.Invalid_Signature)

	nil_key_opts := base_opts
	nil_key_opts.public_key = nil
	_, nil_key_err := verify_assertion(nil_key_opts, wa_response1(&f))
	testing.expect_value(t, nil_key_err, Assertion_Error.Invalid_Public_Key)

	bad_params := base_opts
	bad_params.origin = ""
	_, param_err := verify_assertion(bad_params, wa_response1(&f))
	testing.expect_value(t, param_err, Assertion_Error.Invalid_Params)

	tampered_ad := f.ad1
	tampered_ad[36] += 1
	tampered_resp := wa_response1(&f)
	tampered_resp.authenticator_data = tampered_ad[:]
	_, tampered_err := verify_assertion(base_opts, tampered_resp)
	testing.expect_value(t, tampered_err, Assertion_Error.Invalid_Signature)
}

@(test)
test_webauthn_assertion_rejects_invalid_option_enums :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	base := wa_options(&f)
	bad_policy := base
	bad_policy.previous_sign_count = 1000
	bad_policy.counter_policy = Counter_Policy(7)
	_, perr := verify_assertion(bad_policy, wa_response1(&f))
	testing.expect_value(t, perr, Assertion_Error.Invalid_Params)
	bad_sig := wa_response1(&f)
	bad_sig.signature = f.sig1[:1]
	_, serr := verify_assertion(bad_policy, bad_sig)
	testing.expect_value(t, serr, Assertion_Error.Invalid_Params)
	bad_uv := base
	bad_uv.user_verification = User_Verification(7)
	_, uverr := verify_assertion(bad_uv, wa_response1(&f))
	testing.expect_value(t, uverr, Assertion_Error.Invalid_Params)
}

@(test)
test_webauthn_assertion_bounds :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	base := wa_options(&f)

	challenge15: [15]u8
	challenge257: [257]u8
	short_challenge := base
	short_challenge.challenge = challenge15[:]
	_, err_short_challenge := verify_assertion(short_challenge, wa_response1(&f))
	testing.expect_value(t, err_short_challenge, Assertion_Error.Invalid_Params)
	long_challenge := base
	long_challenge.challenge = challenge257[:]
	_, err_long_challenge := verify_assertion(long_challenge, wa_response1(&f))
	testing.expect_value(t, err_long_challenge, Assertion_Error.Invalid_Params)
	max_challenge := base
	max_challenge.challenge = challenge257[:256]
	_, err_max_challenge := verify_assertion(max_challenge, wa_response1(&f))
	testing.expect_value(t, err_max_challenge, Assertion_Error.Challenge_Mismatch)

	empty_credential := base
	empty_credential.credential_id = nil
	_, err_empty_credential := verify_assertion(empty_credential, wa_response1(&f))
	testing.expect_value(t, err_empty_credential, Assertion_Error.Invalid_Params)
	credential1024: [1024]u8
	too_long_credential := base
	too_long_credential.credential_id = credential1024[:]
	_, err_long_credential := verify_assertion(too_long_credential, wa_response1(&f))
	testing.expect_value(t, err_long_credential, Assertion_Error.Invalid_Params)
	max_credential := base
	max_credential.credential_id = credential1024[:1023]
	_, err_max_credential := verify_assertion(max_credential, wa_response1(&f))
	testing.expect_value(t, err_max_credential, Assertion_Error.Credential_Mismatch)

	short_sig_resp := wa_response1(&f)
	short_sig_resp.signature = f.sig1[:7]
	_, err_short_sig := verify_assertion(base, short_sig_resp)
	testing.expect_value(t, err_short_sig, Assertion_Error.Invalid_Signature)
	long_sig: [73]u8
	copy(long_sig[:], f.sig1[:])
	long_sig_resp := wa_response1(&f)
	long_sig_resp.signature = long_sig[:]
	_, err_long_sig := verify_assertion(base, long_sig_resp)
	testing.expect_value(t, err_long_sig, Assertion_Error.Invalid_Signature)
}

@(test)
test_webauthn_assertion_zero_alloc_and_measure :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	opts := wa_options(&f, previous = 10)
	resp := wa_response1(&f)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	iters := 100
	verified := 0
	start := time.tick_now()
	for _ in 0 ..< iters {
		_, err := verify_assertion(opts, resp)
		if err == .None {
			verified += 1
		}
	}
	elapsed := time.tick_diff(start, time.tick_now())
	allocs := track.total_allocation_count
	context.allocator = old
	testing.expect_value(t, verified, iters)
	testing.expect_value(t, allocs, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	fmt.printfln(
		"webauthn assertion measure: iters=%d verified=%d allocs=%d ns=%d",
		iters, verified, allocs, elapsed,
	)
}
