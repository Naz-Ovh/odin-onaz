package webauthn

import "core:crypto/ecdsa"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"

@(private)
REG_TEST_ORIGIN :: "https://example.com"

@(private)
REG_TEST_CREDENTIAL_ID :: "cred-01"

@(private)
REG_TEST_PUB_HEX :: "043f7062eb0f7a522fb49d0ad356c29ace98b8ba952f1a1c8c62075cf045fa6083c17700f011be0b82a353ca3ab3ee7d8741beb24bb57cf3018e24179daad98a0f"

@(private)
REG_TEST_JSON :: `{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false}`

@(private)
REG_TEST_SPKI_PREFIX :: [26]u8{
	0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
	0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
}

@(private)
REG_TEST_AUTH_BYTES :: 512

@(private)
REG_Test_Fixture :: struct {
	auth_data: [REG_TEST_AUTH_BYTES]u8,
	auth_len:  int,
	cred_off:  int,
	cred_len:  int,
	cose_off:  int,
	cose_len:  int,
	pub:       [65]u8,
	rp_hash:   [32]u8,
	challenge: [16]u8,
	spki:      [91]u8,
}

@(private, require_results)
reg_test_hex_nibble :: proc(c: u8) -> (u8, bool) {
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
reg_test_hex_decode :: proc(hex: string, dst: []u8) {
	n := len(hex) / 2
	for i in 0 ..< n {
		hi, hi_ok := reg_test_hex_nibble(hex[2 * i])
		lo, lo_ok := reg_test_hex_nibble(hex[2 * i + 1])
		assert(hi_ok && lo_ok)
		dst[i] = (hi << 4) | lo
	}
}

@(private, require_results)
reg_test_encode_cose :: proc(dst, x, y: []u8) -> int {
	n := 0
	dst[n] = 0xa5
	dst[n + 1] = 0x01
	dst[n + 2] = 0x02
	dst[n + 3] = 0x03
	dst[n + 4] = 0x26
	dst[n + 5] = 0x20
	dst[n + 6] = 0x01
	dst[n + 7] = 0x21
	dst[n + 8] = 0x58
	dst[n + 9] = 0x20
	n += 10
	copy(dst[n:n + 32], x)
	n += 32
	dst[n] = 0x22
	dst[n + 1] = 0x58
	dst[n + 2] = 0x20
	n += 3
	copy(dst[n:n + 32], y)
	n += 32
	return n
}

@(private, require_results)
reg_test_fixture_init :: proc(f: ^REG_Test_Fixture) -> bool {
	reg_test_hex_decode(REG_TEST_PUB_HEX, f.pub[:])
	f.rp_hash = rp_id_hash("example.com")
	for i in 0 ..< len(f.challenge) {
		f.challenge[i] = u8(i + 1)
	}
	n := 0
	copy(f.auth_data[n:n + 32], f.rp_hash[:])
	n += 32
	f.auth_data[n] = 0x5d // UP | UV | BE | BS | AT
	n += 1
	f.auth_data[n] = 0
	f.auth_data[n + 1] = 0
	f.auth_data[n + 2] = 0
	f.auth_data[n + 3] = 42
	n += 4
	for i in 0 ..< 16 {
		f.auth_data[n + i] = u8(i)
	}
	n += 16
	f.cred_len = len(REG_TEST_CREDENTIAL_ID)
	f.auth_data[n] = u8(f.cred_len >> 8)
	f.auth_data[n + 1] = u8(f.cred_len)
	n += 2
	f.cred_off = n
	copy(f.auth_data[n:n + f.cred_len], transmute([]u8)string(REG_TEST_CREDENTIAL_ID))
	n += f.cred_len
	f.cose_off = n
	f.cose_len = reg_test_encode_cose(f.auth_data[n:], f.pub[1:33], f.pub[33:65])
	n += f.cose_len
	f.auth_len = n
	prefix := REG_TEST_SPKI_PREFIX
	copy(f.spki[:26], prefix[:])
	copy(f.spki[26:], f.pub[:])
	return f.auth_len == 139 && f.cose_len == 77
}

@(private, require_results)
reg_test_options :: proc(f: ^REG_Test_Fixture) -> Registration_Options {
	return Registration_Options{
		rp_id_hash         = f.rp_hash,
		origin             = REG_TEST_ORIGIN,
		challenge          = f.challenge[:],
		user_verification  = .Required,
		allow_cross_origin = false,
	}
}

@(private, require_results)
reg_test_response :: proc(f: ^REG_Test_Fixture) -> Registration_Response {
	return Registration_Response{
		client_data_json   = transmute([]u8)string(REG_TEST_JSON),
		authenticator_data = f.auth_data[:f.auth_len],
	}
}

@(private, require_results)
reg_test_check_json :: proc(f: ^REG_Test_Fixture, raw: string) -> Assertion_Error {
	resp := reg_test_response(f)
	resp.client_data_json = transmute([]u8)string(raw)
	_, err := verify_registration_none(reg_test_options(f), resp)
	return err
}

@(private, require_results)
reg_test_check_auth :: proc(f: ^REG_Test_Fixture, auth_data: []u8) -> Assertion_Error {
	resp := reg_test_response(f)
	resp.authenticator_data = auth_data
	_, err := verify_registration_none(reg_test_options(f), resp)
	return err
}

@(test)
test_webauthn_registration_none_valid :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	opts := reg_test_options(&f)
	res, err := verify_registration_none(opts, reg_test_response(&f))
	testing.expect_value(t, err, Assertion_Error.None)
	testing.expect_value(t, string(res.credential_id), REG_TEST_CREDENTIAL_ID)
	testing.expect_value(t, res.public_key, f.pub)
	testing.expect_value(t, res.flags, u8(0x5d))
	testing.expect_value(t, res.sign_count, u32(42))
	testing.expect(t, res.user_present && res.user_verified)
	testing.expect(t, res.backup_eligible && res.backup_state)
	for i in 0 ..< 16 {
		testing.expect_value(t, res.aaguid[i], u8(i))
	}

	alias_res, alias_err := verify_registration(opts, reg_test_response(&f))
	testing.expect_value(t, alias_err, Assertion_Error.None)
	testing.expect_value(t, alias_res.public_key, f.pub)

	bad_params := opts
	bad_params.origin = ""
	_, origin_err := verify_registration_none(bad_params, reg_test_response(&f))
	testing.expect_value(t, origin_err, Assertion_Error.Invalid_Params)
	bad_params = opts
	bad_params.challenge = f.challenge[:15]
	_, short_err := verify_registration_none(bad_params, reg_test_response(&f))
	testing.expect_value(t, short_err, Assertion_Error.Invalid_Params)
	bad_params = opts
	bad_params.user_verification = User_Verification(7)
	_, uv_err := verify_registration_none(bad_params, reg_test_response(&f))
	testing.expect_value(t, uv_err, Assertion_Error.Invalid_Params)
}

