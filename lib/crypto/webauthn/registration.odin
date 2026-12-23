package webauthn

import "core:crypto/ecdsa"
import "core:unicode/utf8"

// Opt-in, defensive WebAuthn "none" registration verification. It verifies
// clientDataJSON and attestedCredentialData for one registration and returns
// the canonical P-256 credential public key; it stores no keys or counters.

@(private)
REGISTRATION_ALLOWED_FLAGS :: u8(0x5d) // UP | UV | BE | BS | AT

@(private)
REGISTRATION_ATTESTED_HEADER_BYTES :: 18 // AAGUID (16) + credentialIdLength (2)

@(private)
REGISTRATION_CREDENTIAL_ID_MAX_BYTES :: 1023

@(private)
REGISTRATION_SEEN_TOP_ORIGIN :: u8(16)

@(private)
REGISTRATION_COSE_SEEN_KTY :: u8(1)

@(private)
REGISTRATION_COSE_SEEN_ALG :: u8(2)

@(private)
REGISTRATION_COSE_SEEN_CRV :: u8(4)

@(private)
REGISTRATION_COSE_SEEN_X :: u8(8)

@(private)
REGISTRATION_COSE_SEEN_Y :: u8(16)

@(private)
REGISTRATION_COSE_ALL_SEEN :: u8(31)

@(private)
REGISTRATION_SPKI_P256_PREFIX :: [26]u8{
	0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
	0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
}

@(private)
REGISTRATION_SPKI_P256_BYTES :: 91

// Registration_Options contains caller-pinned trust data and local policy.
Registration_Options :: struct {
	rp_id_hash:         [32]u8,
	origin:             string,
	challenge:          []u8,
	user_verification:  User_Verification,
	allow_cross_origin: bool,
}

// Registration_Response is one borrowed WebAuthn registration payload.
Registration_Response :: struct {
	client_data_json:   []u8,
	authenticator_data: []u8,
}

// Registration_Result reports the verified credential and authenticator data.
// credential_id borrows the response authenticator_data buffer.
Registration_Result :: struct {
	credential_id:   []u8,
	public_key:      [65]u8,
	aaguid:          [16]u8,
	flags:           u8,
	sign_count:      u32,
	user_present:    bool,
	user_verified:   bool,
	backup_eligible: bool,
	backup_state:    bool,
}

@(private, require_results)
registration_verify_client_data :: proc(
	raw: []u8,
	options: Registration_Options,
) -> Assertion_Error {
	if len(raw) == 0 || len(raw) > ASSERTION_CLIENT_DATA_MAX_BYTES {
		return .Invalid_Client_Data
	}
	if !utf8.valid_string(string(raw)) {
		return .Invalid_Client_Data
	}
	key_buf: [ASSERTION_KEY_MAX_BYTES]u8
	value_buf: [ASSERTION_FIELD_MAX_BYTES]u8
	pos := assertion_json_skip_ws(raw, 0)
	if pos >= len(raw) || raw[pos] != '{' {
		return .Invalid_Client_Data
	}
	pos = assertion_json_skip_ws(raw, pos + 1)
	if pos < len(raw) && raw[pos] == '}' {
		return .Invalid_Client_Data
	}
	seen: u8 = 0
	for {
		pos = assertion_json_skip_ws(raw, pos)
		if pos >= len(raw) || raw[pos] != '"' {
			return .Invalid_Client_Data
		}
		key_n, key_next, kerr := assertion_json_string(raw, pos, key_buf[:])
		if kerr != .None {
			return kerr
		}
		key := string(key_buf[:key_n])
		pos = assertion_json_skip_ws(raw, key_next)
		if pos >= len(raw) || raw[pos] != ':' {
			return .Invalid_Client_Data
		}
		pos = assertion_json_skip_ws(raw, pos + 1)
		switch key {
		case "type":
			if seen & ASSERTION_SEEN_TYPE != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_TYPE
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if text != "webauthn.create" { return .Client_Type_Mismatch }
		case "challenge":
			if seen & ASSERTION_SEEN_CHALLENGE != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_CHALLENGE
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if !assertion_b64url_matches(text, options.challenge) { return .Challenge_Mismatch }
		case "origin":
			if seen & ASSERTION_SEEN_ORIGIN != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_ORIGIN
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if text != options.origin { return .Origin_Mismatch }
		case "crossOrigin":
			if seen & ASSERTION_SEEN_CROSS_ORIGIN != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_CROSS_ORIGIN
			if assertion_json_literal(raw, pos, "true") {
				if !options.allow_cross_origin { return .Cross_Origin }
				pos += 4
			} else if assertion_json_literal(raw, pos, "false") {
				pos += 5
			} else {
				return .Invalid_Client_Data
			}
		case "topOrigin":
			if !options.allow_cross_origin { return .Cross_Origin }
			if seen & REGISTRATION_SEEN_TOP_ORIGIN != 0 { return .Duplicate_Field }
			seen |= REGISTRATION_SEEN_TOP_ORIGIN
			_, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
		case:
			next, value_err := assertion_json_skip_value(raw, pos, 0)
			if value_err != .None { return value_err }
			pos = next
		}
		pos = assertion_json_skip_ws(raw, pos)
		if pos >= len(raw) { return .Invalid_Client_Data }
		switch raw[pos] {
		case ',':
			pos = assertion_json_skip_ws(raw, pos + 1)
			if pos < len(raw) && raw[pos] == '}' { return .Invalid_Client_Data }
		case '}':
			pos += 1
			if assertion_json_skip_ws(raw, pos) != len(raw) { return .Invalid_Client_Data }
			required := ASSERTION_SEEN_TYPE | ASSERTION_SEEN_CHALLENGE | ASSERTION_SEEN_ORIGIN
			if seen & required != required { return .Invalid_Client_Data }
			return .None
		case:
			return .Invalid_Client_Data
		}
	}
}

