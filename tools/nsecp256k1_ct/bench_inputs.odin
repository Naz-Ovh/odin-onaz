package main

import "onaz:crypto/nsecp256k1"

g_bench_sink: u64

fixed_secret_bytes :: proc() -> [32]u8 {
	buf: [32]u8
	for i in 0 ..< 32 {
		buf[i] = u8((i * 7 + 3) & 0xFF)
	}
	return buf
}

random_sc :: proc(rng: ^Rng) -> nsecp256k1.Sc {
	buf: [32]u8
	fill_random_bytes(rng, buf[:])
	value: nsecp256k1.Sc
	_ = nsecp256k1.sc_set_b32(&value, &buf)
	return value
}

fixed_sc :: proc() -> nsecp256k1.Sc {
	buf := fixed_secret_bytes()
	value: nsecp256k1.Sc
	_ = nsecp256k1.sc_set_b32(&value, &buf)
	return value
}

random_fe :: proc(rng: ^Rng) -> nsecp256k1.Fe {
	buf: [32]u8
	fill_random_bytes(rng, buf[:])
	value: nsecp256k1.Fe
	nsecp256k1.fe_set_b32_mod(&value, &buf)
	return value
}

fixed_fe :: proc() -> nsecp256k1.Fe {
	buf := fixed_secret_bytes()
	value: nsecp256k1.Fe
	nsecp256k1.fe_set_b32_mod(&value, &buf)
	return value
}
