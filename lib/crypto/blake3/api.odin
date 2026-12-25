package blake3

// finalize_digest returns the 32-byte digest; ctx is not consumed.
@(require_results)
finalize_digest :: proc "contextless" (ctx: ^Context) -> Digest {
	out: Digest
	finalize(ctx, out[:])
	return out
}

// hash returns the 32-byte digest of data in one call.
@(require_results)
hash :: proc "contextless" (data: []u8) -> Digest {
	out: Digest
	hash_xof(data, out[:])
	return out
}

// hash_xof writes len(dst) bytes of extended output starting at seek.
hash_xof :: proc "contextless" (data: []u8, dst: []u8, seek: u64 = 0) {
	hash_root_xof(data, IV, 0, dst, seek)
}

// keyed_hash returns the keyed 32-byte digest of data with key.
@(require_results)
keyed_hash :: proc "contextless" (key: Key, data: []u8) -> Digest {
	out: Digest
	keyed_hash_xof(key, data, out[:])
	return out
}

// keyed_hash_xof writes keyed extended output starting at seek.
keyed_hash_xof :: proc "contextless" (key: Key, data: []u8, dst: []u8, seek: u64 = 0) {
	key_copy := key
	kw := load_key_words(key_copy[:])
	hash_root_xof(data, kw, KEYED_HASH, dst, seek)
}

// derive_key derives a 32-byte key from context and material.
@(require_results)
derive_key :: proc "contextless" (context_string: string, material: []u8) -> Digest {
	out: Digest
	derive_key_xof(context_string, material, out[:])
	return out
}

// derive_context_key hashes context_string with DERIVE_KEY_CONTEXT.
@(private, require_results)
derive_context_key :: proc "contextless" (context_string: string) -> [32]u8 {
	context_key: [32]u8
	hash_root_xof(transmute([]u8)context_string, IV, DERIVE_KEY_CONTEXT, context_key[:], 0)
	return context_key
}

// derive_key_xof writes derived extended output starting at seek.
derive_key_xof :: proc "contextless" (context_string: string, material: []u8, dst: []u8, seek: u64 = 0) {
	context_key := derive_context_key(context_string)
	kw := load_key_words(context_key[:])
	hash_root_xof(material, kw, DERIVE_KEY_MATERIAL, dst, seek)
}
