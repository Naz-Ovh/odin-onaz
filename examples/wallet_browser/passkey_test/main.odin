#+build js
package main

import "core:crypto/ecdsa"
import webauthn "onaz:crypto/webauthn"

@(private, require_results)
passkey_test_slice :: proc(ptr: rawptr, len: i32) -> ([]u8, bool) {
	if len < 0 {
		return nil, false
	}
	if len == 0 {
		return nil, true
	}
	if ptr == nil {
		return nil, false
	}
	return ([^]u8)(ptr)[:int(len)], true
}

@(private)
passkey_test_write_result :: proc(ptr: rawptr, res: webauthn.Assertion_Result) {
	if ptr == nil {
		return
	}
	out := ([^]u8)(ptr)[:8]
	out[0] = res.flags
	out[1] = 1 if res.user_present else 0
	out[2] = 1 if res.user_verified else 0
	out[3] = 0
	out[4] = u8(res.sign_count & 0xff)
	out[5] = u8((res.sign_count >> 8) & 0xff)
	out[6] = u8((res.sign_count >> 16) & 0xff)
	out[7] = u8((res.sign_count >> 24) & 0xff)
}

@(export, link_name="passkey_test_alloc")
passkey_test_alloc :: proc(size: i32) -> rawptr {
	if size <= 0 {
		return nil
	}
	data, err := make([]u8, int(size), context.allocator)
	if err != nil {
		return nil
	}
	return raw_data(data)
}

@(export, link_name="passkey_test_free")
passkey_test_free :: proc(ptr: rawptr, size: i32) {
	if ptr == nil || size <= 0 {
		return
	}
	data := ([^]u8)(ptr)[:int(size)]
	delete(data, context.allocator)
}

@(export, link_name="passkey_test_verify")
passkey_test_verify :: proc(
	pub_ptr: rawptr, pub_len: i32,
	rp_hash_ptr: rawptr, rp_hash_len: i32,
	origin_ptr: rawptr, origin_len: i32,
	challenge_ptr: rawptr, challenge_len: i32,
	expected_cred_ptr: rawptr, expected_cred_len: i32,
	assertion_cred_ptr: rawptr, assertion_cred_len: i32,
	prev_count: u32,
	uv_required: i32,
	counter_strict: i32,
	auth_ptr: rawptr, auth_len: i32,
	client_ptr: rawptr, client_len: i32,
	sig_ptr: rawptr, sig_len: i32,
	out_ptr: rawptr,
) -> i32 {
	pub, pub_ok := passkey_test_slice(pub_ptr, pub_len)
	rp_hash_bytes, rp_ok := passkey_test_slice(rp_hash_ptr, rp_hash_len)
	origin_bytes, origin_ok := passkey_test_slice(origin_ptr, origin_len)
	challenge, challenge_ok := passkey_test_slice(challenge_ptr, challenge_len)
	expected_cred, expected_cred_ok := passkey_test_slice(expected_cred_ptr, expected_cred_len)
	assertion_cred, assertion_cred_ok := passkey_test_slice(assertion_cred_ptr, assertion_cred_len)
	auth, auth_ok := passkey_test_slice(auth_ptr, auth_len)
	client, client_ok := passkey_test_slice(client_ptr, client_len)
	sig, sig_ok := passkey_test_slice(sig_ptr, sig_len)
	if !pub_ok || !rp_ok || !origin_ok || !challenge_ok || !expected_cred_ok ||
		!assertion_cred_ok || !auth_ok || !client_ok || !sig_ok ||
		len(rp_hash_bytes) != 32 {
		return i32(webauthn.Assertion_Error.Invalid_Params)
	}
	public_key: ecdsa.Public_Key
	if !ecdsa.public_key_set_bytes(&public_key, .SECP256R1, pub) {
		return i32(webauthn.Assertion_Error.Invalid_Public_Key)
	}
	rp_hash: [32]u8
	copy(rp_hash[:], rp_hash_bytes)
	uv := webauthn.User_Verification.Required if uv_required != 0 else webauthn.User_Verification.Optional
	counter := webauthn.Counter_Policy.Reject_Rollback
	if counter_strict != 0 {
		counter = webauthn.Counter_Policy.Require_Increase
	}
	options := webauthn.Assertion_Options{
		public_key          = &public_key,
		rp_id_hash          = rp_hash,
		origin              = string(origin_bytes),
		challenge           = challenge,
		credential_id       = expected_cred,
		previous_sign_count = prev_count,
		counter_policy      = counter,
		user_verification   = uv,
	}
	response := webauthn.Assertion_Response{
		credential_id      = assertion_cred,
		authenticator_data = auth,
		client_data_json   = client,
		signature          = sig,
	}
	result, err := webauthn.verify_assertion(options, response)
	if err != .None {
		return i32(err)
	}
	passkey_test_write_result(out_ptr, result)
	return i32(webauthn.Assertion_Error.None)
}

@(export, link_name="passkey_test_challenge_mismatch_code")
passkey_test_challenge_mismatch_code :: proc() -> i32 {
	return i32(webauthn.Assertion_Error.Challenge_Mismatch)
}

@(export, link_name="passkey_test_invalid_signature_code")
passkey_test_invalid_signature_code :: proc() -> i32 {
	return i32(webauthn.Assertion_Error.Invalid_Signature)
}

@(export, link_name="passkey_test_credential_mismatch_code")
passkey_test_credential_mismatch_code :: proc() -> i32 {
	return i32(webauthn.Assertion_Error.Credential_Mismatch)
}

main :: proc() {}