@(test)
test_webauthn_registration_client_data_strict :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	testing.expect_value(t, reg_test_check_json(&f, REG_TEST_JSON), Assertion_Error.None)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"\u0077ebauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https:\/\/example.com"}`,
		),
		Assertion_Error.None,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`,
		),
		Assertion_Error.Client_Type_Mismatch,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PFQ","origin":"https://example.com"}`,
		),
		Assertion_Error.Challenge_Mismatch,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://evil.example"}`,
		),
		Assertion_Error.Origin_Mismatch,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":true}`,
		),
		Assertion_Error.Cross_Origin,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","topOrigin":"https://top.example"}`,
		),
		Assertion_Error.Cross_Origin,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`,
		),
		Assertion_Error.Duplicate_Field,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":1}`,
		),
		Assertion_Error.Invalid_Client_Data,
	)
	testing.expect_value(
		t,
		reg_test_check_json(
			&f,
			`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"} trailing`,
		),
		Assertion_Error.Invalid_Client_Data,
	)

	cross_opts := reg_test_options(&f)
	cross_opts.allow_cross_origin = true
	cross_resp := reg_test_response(&f)
	cross_resp.client_data_json = transmute([]u8)string(
		`{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":true,"topOrigin":"https://top.example"}`,
	)
	_, cross_err := verify_registration_none(cross_opts, cross_resp)
	testing.expect_value(t, cross_err, Assertion_Error.None)
}

@(test)
test_webauthn_registration_auth_data_flags_and_bounds :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	base := reg_test_options(&f)

	ad := f.auth_data
	ad[32] = 0x5c // UP missing
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.User_Presence_Required)
	ad = f.auth_data
	ad[32] = 0x59 // UV missing
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.User_Verification_Required)
	optional := base
	optional.user_verification = .Optional
	optional_resp := reg_test_response(&f)
	optional_resp.authenticator_data = ad[:f.auth_len]
	_, optional_err := verify_registration_none(optional, optional_resp)
	testing.expect_value(t, optional_err, Assertion_Error.None)
	ad = f.auth_data
	ad[32] = 0x1d // AT missing
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Flags)
	ad = f.auth_data
	ad[32] = 0xdd // ED set
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Unsupported_Extension)
	ad = f.auth_data
	ad[32] = 0x5f // reserved bit
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Flags)
	ad = f.auth_data
	ad[32] = 0x55 // BS without BE
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Flags)
	ad = f.auth_data
	ad[0] ~= 0xff
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Rp_Id_Mismatch)

	testing.expect_value(t, reg_test_check_auth(&f, f.auth_data[:36]), Assertion_Error.Invalid_Authenticator_Data)
	testing.expect_value(t, reg_test_check_auth(&f, f.auth_data[:54]), Assertion_Error.Invalid_Authenticator_Data)
	ad = f.auth_data
	ad[53] = 0
	ad[54] = 0
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Authenticator_Data)
	ad = f.auth_data
	ad[53] = 0x04
	ad[54] = 0x00
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Authenticator_Data)
	ad = f.auth_data
	ad[53] = 0
	ad[54] = 200
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Authenticator_Data)
	ad = f.auth_data
	ad[f.auth_len] = 0
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len + 1]), Assertion_Error.Invalid_Authenticator_Data)
}

