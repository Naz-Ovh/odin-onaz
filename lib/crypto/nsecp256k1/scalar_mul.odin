package nsecp256k1

// Add a*b to the 192-bit accumulator (c0,c1,c2); c2 must never overflow.
_sc_muladd :: #force_inline proc "contextless" (c0, c1, c2, a, b: u64) -> (u64, u64, u64) {
	t := u128(a) * u128(b)
	tl := u64(t)
	th := u64(t >> 64) // at most 0xFFFFFFFFFFFFFFFE
	s := u128(c0) + u128(tl)
	c0n := u64(s)
	th += u64(s >> 64) // at most 0xFFFFFFFFFFFFFFFF
	s = u128(c1) + u128(th)
	c1n := u64(s)
	c2n := c2 + u64(s >> 64)
	return c0n, c1n, c2n
}

// Add a*b to the 128-bit accumulator (c0,c1); c1 must never overflow.
_sc_muladd_fast :: #force_inline proc "contextless" (c0, c1, a, b: u64) -> (u64, u64) {
	t := u128(a) * u128(b)
	tl := u64(t)
	th := u64(t >> 64)
	s := u128(c0) + u128(tl)
	c0n := u64(s)
	th += u64(s >> 64)
	s = u128(c1) + u128(th)
	c1n := u64(s)
	return c0n, c1n
}

// Add a to the 192-bit accumulator (c0,c1,c2); c2 must never overflow.
_sc_sumadd :: #force_inline proc "contextless" (c0, c1, c2, a: u64) -> (u64, u64, u64) {
	s := u128(c0) + u128(a)
	c0n := u64(s)
	over := u64(s >> 64)
	s = u128(c1) + u128(over)
	c1n := u64(s)
	c2n := c2 + u64(s >> 64)
	return c0n, c1n, c2n
}

// Add a to the 128-bit accumulator (c0,c1); c1 must never overflow and c2 is zero.
_sc_sumadd_fast :: #force_inline proc "contextless" (c0, c1, a: u64) -> (u64, u64) {
	s := u128(c0) + u128(a)
	c0n := u64(s)
	c1n := c1 + u64(s >> 64)
	return c0n, c1n
}

// Compute the 512-bit product l = a * b.
_sc_mul_512 :: proc "contextless" (l: ^[8]u64, a, b: ^Sc) #no_bounds_check {
	// Fixed indices 0..3 of d[4] and 0..7 of l[8].
	a0 := a.d[0]
	a1 := a.d[1]
	a2 := a.d[2]
	a3 := a.d[3]
	b0 := b.d[0]
	b1 := b.d[1]
	b2 := b.d[2]
	b3 := b.d[3]
	c0: u64 = 0
	c1: u64 = 0
	c2: u64 = 0

	c0, c1 = _sc_muladd_fast(c0, c1, a0, b0)
	l[0] = c0
	c0 = c1
	c1 = 0

	c0, c1, c2 = _sc_muladd(c0, c1, c2, a0, b1)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a1, b0)
	l[1] = c0
	c0 = c1
	c1 = c2
	c2 = 0

	c0, c1, c2 = _sc_muladd(c0, c1, c2, a0, b2)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a1, b1)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a2, b0)
	l[2] = c0
	c0 = c1
	c1 = c2
	c2 = 0

	c0, c1, c2 = _sc_muladd(c0, c1, c2, a0, b3)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a1, b2)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a2, b1)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a3, b0)
	l[3] = c0
	c0 = c1
	c1 = c2
	c2 = 0

	c0, c1, c2 = _sc_muladd(c0, c1, c2, a1, b3)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a2, b2)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a3, b1)
	l[4] = c0
	c0 = c1
	c1 = c2
	c2 = 0

	c0, c1, c2 = _sc_muladd(c0, c1, c2, a2, b3)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, a3, b2)
	l[5] = c0
	c0 = c1
	c1 = c2
	c2 = 0

	c0, c1 = _sc_muladd_fast(c0, c1, a3, b3)
	l[6] = c0
	c0 = c1
	l[7] = c0
}

