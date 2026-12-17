package onaz_tls

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/hash"
import "core:crypto/hkdf"
import "core:crypto/hmac"

HKDF_PREFIX :: "tls13 "

// suite_params maps a cipher suite to its hash and AEAD algorithms.
suite_params :: proc(suite: Cipher_Suite) -> (hash_algo: hash.Algorithm, aead_algo: aead.Algorithm, ok: bool) {
	switch suite {
	case .TLS_AES_128_GCM_SHA256:
		return .SHA256, .AES_GCM_128, true
	case .TLS_AES_256_GCM_SHA384:
		return .SHA384, .AES_GCM_256, true
	case .TLS_CHACHA20_POLY1305_SHA256:
		return .SHA256, .CHACHA20POLY1305, true
	}
	return .Invalid, .Invalid, false
}

// hkdf_expand_label implements RFC 8446 HKDF-Expand-Label into dst.
hkdf_expand_label :: proc(
	hash_algo: hash.Algorithm,
	secret:    []u8,
	label:     string,
	ctx_data:  []u8,
	dst:       []u8,
) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(secret) != hash_len {
		return .Invalid_Argument
	}
	if len(label) + len(HKDF_PREFIX) > 255 || len(ctx_data) > 255 || len(dst) > 0xffff {
		return .Invalid_Argument
	}
	if len(dst) > 255 * hash_len {
		return .Invalid_Argument
	}
	info: [2 + 1 + len(HKDF_PREFIX) + 255 + 1 + 255]u8 = ---
	defer crypto.zero_explicit(&info, size_of(info))
	n := 0
	info[0] = u8(len(dst) >> 8)
	info[1] = u8(len(dst))
	n = 2
	full_label_len := len(HKDF_PREFIX) + len(label)
	info[n] = u8(full_label_len)
	n += 1
	copy(info[n:], transmute([]u8)string(HKDF_PREFIX))
	n += len(HKDF_PREFIX)
	copy(info[n:], transmute([]u8)label)
	n += len(label)
	info[n] = u8(len(ctx_data))
	n += 1
	copy(info[n:], ctx_data)
	n += len(ctx_data)
	hkdf.expand(hash_algo, secret, info[:n], dst)
	return .None
}

// key_schedule_empty_hash writes Hash("") for hash_algo into dst.
key_schedule_empty_hash :: proc(hash_algo: hash.Algorithm, dst: []u8) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(dst) < hash_len {
		return .Output_Too_Small
	}
	hash.hash_bytes_to_buffer(hash_algo, nil, dst[:hash_len])
	return .None
}

// derive_secret implements Derive-Secret(Secret, Label, Messages).
derive_secret :: proc(
	hash_algo:       hash.Algorithm,
	secret:          []u8,
	label:           string,
	transcript_hash: []u8,
	dst:             []u8,
) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(secret) != hash_len || len(transcript_hash) != hash_len || len(dst) != hash_len {
		return .Invalid_Argument
	}
	return hkdf_expand_label(hash_algo, secret, label, transcript_hash, dst)
}

// key_schedule_extract_early computes the zero-PSK Early Secret (RFC 8446 7.1).
key_schedule_extract_early :: proc(hash_algo: hash.Algorithm, dst: []u8) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(dst) < hash_len {
		return .Output_Too_Small
	}
	zeros: [MAX_HASH_LEN]u8 = {}
	hkdf.extract(hash_algo, zeros[:hash_len], zeros[:hash_len], dst[:hash_len])
	return .None
}

// key_schedule_advance applies Derive-Secret("derived") then HKDF-Extract(ikm).
key_schedule_advance :: proc(
	hash_algo: hash.Algorithm,
	secret:    []u8,
	ikm:       []u8,
	dst:       []u8,
) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(secret) != hash_len || len(dst) < hash_len {
		return .Invalid_Argument
	}
	empty: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&empty, size_of(empty))
	derived: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&derived, size_of(derived))
	if err := key_schedule_empty_hash(hash_algo, empty[:hash_len]); err != .None {
		return err
	}
	if err := derive_secret(hash_algo, secret, "derived", empty[:hash_len], derived[:hash_len]); err != .None {
		return err
	}
	hkdf.extract(hash_algo, derived[:hash_len], ikm, dst[:hash_len])
	return .None
}

// key_schedule_traffic_secret derives a traffic secret with the given label.
key_schedule_traffic_secret :: proc(
	hash_algo:       hash.Algorithm,
	secret:          []u8,
	label:           string,
	transcript_hash: []u8,
	dst:             []u8,
) -> Error {
	return derive_secret(hash_algo, secret, label, transcript_hash, dst)
}

// key_schedule_derive_keys expands key and iv from a traffic secret.
key_schedule_derive_keys :: proc(
	hash_algo: hash.Algorithm,
	aead_algo: aead.Algorithm,
	secret:    []u8,
	key:       []u8,
	iv:        []u8,
) -> Error {
	if aead_algo == .Invalid || len(key) != aead.KEY_SIZES[aead_algo] || len(iv) != AEAD_IV_LEN {
		return .Invalid_Argument
	}
	if err := hkdf_expand_label(hash_algo, secret, "key", nil, key); err != .None {
		return err
	}
	return hkdf_expand_label(hash_algo, secret, "iv", nil, iv)
}

// key_schedule_finished_mac computes Finished verify_data from a transcript hash.
key_schedule_finished_mac :: proc(
	hash_algo:       hash.Algorithm,
	base_secret:     []u8,
	transcript_hash: []u8,
	out:             []u8,
) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(base_secret) != hash_len || len(transcript_hash) != hash_len || len(out) != hash_len {
		return .Invalid_Argument
	}
	finished_key: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&finished_key, size_of(finished_key))
	if err := hkdf_expand_label(hash_algo, base_secret, "finished", nil, finished_key[:hash_len]); err != .None {
		return err
	}
	hmac.sum(hash_algo, out, transcript_hash, finished_key[:hash_len])
	return .None
}

// key_schedule_update_secret advances a traffic secret for KeyUpdate in place.
key_schedule_update_secret :: proc(hash_algo: hash.Algorithm, secret: []u8) -> Error {
	if hash_algo == .Invalid {
		return .Invalid_Argument
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	if len(secret) != hash_len {
		return .Invalid_Argument
	}
	next: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&next, size_of(next))
	if err := hkdf_expand_label(hash_algo, secret, "traffic upd", nil, next[:hash_len]); err != .None {
		return err
	}
	copy(secret, next[:hash_len])
	return .None
}

// key_schedule_exporter derives RFC 9266 tls-exporter channel binding data.
key_schedule_exporter :: proc(c: ^Client, dst: []u8) -> Error {
	if c.hash_algo == .Invalid {
		return .Invalid_State
	}
	hash_len := hash.DIGEST_SIZES[c.hash_algo]
	if len(dst) == 0 || len(dst) > 255 * hash_len {
		return .Invalid_Argument
	}
	empty: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&empty, size_of(empty))
	if err := key_schedule_empty_hash(c.hash_algo, empty[:hash_len]); err != .None {
		return err
	}
	derived: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&derived, size_of(derived))
	if err := derive_secret(
		c.hash_algo,
		c.exporter_master[:hash_len],
		"EXPORTER-Channel-Binding",
		empty[:hash_len],
		derived[:hash_len],
	); err != .None {
		return err
	}
	return hkdf_expand_label(c.hash_algo, derived[:hash_len], "exporter", empty[:hash_len], dst)
}
