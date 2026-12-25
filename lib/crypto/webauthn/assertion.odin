package webauthn

import "core:crypto"
import "core:crypto/ecdsa"
import "core:crypto/hash"

// Opt-in, defensive WebAuthn ES256 (P-256/SHA-256) assertion verification.
// It authenticates a passkey assertion against caller-pinned trust data; it
// performs no signing, key storage, private-key handling or EVM authority
// mapping. An assertion result is WebAuthn authentication evidence, never an
// Ethereum secp256k1 signature or signing key.

Assertion_Error :: enum u8 {
	None,
	Invalid_Params,
	Invalid_Public_Key,
	Invalid_Authenticator_Data,
	Invalid_Flags,
	Unsupported_Extension,
	Rp_Id_Mismatch,
	User_Presence_Required,
	User_Verification_Required,
	Counter_Rollback,
	Invalid_Client_Data,
	Duplicate_Field,
	Unsupported_Field,
	Field_Too_Long,
	Client_Type_Mismatch,
	Challenge_Mismatch,
	Origin_Mismatch,
	Cross_Origin,
	Credential_Mismatch,
	Invalid_Signature,
}

// Counter_Policy makes WebAuthn signature-counter handling explicit.
Counter_Policy :: enum u8 {
	// Reject a decrease, repeat, or reset from a nonzero prior count to zero;
	// a 0/0 pair is accepted when the authenticator has no counter support.
	Reject_Rollback,
	// Require current > previous unconditionally, including 0/0 rejection.
	Require_Increase,
}

// User_Verification controls the user-verification flag policy. Required is
// the zero value; callers must explicitly opt out to accept UV=0.
User_Verification :: enum u8 {
	Required,
	Optional,
}

// Assertion_Options contains caller-pinned trust data and local policy.
// public_key is borrowed and must be a pinned SECP256R1 core ECDSA key.
Assertion_Options :: struct {
	public_key:                ^ecdsa.Public_Key,
	rp_id_hash:                [32]u8,
	origin:                    string,
	challenge:                 []u8,
	credential_id:             []u8,
	previous_sign_count:       u32,
	counter_policy:            Counter_Policy,
	user_verification: User_Verification,
}

// Assertion_Response is one borrowed WebAuthn assertion payload.
Assertion_Response :: struct {
	credential_id:      []u8,
	authenticator_data: []u8,
	client_data_json:   []u8,
	signature:          []u8,
}

// Assertion_Result reports verified flags and sign count from authenticatorData.
Assertion_Result :: struct {
	flags:            u8,
	sign_count:       u32,
	user_present:     bool,
	user_verified:    bool,
	backup_eligible:  bool,
	backup_state:     bool,
}

@(private)
ASSERTION_AUTH_DATA_BYTES :: 37

@(private)
ASSERTION_SIGNED_BYTES :: 69

@(private)
ASSERTION_CHALLENGE_MIN_BYTES :: 16

@(private)
ASSERTION_CHALLENGE_MAX_BYTES :: 256

@(private)
ASSERTION_CREDENTIAL_MIN_BYTES :: 1

@(private)
ASSERTION_CREDENTIAL_MAX_BYTES :: 1023

@(private)
ASSERTION_ES256_SIGNATURE_MIN_BYTES :: 8

@(private)
ASSERTION_ES256_SIGNATURE_MAX_BYTES :: 72

@(private)
ASSERTION_FLAG_UP :: u8(0x01)

@(private)
ASSERTION_FLAG_UV :: u8(0x04)

@(private)
ASSERTION_FLAG_BE :: u8(0x08)

@(private)
ASSERTION_FLAG_BS :: u8(0x10)

@(private)
ASSERTION_FLAG_AT :: u8(0x40)

@(private)
ASSERTION_FLAG_ED :: u8(0x80)

@(private)
ASSERTION_ALLOWED_FLAGS :: u8(0x1d) // UP | UV | BE | BS

// rp_id_hash returns SHA-256(rpId) for RP ID hash pinning.
rp_id_hash :: proc(rp_id: string) -> [32]u8 {
	out: [32]u8
	_ = hash.hash_bytes_to_buffer(.SHA256, transmute([]u8)rp_id, out[:])
	return out
}