@(test)
test_webauthn_registration_cose_strict :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	base := f.cose_off

	ad := f.auth_data
	ad[base + 2] = 0x03 // kty != 2
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base + 4] = 0x27 // alg = -8
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base + 6] = 0x02 // crv != 1
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base + 3] = 0x01 // duplicate kty label
	ad[base + 4] = 0x02
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base] = 0xa4 // map length != 5
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Authenticator_Data)
	ad = f.auth_data
	ad[base + 1] = 0x04 // unknown key label
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base + 8] = 0x78 // x is not a byte string
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[base + 9] = 0x1f // x length 31
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	for i in 0 ..< 32 {
		ad[base + 10 + i] = 0
		ad[base + 45 + i] = 0
	}
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len]), Assertion_Error.Invalid_Public_Key)
	ad = f.auth_data
	ad[f.auth_len] = 0
	testing.expect_value(t, reg_test_check_auth(&f, ad[:f.auth_len + 1]), Assertion_Error.Invalid_Authenticator_Data)

	cose := f.auth_data[base:base + f.cose_len]
	non_minimal: [128]u8
	non_minimal[0] = cose[0]
	non_minimal[1] = cose[1]
	non_minimal[2] = 0x18
	non_minimal[3] = cose[2]
	copy(non_minimal[4:], cose[3:f.cose_len])
	_, non_minimal_err := registration_parse_cose_key(non_minimal[:f.cose_len + 1])
	testing.expect_value(t, non_minimal_err, Assertion_Error.Invalid_Authenticator_Data)
}

@(test)
test_webauthn_registration_parse_p256_spki :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	key, ok := parse_p256_spki(f.spki[:])
	testing.expect(t, ok)
	testing.expect_value(t, key, f.pub)
	parsed: ecdsa.Public_Key
	testing.expect(t, ecdsa.public_key_set_bytes(&parsed, .SECP256R1, key[:]))

	_, short_ok := parse_p256_spki(f.spki[:90])
	testing.expect(t, !short_ok)
	long_spki: [92]u8
	copy(long_spki[:91], f.spki[:])
	_, long_ok := parse_p256_spki(long_spki[:])
	testing.expect(t, !long_ok)
	bad_prefix := f.spki
	bad_prefix[0] = 0x31
	_, prefix_ok := parse_p256_spki(bad_prefix[:])
	testing.expect(t, !prefix_ok)
	bad_oid := f.spki
	bad_oid[12] = 0x03
	_, oid_ok := parse_p256_spki(bad_oid[:])
	testing.expect(t, !oid_ok)
	bad_prefix_tag := f.spki
	bad_prefix_tag[26] = 0x02
	_, tag_ok := parse_p256_spki(bad_prefix_tag[:])
	testing.expect(t, !tag_ok)
	off_curve := f.spki
	for i in 26 ..< 91 {
		off_curve[i] = 0
	}
	_, off_ok := parse_p256_spki(off_curve[:])
	testing.expect(t, !off_ok)
}

@(test)
test_webauthn_registration_zero_alloc_and_measure :: proc(t: ^testing.T) {
	f: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&f))
	opts := reg_test_options(&f)
	resp := reg_test_response(&f)
	spki := f.spki
	expected_pub := f.pub

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	iters := 100
	verified := 0
	parsed := 0
	start := time.tick_now()
	for _ in 0 ..< iters {
		res, err := verify_registration_none(opts, resp)
		if err == .None && res.public_key == expected_pub {
			verified += 1
		}
		key, ok := parse_p256_spki(spki[:])
		if ok && key == expected_pub {
			parsed += 1
		}
	}
	elapsed := time.tick_diff(start, time.tick_now())
	allocs := track.total_allocation_count
	context.allocator = old
	testing.expect_value(t, verified, iters)
	testing.expect_value(t, parsed, iters)
	testing.expect_value(t, allocs, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	fmt.printfln(
		"webauthn registration measure: iters=%d verified=%d parsed=%d allocs=%d ns=%d",
		iters, verified, parsed, allocs, elapsed,
	)
}
