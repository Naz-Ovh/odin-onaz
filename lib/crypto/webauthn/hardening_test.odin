package webauthn

import "core:mem"
import "core:testing"

// Hardening corpus for malformed WebAuthn inputs and allocator discipline.
// Fixtures and hex helpers are shared with the sibling assertion/registration
// tests so this file stays focused on malformed and boundary inputs.

@(private)
HARD_CLIENT_CAP :: ASSERTION_CLIENT_DATA_MAX_BYTES

@(private)
HARD_MUTATION_SEED :: u32(0x9e3779b9)

@(private, require_results)
hard_next_u32 :: proc(state: ^u32) -> u32 {
	x := state^
	if x == 0 {
		x = HARD_MUTATION_SEED
	}
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

@(private, require_results)
hard_client_opts :: proc(f: ^WA_Fixture, rf: ^REG_Test_Fixture) -> (ao: Assertion_Options, ro: Registration_Options) {
	ao = wa_options(f, uv = .Optional)
	ro = reg_test_options(rf)
	return
}

@(private)
hard_init_both :: proc(t: ^testing.T) -> (f: WA_Fixture, rf: REG_Test_Fixture) {
	testing.expect(t, wa_fixture_init(&f))
	testing.expect(t, reg_test_fixture_init(&rf))
	return
}

@(private, require_results)
hard_begin_track :: proc(track: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(track, context.allocator)
	old := context.allocator
	context.allocator = mem.tracking_allocator(track)
	return old
}

@(private)
hard_finish_track :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, old: mem.Allocator, bad: int) {
	allocs := track.total_allocation_count
	mapped := len(track.allocation_map)
	context.allocator = old
	testing.expect_value(t, bad, 0)
	testing.expect_value(t, allocs, i64(0))
	testing.expect_value(t, mapped, 0)
}

@(private, require_results)
hard_make_client_json :: proc(buf: []u8, depth: int) -> []u8 {
	prefix := `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":`
	n := copy(buf, transmute([]u8)string(prefix))
	for _ in 0 ..< depth {
		buf[n] = '['
		n += 1
	}
	buf[n] = '1'
	n += 1
	for _ in 0 ..< depth {
		buf[n] = ']'
		n += 1
	}
	buf[n] = '}'
	n += 1
	return buf[:n]
}

@(test)
test_webauthn_hardening_client_data_json :: proc(t: ^testing.T) {
	f, rf := hard_init_both(t)
	ao, ro := hard_client_opts(&f, &rf)
	bad_literal := []string{
		"", "   ", "{", "}", "[]",
		`{"type":"webauthn.get"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com",}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"a` + "\x01" + `b"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"a` + "\n" + `b"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"\uD800"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"\uD800\u0041"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"\uDC00"}`,
		WA_C1 + " trailing", WA_C1 + "{}", WA_C1 + " null",
	}
	bad := 0
	for raw in bad_literal {
		if assertion_verify_client_data(transmute([]u8)string(raw), ao) == .None {
			bad += 1
		}
	}
	// Valid surrogate pairs in an unknown field are accepted without allocation.
	valid_pair := `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"\uD83D\uDE00"}`
	if assertion_verify_client_data(transmute([]u8)string(valid_pair), ao) != .None {
		bad += 1
	}
	dup_cases := []string{
		`{"type":"webauthn.get","type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","origin":"https://example.com"}`,
		`{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false,"crossOrigin":false}`,
		`{"\u0074ype":"webauthn.get","type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`,
	}
	for raw in dup_cases {
		if assertion_verify_client_data(transmute([]u8)string(raw), ao) != .Duplicate_Field {
			bad += 1
		}
	}
	if assertion_verify_client_data(transmute([]u8)string(REG_TEST_JSON), ao) != .Client_Type_Mismatch {
		bad += 1
	}
	nest_buf: [1024]u8
	if assertion_verify_client_data(hard_make_client_json(nest_buf[:], 32), ao) != .None {
		bad += 1
	}
	for depth in ([2]int{33, 200}) {
		if assertion_verify_client_data(hard_make_client_json(nest_buf[:], depth), ao) != .Invalid_Client_Data {
			bad += 1
		}
	}
	utf8_buf: [512]u8
	prefix := `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","x":"`
	n := copy(utf8_buf[:], transmute([]u8)string(prefix))
	copy(utf8_buf[n:], []u8{0xc0, 0xaf, '"', '}'})
	if assertion_verify_client_data(utf8_buf[:n + 4], ao) != .Invalid_Client_Data {
		bad += 1
	}
	copy(utf8_buf[n:], []u8{0xed, 0xa0, 0x80, '"', '}'})
	if assertion_verify_client_data(utf8_buf[:n + 5], ao) != .Invalid_Client_Data {
		bad += 1
	}
	cap_buf: [HARD_CLIENT_CAP + 2]u8
	base_len := copy(cap_buf[:], transmute([]u8)string(WA_C1))
	for i in base_len ..< HARD_CLIENT_CAP + 1 {
		cap_buf[i] = ' '
	}
	if assertion_verify_client_data(cap_buf[:HARD_CLIENT_CAP], ao) != .None {
		bad += 1
	}
	if assertion_verify_client_data(cap_buf[:HARD_CLIENT_CAP + 1], ao) != .Invalid_Client_Data {
		bad += 1
	}
	field_buf: [3000]u8
	fn := copy(field_buf[:], transmute([]u8)string(`{"type":"`))
	for i in 0 ..< 2049 {
		field_buf[fn + i] = 'a'
	}
	fn += 2049
	field_buf[fn] = '"'
	field_buf[fn + 1] = ','
	fn += 2
	fn += copy(field_buf[fn:], transmute([]u8)string(`"challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com"}`))
	if assertion_verify_client_data(field_buf[:fn], ao) != .Field_Too_Long {
		bad += 1
	}
	if registration_verify_client_data(transmute([]u8)string(REG_TEST_JSON), ro) != .None {
		bad += 1
	}
	testing.expect_value(t, bad, 0)
}

