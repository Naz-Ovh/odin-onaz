// Field inversion modulo p = 2^256 - 2^32 - 977 through modinv64.
// Port of the signed62 conversion and inversion helpers in field_5x52_impl.h.
package nsecp256k1

// Modulus p in signed62 form: 256 * 2^248 - (2^32 + 977).
FE_MODINFO :: Modinv64_Modinfo{
	modulus = Modinv64_Signed62{v = {-0x1000003D1, 0, 0, 0, 256}},
	modulus_inv62 = 0x27C7F6E22DDACACF,
}

// Bounds: r.v has 5 limbs and a.n has 5 limbs; all indices are constants 0..4.
fe_from_signed62 :: proc "contextless" (r: ^Fe, a: ^Modinv64_Signed62) #no_bounds_check {
	// Output of modinv64 is normalized to [0, p), with a4 < 2^8.
	a0 := u64(a.v[0])
	a1 := u64(a.v[1])
	a2 := u64(a.v[2])
	a3 := u64(a.v[3])
	a4 := u64(a.v[4])
	r.n[0] = a0 & FE_M52
	r.n[1] = ((a0 >> 52) | (a1 << 10)) & FE_M52
	r.n[2] = ((a1 >> 42) | (a2 << 20)) & FE_M52
	r.n[3] = ((a2 >> 32) | (a3 << 30)) & FE_M52
	r.n[4] = (a3 >> 22) | (a4 << 40)
}

// Bounds: r.v has 5 limbs and a.n has 5 limbs; all indices are constants 0..4.
fe_to_signed62 :: proc "contextless" (r: ^Modinv64_Signed62, a: ^Fe) #no_bounds_check {
	a0 := a.n[0]
	a1 := a.n[1]
	a2 := a.n[2]
	a3 := a.n[3]
	a4 := a.n[4]
	r.v[0] = i64((a0 | (a1 << 52)) & SC_M62)
	r.v[1] = i64(((a1 >> 10) | (a2 << 42)) & SC_M62)
	r.v[2] = i64(((a2 >> 20) | (a3 << 32)) & SC_M62)
	r.v[3] = i64(((a3 >> 30) | (a4 << 22)) & SC_M62)
	r.v[4] = i64(a4 >> 40)
}

// Invert a nonzero field element; zero maps to zero. Constant time.
fe_inv :: proc "contextless" (r: ^Fe, x: ^Fe) {
	tmp := x^
	s: Modinv64_Signed62 = ---
	mi := FE_MODINFO
	fe_normalize(&tmp)
	fe_to_signed62(&s, &tmp)
	modinv64(&s, &mi)
	fe_from_signed62(r, &s)
	fe_clear(&tmp)
}

// Invert a nonzero field element in variable time; zero maps to zero.
fe_inv_var :: proc "contextless" (r: ^Fe, x: ^Fe) {
	tmp := x^
	s: Modinv64_Signed62 = ---
	mi := FE_MODINFO
	fe_normalize_var(&tmp)
	fe_to_signed62(&s, &tmp)
	modinv64_var(&s, &mi)
	fe_from_signed62(r, &s)
	fe_clear(&tmp)
}
