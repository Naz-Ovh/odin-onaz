package main

// Random comparison loop: every public operation sees valid random inputs.

@(private)
make_high_s_sig :: proc(sig: Signature) -> Signature {
	out := sig
	local := sig
	neg := bytes_sub(CURVE_N, slice_32(local[32:64]))
	copy(out[32:], neg[:])
	return out
}

@(private)
make_high_s_rec :: proc(sig: Recoverable_Signature) -> Recoverable_Signature {
	out := sig
	out.s = bytes_sub(CURVE_N, sig.s)
	return out
}

run_random :: proc(d: ^Diff_State, count: int, seed: u64) -> bool {
	rng := rand_new(seed)
	for i in 0 ..< count {
		key := rand_scalar(&rng)
		key_b := rand_scalar(&rng)
		hash := rand_hash(&rng)
		tweak := rand_scalar(&rng)

		if !check_secret_key_verify(d, key, true, true) {
			return false
		}
		pub_comp, cok := check_create_compressed(d, key, .None, true)
		if !cok {
			return false
		}
		pub_uncomp, uok := check_create_uncompressed(d, key, .None, true)
		if !uok {
			return false
		}
		if _, xok := check_create_xy(d, key, .None, true); !xok {
			return false
		}
		if _, ok := check_compress(d, pub_uncomp[:], .None, true); !ok {
			return false
		}
		if _, ok := check_decompress(d, pub_comp[:], .None, true); !ok {
			return false
		}
		if _, ok := check_compress(d, pub_comp[:], .None, true); !ok {
			return false
		}
		if _, ok := check_decompress(d, pub_uncomp[:], .None, true); !ok {
			return false
		}
		if !check_public_key_verify(d, pub_comp[:], true, true) {
			return false
		}
		if !check_public_key_verify(d, pub_uncomp[:], true, true) {
			return false
		}
		if _, ok := check_seckey_tweak(d, key, tweak, .None, true); !ok {
			return false
		}
		if _, ok := check_pubkey_tweak(d, pub_comp, tweak, .None, true); !ok {
			return false
		}
		sig, sok := check_sign(d, hash, key, .None, true)
		if !sok {
			return false
		}
		rec, rok := check_sign_recoverable(d, hash, key, .None, true)
		if !rok {
			return false
		}
		verify_pub := pub_comp[:] if i % 2 == 0 else pub_uncomp[:]
		if !check_verify(d, hash, sig, verify_pub, true, true) {
			return false
		}
		flipped := sig
		flip_bit(flipped[:], int(rand_next(&rng) % 512))
		if !check_verify(d, hash, flipped, pub_comp[:], false, true) {
			return false
		}
		high_sig := make_high_s_sig(sig)
		if !check_verify(d, hash, high_sig, pub_comp[:], false, true) {
			return false
		}
		if _, ok := check_recover_compressed(d, hash, rec, .None, true); !ok {
			return false
		}
		if _, ok := check_recover_uncompressed(d, hash, rec, .None, true); !ok {
			return false
		}
		if _, ok := check_recover_xy(d, hash, rec, .None, true); !ok {
			return false
		}
		rec_high := make_high_s_rec(rec)
		if _, ok := check_recover_compressed_high(d, hash, rec_high, .None, true); !ok {
			return false
		}
		if _, ok := check_recover_uncompressed_high(d, hash, rec_high, .None, true); !ok {
			return false
		}
		if _, ok := check_recover_xy_high(d, hash, rec_high, .None, true); !ok {
			return false
		}
		ecdh_pub := pub_comp[:] if i % 2 == 0 else pub_uncomp[:]
		if _, ok := check_ecdh(d, ecdh_pub, key_b, .None, true); !ok {
			return false
		}
	}
	return true
}
