// 5x52 field multiplication and squaring on 64-bit limbs.
// Port of secp256k1 field_5x52_int128_impl.h (64-bit, int128).
package nsecp256k1

// Bounds: r, a and b are [5]u64 arrays; all indices are constants 0..4.
fe_mul_inner :: #force_inline proc "contextless" (r: ^[5]u64, a: ^[5]u64, b: ^[5]u64) #no_bounds_check {
	a0 := a[0]
	a1 := a[1]
	a2 := a[2]
	a3 := a[3]
	a4 := a[4]
	b0 := b[0]
	b1 := b[1]
	b2 := b[2]
	b3 := b[3]
	b4 := b[4]

	// [ ... a b c ] is shorthand for ... + a<<104 + b<<52 + c<<0 mod n.
	// px is sum(a[i]*b[x-i], i=0..x) for x<=4 and i=(x-4)..4 for x>=4.
	// [x 0 0 0 0 0] = [x*R].
	d := u128(a0) * u128(b3)
	d += u128(a1) * u128(b2)
	d += u128(a2) * u128(b1)
	d += u128(a3) * u128(b0)
	// d has <= 114 bits: [d 0 0 0] = [p3 0 0 0].
	c := u128(a4) * u128(b4)
	// c has <= 112 bits: [c 0 0 0 0 d 0 0 0] = [p8 0 0 0 0 p3 0 0 0].
	d += u128(FE_R) * u128(u64(c))
	c >>= 64
	t3 := u64(d) & FE_M52
	d >>= 52
	// t3 <= 52 bits, d <= 63 bits:
	// [(c<<12) 0 0 0 0 d t3 0 0 0] = [p8 0 0 0 0 p3 0 0 0].

	d += u128(a0) * u128(b4)
	d += u128(a1) * u128(b3)
	d += u128(a2) * u128(b2)
	d += u128(a3) * u128(b1)
	d += u128(a4) * u128(b0)
	// d has <= 115 bits: [(c<<12) 0 0 0 0 d t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	d += u128(FE_R << 12) * u128(u64(c))
	// d has <= 116 bits: [d t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	t4 := u64(d) & FE_M52
	d >>= 52
	// t4 <= 52 bits, d <= 64 bits: [d t4 t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	tx := t4 >> 48
	t4 &= FE_M52 >> 4
	// tx <= 4 bits, t4 <= 48 bits: [d t4+(tx<<48) t3 0 0 0].

	c = u128(a0) * u128(b0)
	// c has <= 112 bits: [d t4+(tx<<48) t3 0 0 c] = [p8 0 0 0 p4 p3 0 0 p0].
	d += u128(a1) * u128(b4)
	d += u128(a2) * u128(b3)
	d += u128(a3) * u128(b2)
	d += u128(a4) * u128(b1)
	// d has <= 114 bits: [d t4+(tx<<48) t3 0 0 c] = [p8 0 0 p5 p4 p3 0 0 p0].
	u0 := u64(d) & FE_M52
	d >>= 52
	// u0 <= 52 bits, d <= 62 bits: [d u0 t4+(tx<<48) t3 0 0 c].
	u0 = (u0 << 4) | tx
	// u0 <= 56 bits: [d 0 t4+(u0<<48) t3 0 0 c].
	c += u128(u0) * u128(FE_R >> 4)
	// c has <= 113 bits: [d 0 t4 t3 0 0 c] = [p8 0 0 p5 p4 p3 0 0 p0].
	r[0] = u64(c) & FE_M52
	c >>= 52
	// r[0] <= 52 bits, c <= 61 bits: [d 0 t4 t3 0 c r0].

	c += u128(a0) * u128(b1)
	c += u128(a1) * u128(b0)
	// c has <= 114 bits: [d 0 t4 t3 0 c r0] = [p8 0 0 p5 p4 p3 0 p1 p0].
	d += u128(a2) * u128(b4)
	d += u128(a3) * u128(b3)
	d += u128(a4) * u128(b2)
	// d has <= 114 bits: [d 0 t4 t3 0 c r0] = [p8 0 p6 p5 p4 p3 0 p1 p0].
	c += u128(u64(d) & FE_M52) * u128(FE_R)
	d >>= 52
	// c has <= 115 bits, d <= 62 bits: [d 0 0 t4 t3 0 c r0].
	r[1] = u64(c) & FE_M52
	c >>= 52
	// r[1] <= 52 bits, c <= 63 bits: [d 0 0 t4 t3 c r1 r0].

	c += u128(a0) * u128(b2)
	c += u128(a1) * u128(b1)
	c += u128(a2) * u128(b0)
	// c has <= 114 bits: [d 0 0 t4 t3 c r1 r0] = [p8 0 p6 p5 p4 p3 p2 p1 p0].
	d += u128(a3) * u128(b4)
	d += u128(a4) * u128(b3)
	// d has <= 114 bits: [d 0 0 t4 t3 c r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
	c += u128(FE_R) * u128(u64(d))
	d >>= 64
	// c has <= 115 bits, d <= 50 bits: [(d<<12) 0 0 0 t4 t3 c r1 r0].

	r[2] = u64(c) & FE_M52
	c >>= 52
	// r[2] <= 52 bits, c <= 63 bits: [(d<<12) 0 0 0 t4 t3+c r2 r1 r0].
	c += u128(FE_R << 12) * u128(u64(d))
	c += u128(t3)
	// c has <= 100 bits: [t4 c r2 r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
	r[3] = u64(c) & FE_M52
	c >>= 52
	// r[3] <= 52 bits, c <= 48 bits: [t4+c r3 r2 r1 r0].
	r[4] = u64(c) + t4
	// r[4] <= 49 bits: [r4 r3 r2 r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
}