@(private, require_results)
registration_cbor_head :: proc(
	src: []u8,
	start: int,
) -> (major: u8, arg: u64, next: int, err: Assertion_Error) {
	if start < 0 || start >= len(src) {
		return 0, 0, start, .Invalid_Authenticator_Data
	}
	pos := start
	initial := src[pos]
	major = initial >> 5
	ai := initial & 0x1f
	pos += 1
	switch ai {
	case 0 ..= 23:
		return major, u64(ai), pos, .None
	case 24:
		if len(src) - pos < 1 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		v := u64(src[pos])
		pos += 1
		if v < 24 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		return major, v, pos, .None
	case 25:
		if len(src) - pos < 2 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		v := (u64(src[pos]) << 8) | u64(src[pos + 1])
		pos += 2
		if v < 0x100 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		return major, v, pos, .None
	case 26:
		if len(src) - pos < 4 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		v := (u64(src[pos]) << 24) |
			(u64(src[pos + 1]) << 16) |
			(u64(src[pos + 2]) << 8) |
			u64(src[pos + 3])
		pos += 4
		if v < 0x10000 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		return major, v, pos, .None
	case 27:
		if len(src) - pos < 8 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		v := (u64(src[pos]) << 56) |
			(u64(src[pos + 1]) << 48) |
			(u64(src[pos + 2]) << 40) |
			(u64(src[pos + 3]) << 32) |
			(u64(src[pos + 4]) << 24) |
			(u64(src[pos + 5]) << 16) |
			(u64(src[pos + 6]) << 8) |
			u64(src[pos + 7])
		pos += 8
		if v < 0x100000000 {
			return 0, 0, pos, .Invalid_Authenticator_Data
		}
		return major, v, pos, .None
	case:
		return 0, 0, pos, .Invalid_Authenticator_Data
	}
}

@(private, require_results)
registration_cose_read_label :: proc(
	src: []u8,
	pos: int,
) -> (bit: u8, next: int, err: Assertion_Error) {
	major, arg, next_pos, herr := registration_cbor_head(src, pos)
	if herr != .None {
		return 0, next_pos, herr
	}
	if major == 0 {
		switch arg {
		case 1:
			return REGISTRATION_COSE_SEEN_KTY, next_pos, .None
		case 3:
			return REGISTRATION_COSE_SEEN_ALG, next_pos, .None
		case:
			return 0, next_pos, .Invalid_Public_Key
		}
	}
	if major == 1 {
		switch arg {
		case 0:
			return REGISTRATION_COSE_SEEN_CRV, next_pos, .None
		case 1:
			return REGISTRATION_COSE_SEEN_X, next_pos, .None
		case 2:
			return REGISTRATION_COSE_SEEN_Y, next_pos, .None
		case:
			return 0, next_pos, .Invalid_Public_Key
		}
	}
	return 0, next_pos, .Invalid_Public_Key
}