@(private, require_results)
assertion_bytes_equal :: proc(a, b: []u8) -> bool {
	return crypto.compare_constant_time(a, b) == 1
}

// verify_assertion_es256 verifies one pinned-policy WebAuthn ES256 assertion.
// It is stateless and performs no signing or storage; callers persist counters.
@(require_results)
verify_assertion_es256 :: proc(
	options: Assertion_Options,
	response: Assertion_Response,
) -> (Assertion_Result, Assertion_Error) {
	if options.public_key == nil || ecdsa.curve(options.public_key) != .SECP256R1 {
		return {}, .Invalid_Public_Key
	}
	if len(options.origin) == 0 ||
		len(options.challenge) < ASSERTION_CHALLENGE_MIN_BYTES ||
		len(options.challenge) > ASSERTION_CHALLENGE_MAX_BYTES ||
		len(options.credential_id) < ASSERTION_CREDENTIAL_MIN_BYTES ||
		len(options.credential_id) > ASSERTION_CREDENTIAL_MAX_BYTES ||
		(options.user_verification != .Required && options.user_verification != .Optional) ||
		(options.counter_policy != .Reject_Rollback && options.counter_policy != .Require_Increase) {
		return {}, .Invalid_Params
	}
	if !assertion_bytes_equal(response.credential_id, options.credential_id) {
		return {}, .Credential_Mismatch
	}
	if cderr := assertion_verify_client_data(response.client_data_json, options); cderr != .None {
		return {}, cderr
	}

	auth_data := response.authenticator_data
	if len(auth_data) < ASSERTION_AUTH_DATA_BYTES {
		return {}, .Invalid_Authenticator_Data
	}
	flags := auth_data[32]
	if flags & ASSERTION_FLAG_ED != 0 {
		return {}, .Unsupported_Extension
	}
	if flags & ASSERTION_FLAG_AT != 0 {
		return {}, .Invalid_Flags
	}
	if flags & (u8(0xff) ~ ASSERTION_ALLOWED_FLAGS) != 0 {
		return {}, .Invalid_Flags
	}
	if flags & ASSERTION_FLAG_BS != 0 && flags & ASSERTION_FLAG_BE == 0 {
		return {}, .Invalid_Flags
	}
	if len(auth_data) != ASSERTION_AUTH_DATA_BYTES {
		return {}, .Invalid_Authenticator_Data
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
	switch options.counter_policy {
	case .Reject_Rollback:
		if options.previous_sign_count != 0 &&
			(sign_count == 0 || sign_count <= options.previous_sign_count) {
			return {}, .Counter_Rollback
		}
	case .Require_Increase:
		if sign_count <= options.previous_sign_count {
			return {}, .Counter_Rollback
		}
	}

	signed: [ASSERTION_SIGNED_BYTES]u8
	copy(signed[:ASSERTION_AUTH_DATA_BYTES], auth_data)
	_ = hash.hash_bytes_to_buffer(
		.SHA256,
		response.client_data_json,
		signed[ASSERTION_AUTH_DATA_BYTES:],
	)
	if len(response.signature) < ASSERTION_ES256_SIGNATURE_MIN_BYTES ||
		len(response.signature) > ASSERTION_ES256_SIGNATURE_MAX_BYTES ||
		!ecdsa.verify_asn1(options.public_key, .SHA256, signed[:], response.signature) {
		return {}, .Invalid_Signature
	}
	return Assertion_Result{
		flags           = flags,
		sign_count      = sign_count,
		user_present    = flags & ASSERTION_FLAG_UP != 0,
		user_verified   = flags & ASSERTION_FLAG_UV != 0,
		backup_eligible = flags & ASSERTION_FLAG_BE != 0,
		backup_state    = flags & ASSERTION_FLAG_BS != 0,
	}, .None
}

// verify_assertion is the package-default ES256 assertion verifier.
@(require_results)
verify_assertion :: proc(
	options: Assertion_Options,
	response: Assertion_Response,
) -> (Assertion_Result, Assertion_Error) {
	return verify_assertion_es256(options, response)
}