@(test)
test_webauthn_hardening_client_data_mutations :: proc(t: ^testing.T) {
	f, rf := hard_init_both(t)
	ao, ro := hard_client_opts(&f, &rf)

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	state := HARD_MUTATION_SEED
	buf: [1024]u8
	calls := 0
	for i in 0 ..< 1500 {
		base := WA_C1
		if i % 2 == 1 {
			base = REG_TEST_JSON
		}
		n := copy(buf[:], transmute([]u8)string(base))
		mut_count := int(hard_next_u32(&state) % 5) + 1
		for _ in 0 ..< mut_count {
			pos := int(hard_next_u32(&state) % u32(n))
			buf[pos] ~= u8(hard_next_u32(&state))
		}
		extra := int(hard_next_u32(&state) % 9)
		for _ in 0 ..< extra {
			if n < len(buf) {
				buf[n] = u8(hard_next_u32(&state))
				n += 1
			}
		}
		if i % 3 == 0 {
			n = int(hard_next_u32(&state) % u32(n + 1))
		}
		if i % 2 == 0 {
			_ = assertion_verify_client_data(buf[:n], ao)
		} else {
			_ = registration_verify_client_data(buf[:n], ro)
		}
		calls += 1
	}
	allocs := track.total_allocation_count
	mapped := len(track.allocation_map)
	context.allocator = old
	testing.expect_value(t, calls, 1500)
	testing.expect_value(t, allocs, i64(0))
	testing.expect_value(t, mapped, 0)
}