@(private, require_results)
registration_cose_read_int :: proc(
	src: []u8,
	pos: int,
	major_want: u8,
	arg_want: u64,
) -> (next: int, err: Assertion_Error) {
	major, arg, next_pos, herr := registration_cbor_head(src, pos)
	if herr != .None {
		return next_pos, herr
	}
	if major != major_want || arg != arg_want {
		return next_pos, .Invalid_Public_Key
	}
	return next_pos, .None
}

@(private, require_results)
registration_cose_read_coord :: proc(
	src: []u8,
	pos: int,
	out: []u8,
) -> (next: int, err: Assertion_Error) {
	major, arg, next_pos, herr := registration_cbor_head(src, pos)
	if herr != .None {
		return next_pos, herr
	}
	if major != 2 || arg != u64(len(out)) {
		return next_pos, .Invalid_Public_Key
	}
	if len(src) - next_pos < len(out) {
		return next_pos, .Invalid_Authenticator_Data
	}
	copy(out, src[next_pos:next_pos + len(out)])
	return next_pos + len(out), .None
}

@(private, require_results)
registration_parse_cose_key :: proc(cose: []u8) -> (public_key: [65]u8, err: Assertion_Error) {
	if len(cose) == 0 || cose[0] != 0xa5 {
		return [65]u8{}, .Invalid_Authenticator_Data
	}
	pos := 1
	seen: u8 = 0
	x: [32]u8
	y: [32]u8
	for _ in 0 ..< 5 {
		bit, next, lerr := registration_cose_read_label(cose, pos)
		if lerr != .None {
			return [65]u8{}, lerr
		}
		pos = next
		if seen & bit != 0 {
			return [65]u8{}, .Invalid_Public_Key
		}
		seen |= bit
		verr: Assertion_Error
		switch bit {
		case REGISTRATION_COSE_SEEN_KTY:
			next, verr = registration_cose_read_int(cose, pos, 0, 2)
		case REGISTRATION_COSE_SEEN_ALG:
			next, verr = registration_cose_read_int(cose, pos, 1, 6)
		case REGISTRATION_COSE_SEEN_CRV:
			next, verr = registration_cose_read_int(cose, pos, 0, 1)
		case REGISTRATION_COSE_SEEN_X:
			next, verr = registration_cose_read_coord(cose, pos, x[:])
		case REGISTRATION_COSE_SEEN_Y:
			next, verr = registration_cose_read_coord(cose, pos, y[:])
		case:
			return [65]u8{}, .Invalid_Public_Key
		}
		if verr != .None {
			return [65]u8{}, verr
		}
		pos = next
	}
	if pos != len(cose) {
		return [65]u8{}, .Invalid_Authenticator_Data
	}
	if seen != REGISTRATION_COSE_ALL_SEEN {
		return [65]u8{}, .Invalid_Public_Key
	}
	public_key[0] = 0x04
	copy(public_key[1:33], x[:])
	copy(public_key[33:65], y[:])
	tmp: ecdsa.Public_Key
	if !ecdsa.public_key_set_bytes(&tmp, .SECP256R1, public_key[:]) {
		return [65]u8{}, .Invalid_Public_Key
	}
	return public_key, .None
}