// Reduce the 512-bit product l modulo n and store in r.
_sc_reduce_512 :: proc "contextless" (r: ^Sc, l: ^[8]u64) #no_bounds_check {
	// Fixed indices 0..7 of l[8] and 0..3 of r.d[4].
	n0 := l[4]
	n1 := l[5]
	n2 := l[6]
	n3 := l[7]
	m0, m1, m2, m3, m4, m5, m6: u64
	p0, p1, p2, p3, p4: u64
	c0: u64
	c1: u64
	c2: u64

	// Reduce 512 bits into 385: m[0..6] = l[0..3] + n[0..3] * (2^256 - n).
	c0 = l[0]
	c1 = 0
	c2 = 0
	c0, c1 = _sc_muladd_fast(c0, c1, n0, N_C_0)
	m0 = c0
	c0 = c1
	c1 = 0
	c0, c1 = _sc_sumadd_fast(c0, c1, l[1])
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n1, N_C_0)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n0, N_C_1)
	m1 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, l[2])
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n2, N_C_0)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n1, N_C_1)
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, n0)
	m2 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, l[3])
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n3, N_C_0)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n2, N_C_1)
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, n1)
	m3 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1, c2 = _sc_muladd(c0, c1, c2, n3, N_C_1)
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, n2)
	m4 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1 = _sc_sumadd_fast(c0, c1, n3)
	m5 = c0
	c0 = c1
	c1 = 0
	m6 = c0

	// Reduce 385 bits into 258: p[0..4] = m[0..3] + m[4..6] * (2^256 - n).
	c0 = m0
	c1 = 0
	c2 = 0
	c0, c1 = _sc_muladd_fast(c0, c1, m4, N_C_0)
	p0 = c0
	c0 = c1
	c1 = 0
	c0, c1 = _sc_sumadd_fast(c0, c1, m1)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, m5, N_C_0)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, m4, N_C_1)
	p1 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, m2)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, m6, N_C_0)
	c0, c1, c2 = _sc_muladd(c0, c1, c2, m5, N_C_1)
	c0, c1, c2 = _sc_sumadd(c0, c1, c2, m4)
	p2 = c0
	c0 = c1
	c1 = c2
	c2 = 0
	c0, c1 = _sc_sumadd_fast(c0, c1, m3)
	c0, c1 = _sc_muladd_fast(c0, c1, m6, N_C_1)
	c0, c1 = _sc_sumadd_fast(c0, c1, m5)
	p3 = c0
	c0 = c1
	c1 = 0
	p4 = c0 + m6

	// Reduce 258 bits into 256: r[0..3] = p[0..3] + p[4] * (2^256 - n).
	c128 := u128(p0) + u128(N_C_0) * u128(p4)
	r.d[0] = u64(c128)
	c128 >>= 64
	c128 += u128(p1) + u128(N_C_1) * u128(p4)
	r.d[1] = u64(c128)
	c128 >>= 64
	c128 += u128(p2) + u128(p4)
	r.d[2] = u64(c128)
	c128 >>= 64
	c128 += u128(p3)
	r.d[3] = u64(c128)
	c := u64(c128 >> 64)

	// Final reduction of r.
	_sc_reduce(r, c + _sc_check_overflow(r))
}

// Multiply two scalars modulo n.
sc_mul :: proc "contextless" (r, a, b: ^Sc) {
	l: [8]u64 = ---
	_sc_mul_512(&l, a, b)
	_sc_reduce_512(r, &l)
}

// Multiply a and b without reduction, shift right by shift (>= 256), round to nearest.
sc_mul_shift_var :: proc "contextless" (r, a, b: ^Sc, shift: uint) #no_bounds_check {
	// l has 8 limbs; the shift guards keep every dynamic l index in 0..7.
	l: [8]u64 = ---
	_sc_mul_512(&l, a, b)
	shiftlimbs := shift >> 6
	shiftlow := shift & 0x3F
	shifthigh := uint(64) - shiftlow
	if shift < 512 {
		v := l[shiftlimbs] >> shiftlow
		if shift < 448 && shiftlow != 0 {
			v |= l[shiftlimbs + 1] << shifthigh
		}
		r.d[0] = v
	} else {
		r.d[0] = 0
	}
	if shift < 448 {
		v := l[shiftlimbs + 1] >> shiftlow
		if shift < 384 && shiftlow != 0 {
			v |= l[shiftlimbs + 2] << shifthigh
		}
		r.d[1] = v
	} else {
		r.d[1] = 0
	}
	if shift < 384 {
		v := l[shiftlimbs + 2] >> shiftlow
		if shift < 320 && shiftlow != 0 {
			v |= l[shiftlimbs + 3] << shifthigh
		}
		r.d[2] = v
	} else {
		r.d[2] = 0
	}
	if shift < 320 {
		r.d[3] = l[shiftlimbs + 3] >> shiftlow
	} else {
		r.d[3] = 0
	}
	round_bit: u64 = 0
	if shift > 0 && shift <= 512 {
		round_bit = (l[(shift - 1) >> 6] >> uint((shift - 1) & 0x3F)) & 1
	}
	sc_cadd_bit(r, 0, int(round_bit))
}