@(test)
test_webauthn_hardening_auth_data_truncations :: proc(t: ^testing.T) {
	f, rf := hard_init_both(t)
	ao := wa_options(&f, previous = 0)
	ro := reg_test_options(&rf)

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	long_ad: [100]u8
	copy(long_ad[:37], f.ad1[:])
	assertion_resp := wa_response1(&f)
	for n in 0 ..< 101 {
		assertion_resp.authenticator_data = long_ad[:n]
		_, err := verify_assertion(ao, assertion_resp)
		want: Assertion_Error = .Invalid_Authenticator_Data
		if n == 37 { want = .None }
		if err != want { bad += 1 }
	}
	reg_resp := reg_test_response(&rf)
	for n in 0 ..< 101 {
		reg_resp.authenticator_data = rf.auth_data[:n]
		_, err := verify_registration_none(ro, reg_resp)
		if err != .Invalid_Authenticator_Data { bad += 1 }
	}
	// Sweep every flag byte through both verifiers without panicking.
	for raw_flags in 0 ..< 256 {
		ad := f.ad1
		ad[32] = u8(raw_flags)
		resp := wa_response1(&f)
		resp.authenticator_data = ad[:]
		_, _ = verify_assertion_es256(ao, resp)
		rad := rf.auth_data
		rad[32] = u8(raw_flags)
		rresp := reg_test_response(&rf)
		rresp.authenticator_data = rad[:rf.auth_len]
		_, _ = verify_registration_none(ro, rresp)
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_auth_data_flags :: proc(t: ^testing.T) {
	f, rf := hard_init_both(t)
	ao := wa_options(&f, previous = 0)
	ro := reg_test_options(&rf)

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	assertion_cases := []struct {
		flags: u8,
		want:  Assertion_Error,
	}{
		{0x1d, .None},
		{0x1c, .User_Presence_Required},
		{0x01, .User_Verification_Required},
		{0x9d, .Unsupported_Extension},
		{0x5d, .Invalid_Flags},
		{0x1f, .Invalid_Flags},
		{0x15, .Invalid_Flags},
		{0x19, .User_Verification_Required},
		{0x09, .User_Verification_Required},
	}
	for tc in assertion_cases {
		ad := f.ad1
		ad[32] = tc.flags
		resp := wa_response1(&f)
		resp.authenticator_data = ad[:]
		_, err := verify_assertion(ao, resp)
		if err != tc.want {
			bad += 1
		}
	}
	registration_cases := []struct {
		flags: u8,
		want:  Assertion_Error,
	}{
		{0x5d, .None},
		{0x5c, .User_Presence_Required},
		{0x59, .User_Verification_Required},
		{0xdd, .Unsupported_Extension},
		{0x1d, .Invalid_Flags},
		{0x5f, .Invalid_Flags},
		{0x55, .Invalid_Flags},
		{0x15, .Invalid_Flags},
	}
	for tc in registration_cases {
		ad := rf.auth_data
		ad[32] = tc.flags
		resp := reg_test_response(&rf)
		resp.authenticator_data = ad[:rf.auth_len]
		_, err := verify_registration_none(ro, resp)
		if err != tc.want {
			bad += 1
		}
	}
	optional := ro
	optional.user_verification = .Optional
	ad := rf.auth_data
	ad[32] = 0x59
	resp := reg_test_response(&rf)
	resp.authenticator_data = ad[:rf.auth_len]
	if _, err := verify_registration_none(optional, resp); err != .None {
		bad += 1
	}
	hard_finish_track(t, &track, old, bad)
}

@(private, require_results)
hard_build_reg_auth :: proc(
	dst: []u8,
	rf: ^REG_Test_Fixture,
	cred_len: int,
	extra: int = 0,
) -> []u8 {
	n := copy(dst, rf.auth_data[:55])
	dst[53] = u8(cred_len >> 8)
	dst[54] = u8(cred_len & 0xff)
	if cred_len < 0 || cred_len > 1023 {
		return dst[:n]
	}
	for i in 0 ..< cred_len {
		if n >= len(dst) {
			return dst[:n]
		}
		dst[n] = u8(i * 7 + 3)
		n += 1
	}
	cose_len := rf.auth_len - rf.cose_off
	if n + cose_len + extra > len(dst) {
		return dst[:n]
	}
	copy(dst[n:], rf.auth_data[rf.cose_off:rf.auth_len])
	n += cose_len
	for i in 0 ..< extra {
		dst[n] = u8(i + 1)
		n += 1
	}
	return dst[:n]
}

@(test)
test_webauthn_hardening_credential_length_and_trailing :: proc(t: ^testing.T) {
	rf: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&rf))
	ro := reg_test_options(&rf)

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	buf: [1300]u8
	length_cases := []struct {
		cred_len: int,
		want:     Assertion_Error,
	}{
		{0, .Invalid_Authenticator_Data},
		{1, .None},
		{1023, .None},
		{1024, .Invalid_Authenticator_Data},
		{65535, .Invalid_Authenticator_Data},
	}
	for tc in length_cases {
		auth := hard_build_reg_auth(buf[:], &rf, tc.cred_len)
		resp := reg_test_response(&rf)
		resp.authenticator_data = auth
		res, err := verify_registration_none(ro, resp)
		if err != tc.want {
			bad += 1
		}
		if err == .None && len(res.credential_id) != tc.cred_len {
			bad += 1
		}
	}
	for extra in ([4]int{1, 2, 8, 77}) {
		auth := hard_build_reg_auth(buf[:], &rf, 7, extra)
		resp := reg_test_response(&rf)
		resp.authenticator_data = auth
		_, err := verify_registration_none(ro, resp)
		if err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_cbor_head :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	empty: [1]u8
	if _, _, _, err := registration_cbor_head(empty[:0], 0); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	buf: [16]u8
	if _, _, _, err := registration_cbor_head(buf[:], -1); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	if _, _, _, err := registration_cbor_head(buf[:], len(buf)); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	for ai in 0 ..< 32 {
		buf = {}
		buf[0] = u8(ai)
		_, arg, next, err := registration_cbor_head(buf[:], 0)
		if ai <= 23 {
			if err != .None || arg != u64(ai) || next != 1 {
				bad += 1
			}
			continue
		}
		if err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	noncanonical := []string{
		"\x18\x17",
		"\x19\x00\xff",
		"\x1a\x00\x00\xff\xff",
		"\x1b\x00\x00\x00\x00\xff\xff\xff\xff",
		"\x1c",
		"\x1d",
		"\x1e",
		"\x1f",
	}
	for raw in noncanonical {
		if _, _, _, err := registration_cbor_head(transmute([]u8)string(raw), 0); err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	valid_heads := []struct {
		raw:  string,
		arg:  u64,
		next: int,
	}{
		{"\x18\x18", 24, 2},
		{"\x19\x01\x00", 256, 3},
		{"\x1a\x00\x01\x00\x00", 65536, 5},
		{"\x1b\x00\x00\x00\x01\x00\x00\x00\x00", 0x100000000, 9},
	}
	for tc in valid_heads {
		_, arg, next, err := registration_cbor_head(transmute([]u8)string(tc.raw), 0)
		if err != .None || arg != tc.arg || next != tc.next {
			bad += 1
		}
	}
	// Every prefix truncation of a multi-byte head must fail cleanly.
	full := []u8{0x1b, 0, 0, 0, 1, 0, 0, 0, 0}
	for n in 0 ..< len(full) {
		if _, _, _, err := registration_cbor_head(full[:n], 0); err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_cose_key_corpus :: proc(t: ^testing.T) {
	rf: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&rf))

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	valid_cose := rf.auth_data[rf.cose_off:rf.auth_len]
	mut: [160]u8
	copy(mut[:], valid_cose)
	if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .None {
		bad += 1
	}
	duplicate_labels := []struct {
		offset: int,
		label:  u8,
	}{
		{1, 0x03},
		{3, 0x01},
		{5, 0x01},
		{7, 0x01},
		{42, 0x01},
	}
	for tc in duplicate_labels {
		copy(mut[:], valid_cose)
		mut[tc.offset] = tc.label
		if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .Invalid_Public_Key {
			bad += 1
		}
	}
	for val in ([4]u8{0x00, 0x01, 0x03, 0x05}) {
		copy(mut[:], valid_cose)
		mut[2] = val
		if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .Invalid_Public_Key {
			bad += 1
		}
	}
	for val in ([4]u8{0x00, 0x24, 0x27, 0x38}) {
		copy(mut[:], valid_cose)
		mut[4] = val
		if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .Invalid_Public_Key {
			bad += 1
		}
	}
	for val in ([4]u8{0x00, 0x02, 0x03, 0x20}) {
		copy(mut[:], valid_cose)
		mut[6] = val
		if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .Invalid_Public_Key {
			bad += 1
		}
	}
	for val in ([4]u8{0xa4, 0xa6, 0xb8, 0xbf}) {
		copy(mut[:], valid_cose)
		mut[0] = val
		if _, err := registration_parse_cose_key(mut[:len(valid_cose)]); err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	// Non-canonical CBOR encodings embedded in an otherwise valid key map.
	copy(mut[:2], transmute([]u8)string("\xa5\x18"))
	mut[2] = 0x01
	copy(mut[3:], valid_cose[2:])
	if _, err := registration_parse_cose_key(mut[:len(valid_cose) + 1]); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	copy(mut[:6], valid_cose[:6])
	mut[6] = 0x18
	mut[7] = 0x01
	copy(mut[8:], valid_cose[7:])
	if _, err := registration_parse_cose_key(mut[:len(valid_cose) + 1]); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	copy(mut[:8], valid_cose[:8])
	mut[8] = 0x59
	mut[9] = 0x00
	mut[10] = 0x20
	copy(mut[11:], valid_cose[10:])
	if _, err := registration_parse_cose_key(mut[:len(valid_cose) + 1]); err != .Invalid_Authenticator_Data {
		bad += 1
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_cose_coords_and_trailing :: proc(t: ^testing.T) {
	rf: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&rf))

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	valid_cose := rf.auth_data[rf.cose_off:rf.auth_len]
	mut: [160]u8
	// Off-curve and point-at-infinity coordinate sets.
	zeros: [32]u8
	ones: [32]u8
	for i in 0 ..< 32 {
		ones[i] = 0xff
	}
	x := rf.pub[1:33]
	y := rf.pub[33:65]
	coord_cases := []struct {
		cx: [32]u8,
		cy: [32]u8,
	}{
		{zeros, zeros},
		{ones, ones},
		{ones, {}},
		{{}, ones},
	}
	for tc in coord_cases {
		cx := tc.cx
		cy := tc.cy
		n := reg_test_encode_cose(mut[:], cx[:], cy[:])
		if _, err := registration_parse_cose_key(mut[:n]); err != .Invalid_Public_Key {
			bad += 1
		}
	}
	n := reg_test_encode_cose(mut[:], y, x)
	if _, err := registration_parse_cose_key(mut[:n]); err != .Invalid_Public_Key {
		bad += 1
	}
	n = reg_test_encode_cose(mut[:], x, y)
	got_key, got_err := registration_parse_cose_key(mut[:n])
	if got_err != .None || got_key != rf.pub {
		bad += 1
	}
	for extra in 1 ..= 5 {
		copy(mut[:], valid_cose)
		for i in 0 ..< extra {
			mut[len(valid_cose) + i] = u8(i)
		}
		if _, err := registration_parse_cose_key(mut[:len(valid_cose) + extra]); err != .Invalid_Authenticator_Data {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_der_signatures :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	ao := wa_options(&f, previous = 0)
	resp := wa_response1(&f)
	high_s_hex := "304502201f2e0d6b27851bc279649a1e9255b9920eb2f2a29ce98808c9ce384a18be4a4b022100db0d99257a60c52dba54229417e3bb9223d92025a1467a658485e70fa6928f6b"
	high_s: [80]u8
	high_s_len := len(wa_hex_decode(high_s_hex, high_s[:]))

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	if _, err := verify_assertion(ao, resp); err != .None {
		bad += 1
	}
	resp.signature = high_s[:high_s_len]
	if _, err := verify_assertion(ao, resp); err != .None {
		bad += 1
	}
	malformed := []string{
		"",
		"3000",
		"3006020101020102",
		"3006020100020100",
		"3106020101020102",
		"3080020101020102",
		"30060201010201",
		"300602010102010200",
		"300702020001020101",
		"3006020181020102",
		"30050200020101",
		"300702020080020101",
	}
	sig_buf: [120]u8
	for raw in malformed {
		n := len(wa_hex_decode(raw, sig_buf[:]))
		resp.signature = sig_buf[:n]
		if _, err := verify_assertion(ao, resp); err != .Invalid_Signature {
			bad += 1
		}
	}
	for n in 0 ..= 72 {
		for fill in ([3]u8{0x00, 0xff, 0x30}) {
			for i in 0 ..< n {
				sig_buf[i] = fill
			}
			resp.signature = sig_buf[:n]
			if _, err := verify_assertion(ao, resp); err != .Invalid_Signature {
				bad += 1
			}
		}
	}
	for n in 0 ..< f.sig1_len {
		resp.signature = f.sig1[:n]
		if _, err := verify_assertion(ao, resp); err != .Invalid_Signature {
			bad += 1
		}
	}
	sig73: [73]u8
	copy(sig73[:], f.sig1[:f.sig1_len])
	resp.signature = sig73[:]
	if _, err := verify_assertion(ao, resp); err != .Invalid_Signature {
		bad += 1
	}
	resp.signature = nil
	if _, err := verify_assertion(ao, resp); err != .Invalid_Signature {
		bad += 1
	}

	state := HARD_MUTATION_SEED
	for _ in 0 ..< 1000 {
		n := int(hard_next_u32(&state) % 73)
		copy(sig_buf[:], f.sig1[:f.sig1_len])
		for i in 0 ..< n {
			sig_buf[i] = u8(hard_next_u32(&state))
		}
		mutations := int(hard_next_u32(&state) % 4) + 1
		for _ in 0 ..< mutations {
			if n > 0 {
				pos := int(hard_next_u32(&state) % u32(n))
				sig_buf[pos] ~= u8(hard_next_u32(&state))
			}
		}
		resp.signature = sig_buf[:n]
		_, err := verify_assertion(ao, resp)
		if err != .None && err != .Invalid_Signature {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_assertion_credential_length :: proc(t: ^testing.T) {
	f: WA_Fixture
	testing.expect(t, wa_fixture_init(&f))
	ao := wa_options(&f, previous = 0)

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	cred_buf: [1024]u8
	cases := []struct {
		length: int,
		want:   Assertion_Error,
	}{
		{0, .Invalid_Params},
		{1, .Credential_Mismatch},
		{1023, .Credential_Mismatch},
		{1024, .Invalid_Params},
	}
	for tc in cases {
		options := ao
		options.credential_id = cred_buf[:tc.length]
		_, err := verify_assertion(options, wa_response1(&f))
		if err != tc.want {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}

@(test)
test_webauthn_hardening_parse_p256_spki :: proc(t: ^testing.T) {
	rf: REG_Test_Fixture
	testing.expect(t, reg_test_fixture_init(&rf))

	track: mem.Tracking_Allocator
	old := hard_begin_track(&track)
	defer mem.tracking_allocator_destroy(&track)

	bad := 0
	buf: [100]u8
	copy(buf[:91], rf.spki[:])
	for n in 0 ..= 100 {
		_, length_ok := parse_p256_spki(buf[:n])
		if length_ok != (n == 91) {
			bad += 1
		}
	}
	valid_key, valid_ok := parse_p256_spki(buf[:91])
	if !valid_ok || valid_key != rf.pub {
		bad += 1
	}
	for idx in 0 ..= 26 {
		for mask in ([3]u8{0x01, 0x40, 0x80}) {
			probe := rf.spki
			probe[idx] ~= mask
			if _, prefix_ok := parse_p256_spki(probe[:]); prefix_ok {
				bad += 1
			}
		}
	}
	off_buf: [91]u8
	copy(off_buf[:26], rf.spki[:26])
	for i in 26 ..< 91 {
		off_buf[i] = 0
	}
	if _, zero_ok := parse_p256_spki(off_buf[:]); zero_ok {
		bad += 1
	}
	off_buf[26] = 0x02
	if _, tag_ok := parse_p256_spki(off_buf[:]); tag_ok {
		bad += 1
	}
	off_buf = rf.spki
	for i in 45 ..< 91 {
		off_buf[i] = 0xff
	}
	if _, ones_ok := parse_p256_spki(off_buf[:]); ones_ok {
		bad += 1
	}
	for i in 26 ..< 91 {
		probe := rf.spki
		probe[i] ~= 0x01
		candidate, candidate_ok := parse_p256_spki(probe[:])
		if candidate_ok && !assertion_bytes_equal(candidate[:], probe[26:]) {
			bad += 1
		}
	}
	state := HARD_MUTATION_SEED
	for _ in 0 ..< 1000 {
		copy(buf[:91], rf.spki[:])
		mut_count := int(hard_next_u32(&state) % 4) + 1
		for _ in 0 ..< mut_count {
			pos := int(hard_next_u32(&state) % 91)
			buf[pos] ~= u8(hard_next_u32(&state))
		}
		candidate, candidate_ok := parse_p256_spki(buf[:91])
		if candidate_ok && !assertion_bytes_equal(candidate[:], buf[26:91]) {
			bad += 1
		}
	}
	hard_finish_track(t, &track, old, bad)
}