@(private, require_results)
registration_parse_auth_data :: proc(
	options: Registration_Options,
	auth_data: []u8,
) -> (result: Registration_Result, err: Assertion_Error) {
	if len(auth_data) < ASSERTION_AUTH_DATA_BYTES {
		return {}, .Invalid_Authenticator_Data
	}
	flags := auth_data[32]
	if flags & ASSERTION_FLAG_ED != 0 {
		return {}, .Unsupported_Extension
	}
	if flags & ASSERTION_FLAG_AT == 0 {
		return {}, .Invalid_Flags
	}
	if flags & (u8(0xff) ~ REGISTRATION_ALLOWED_FLAGS) != 0 {
		return {}, .Invalid_Flags
	}
	if flags & ASSERTION_FLAG_BS != 0 && flags & ASSERTION_FLAG_BE == 0 {
		return {}, .Invalid_Flags
	}
	rp_hash := options.rp_id_hash
	if !assertion_bytes_equal(auth_data[:32], rp_hash[:]) {
		return {}, .Rp_Id_Mismatch
	}
	if flags & ASSERTION_FLAG_UP == 0 {
		return {}, .User_Presence_Required
	}
	if options.user_verification == .Required && flags & ASSERTION_FLAG_UV == 0 {
		return {}, .User_Verification_Required
	}
	sign_count := (u32(auth_data[33]) << 24) |
		(u32(auth_data[34]) << 16) |
		(u32(auth_data[35]) << 8) |
		u32(auth_data[36])
	if len(auth_data) < ASSERTION_AUTH_DATA_BYTES + REGISTRATION_ATTESTED_HEADER_BYTES {
		return {}, .Invalid_Authenticator_Data
	}
	copy(result.aaguid[:], auth_data[ASSERTION_AUTH_DATA_BYTES:ASSERTION_AUTH_DATA_BYTES + 16])
	len_off := ASSERTION_AUTH_DATA_BYTES + 16
	cred_len := (int(auth_data[len_off]) << 8) | int(auth_data[len_off + 1])
	if cred_len < ASSERTION_CREDENTIAL_MIN_BYTES || cred_len > REGISTRATION_CREDENTIAL_ID_MAX_BYTES {
		return {}, .Invalid_Authenticator_Data
	}
	cred_off := len_off + 2
	if len(auth_data) - cred_off < cred_len {
		return {}, .Invalid_Authenticator_Data
	}
	credential_id := auth_data[cred_off:cred_off + cred_len]
	cose := auth_data[cred_off + cred_len:]
	public_key, key_err := registration_parse_cose_key(cose)
	if key_err != .None {
		return {}, key_err
	}
	result.credential_id = credential_id
	result.public_key = public_key
	result.flags = flags
	result.sign_count = sign_count
	result.user_present = flags & ASSERTION_FLAG_UP != 0
	result.user_verified = flags & ASSERTION_FLAG_UV != 0
	result.backup_eligible = flags & ASSERTION_FLAG_BE != 0
	result.backup_state = flags & ASSERTION_FLAG_BS != 0
	return result, .None
}

// verify_registration_none verifies one "none"-attested WebAuthn registration.
// It is stateless and performs no signing, storage or allocation.
@(require_results)
verify_registration_none :: proc(
	options: Registration_Options,
	response: Registration_Response,
) -> (Registration_Result, Assertion_Error) {
	if len(options.origin) == 0 ||
		len(options.challenge) < ASSERTION_CHALLENGE_MIN_BYTES ||
		len(options.challenge) > ASSERTION_CHALLENGE_MAX_BYTES ||
		(options.user_verification != .Required && options.user_verification != .Optional) {
		return {}, .Invalid_Params
	}
	if cderr := registration_verify_client_data(response.client_data_json, options); cderr != .None {
		return {}, cderr
	}
	return registration_parse_auth_data(options, response.authenticator_data)
}

// verify_registration is the package-default "none" registration verifier.
@(require_results)
verify_registration :: proc(
	options: Registration_Options,
	response: Registration_Response,
) -> (Registration_Result, Assertion_Error) {
	return verify_registration_none(options, response)
}

// parse_p256_spki decodes one canonical DER SubjectPublicKeyInfo P-256 key.
// It performs no allocation and returns a zero key on any failure.
@(require_results)
parse_p256_spki :: proc(der: []u8) -> (public_key: [65]u8, ok: bool) {
	if len(der) != REGISTRATION_SPKI_P256_BYTES {
		return [65]u8{}, false
	}
	prefix := REGISTRATION_SPKI_P256_PREFIX
	for i in 0 ..< len(prefix) {
		if der[i] != prefix[i] {
			return [65]u8{}, false
		}
	}
	if der[26] != 0x04 {
		return [65]u8{}, false
	}
	candidate: [65]u8
	copy(candidate[:], der[26:REGISTRATION_SPKI_P256_BYTES])
	key: ecdsa.Public_Key
	if !ecdsa.public_key_set_bytes(&key, .SECP256R1, candidate[:]) {
		return [65]u8{}, false
	}
	return candidate, true
}