// Bounds: r and a are [5]u64 arrays; all indices are constants 0..4.
fe_sqr_inner :: #force_inline proc "contextless" (r: ^[5]u64, a: ^[5]u64) #no_bounds_check {
	a0 := a[0]
	a1 := a[1]
	a2 := a[2]
	a3 := a[3]
	a4 := a[4]

	// [ ... a b c ] is shorthand for ... + a<<104 + b<<52 + c<<0 mod n.
	// px is sum(a[i]*a[x-i], i=0..x).
	// [x 0 0 0 0 0] = [x*R].
	d := u128(a0 * 2) * u128(a3)
	d += u128(a1 * 2) * u128(a2)
	// d has <= 114 bits: [d 0 0 0] = [p3 0 0 0].
	c := u128(a4) * u128(a4)
	// c has <= 112 bits: [c 0 0 0 0 d 0 0 0] = [p8 0 0 0 0 p3 0 0 0].
	d += u128(FE_R) * u128(u64(c))
	c >>= 64
	t3 := u64(d) & FE_M52
	d >>= 52
	// t3 <= 52 bits, d <= 63 bits:
	// [(c<<12) 0 0 0 0 d t3 0 0 0] = [p8 0 0 0 0 p3 0 0 0].

	a4 *= 2
	d += u128(a0) * u128(a4)
	d += u128(a1 * 2) * u128(a3)
	d += u128(a2) * u128(a2)
	// d has <= 115 bits: [(c<<12) 0 0 0 0 d t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	d += u128(FE_R << 12) * u128(u64(c))
	// d has <= 116 bits: [d t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	t4 := u64(d) & FE_M52
	d >>= 52
	// t4 <= 52 bits, d <= 64 bits: [d t4 t3 0 0 0] = [p8 0 0 0 p4 p3 0 0 0].
	tx := t4 >> 48
	t4 &= FE_M52 >> 4
	// tx <= 4 bits, t4 <= 48 bits: [d t4+(tx<<48) t3 0 0 0].

	c = u128(a0) * u128(a0)
	// c has <= 112 bits: [d t4+(tx<<48) t3 0 0 c] = [p8 0 0 0 p4 p3 0 0 p0].
	d += u128(a1) * u128(a4)
	d += u128(a2 * 2) * u128(a3)
	// d has <= 114 bits: [d t4+(tx<<48) t3 0 0 c] = [p8 0 0 p5 p4 p3 0 0 p0].
	u0 := u64(d) & FE_M52
	d >>= 52
	// u0 <= 52 bits, d <= 62 bits: [d u0 t4+(tx<<48) t3 0 0 c].
	u0 = (u0 << 4) | tx
	// u0 <= 56 bits: [d 0 t4+(u0<<48) t3 0 0 c].
	c += u128(u0) * u128(FE_R >> 4)
	// c has <= 113 bits: [d 0 t4 t3 0 0 c] = [p8 0 0 p5 p4 p3 0 0 p0].
	r[0] = u64(c) & FE_M52
	c >>= 52
	// r[0] <= 52 bits, c <= 61 bits: [d 0 t4 t3 0 c r0].

	a0 *= 2
	c += u128(a0) * u128(a1)
	// c has <= 114 bits: [d 0 t4 t3 0 c r0] = [p8 0 0 p5 p4 p3 0 p1 p0].
	d += u128(a2) * u128(a4)
	d += u128(a3) * u128(a3)
	// d has <= 114 bits: [d 0 t4 t3 0 c r0] = [p8 0 p6 p5 p4 p3 0 p1 p0].
	c += u128(u64(d) & FE_M52) * u128(FE_R)
	d >>= 52
	// c has <= 115 bits, d <= 62 bits: [d 0 0 t4 t3 0 c r0].
	r[1] = u64(c) & FE_M52
	c >>= 52
	// r[1] <= 52 bits, c <= 63 bits: [d 0 0 t4 t3 c r1 r0].

	c += u128(a0) * u128(a2)
	c += u128(a1) * u128(a1)
	// c has <= 114 bits: [d 0 0 t4 t3 c r1 r0] = [p8 0 p6 p5 p4 p3 p2 p1 p0].
	d += u128(a3) * u128(a4)
	// d has <= 114 bits: [d 0 0 t4 t3 c r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
	c += u128(FE_R) * u128(u64(d))
	d >>= 64
	// c has <= 115 bits, d <= 50 bits: [(d<<12) 0 0 0 t4 t3 c r1 r0].
	r[2] = u64(c) & FE_M52
	c >>= 52
	// r[2] <= 52 bits, c <= 63 bits: [(d<<12) 0 0 0 t4 t3+c r2 r1 r0].

	c += u128(FE_R << 12) * u128(u64(d))
	c += u128(t3)
	// c has <= 100 bits: [t4 c r2 r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
	r[3] = u64(c) & FE_M52
	c >>= 52
	// r[3] <= 52 bits, c <= 48 bits: [t4+c r3 r2 r1 r0].
	r[4] = u64(c) + t4
	// r[4] <= 49 bits: [r4 r3 r2 r1 r0] = [p8 p7 p6 p5 p4 p3 p2 p1 p0].
}
