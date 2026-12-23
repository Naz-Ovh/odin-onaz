package nsecp256k1

import "core:testing"

@(test)
test_scalar_set_get_b32 :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x123456789ABCDEF1)
	raws := _sc_edge_raws()
	for r in raws {
		raw := Sc{d = r}
		bytes := _sc_ref_to_be_bytes(raw)
		over := _sc_ref_ge_n(raw)
		want := _sc_ref_reduce_once(raw)
		got: Sc
		got_over := sc_set_b32(&got, &bytes)
		_sc_expect(t, got_over == over, "sc_set_b32 overflow mismatch")
		_sc_expect(t, _sc_ref_eq(got, want), "sc_set_b32 value mismatch")
		back: [32]u8
		sc_get_b32(&back, &got)
		_sc_expect(t, back == _sc_ref_to_be_bytes(want), "sc_get_b32 mismatch")
		got2: Sc
		sec := sc_set_b32_seckey(&got2, &bytes)
		_sc_expect(t, sec == (!over && !(want.d[0] == 0 && want.d[1] == 0 && want.d[2] == 0 && want.d[3] == 0)), "sc_set_b32_seckey mismatch")
		_sc_expect(t, _sc_ref_eq(got2, want), "sc_set_b32_seckey value mismatch")
	}
	for _ in 0 ..< 2000 {
		bytes := _sc_rng_bytes(&rng)
		raw := _sc_ref_from_be_bytes(bytes)
		over := _sc_ref_ge_n(raw)
		want := _sc_ref_reduce_once(raw)
		got: Sc
		got_over := sc_set_b32(&got, &bytes)
		_sc_expect(t, got_over == over, "sc_set_b32 random overflow mismatch")
		_sc_expect(t, _sc_ref_eq(got, want), "sc_set_b32 random value mismatch")
		got2: Sc
		sec := sc_set_b32_seckey(&got2, &bytes)
		_sc_expect(t, sec == (!over && !(want.d[0] == 0 && want.d[1] == 0 && want.d[2] == 0 && want.d[3] == 0)), "sc_set_b32_seckey random mismatch")
	}
	for v in ([]u32{0, 1, 2, 0xFFFFFFFF, 0x80000000, 0x12345678}) {
		s: Sc
		sc_set_int(&s, v)
		_sc_expect(t, s.d[0] == u64(v) && s.d[1] == 0 && s.d[2] == 0 && s.d[3] == 0, "sc_set_int mismatch")
	}
}

@(test)
test_scalar_add_and_basic :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x0F1E2D3C4B5A6978)
	edges := _sc_edge_reduced()
	for _elem_a in edges {
		a := _elem_a
		for _elem_b in edges {
			b := _elem_b
			got: Sc
			ov := sc_add(&got, &a, &b)
			want, wov := _sc_ref_add(a, b)
			_sc_expect(t, ov == wov, "sc_add overflow edge mismatch")
			_sc_expect(t, _sc_ref_eq(got, want), "sc_add edge mismatch")
		}
	}
	for _ in 0 ..< 5000 {
		a := _sc_rng_sc(&rng)
		b := _sc_rng_sc(&rng)
		got: Sc
		ov := sc_add(&got, &a, &b)
		want, wov := _sc_ref_add(a, b)
		_sc_expect(t, ov == wov, "sc_add overflow random mismatch")
		_sc_expect(t, _sc_ref_eq(got, want), "sc_add random mismatch")
		x := a
		xov := sc_add(&x, &x, &b)
		_sc_expect(t, xov == wov && _sc_ref_eq(x, want), "sc_add alias a mismatch")
		y := b
		yov := sc_add(&y, &a, &y)
		_sc_expect(t, yov == wov && _sc_ref_eq(y, want), "sc_add alias b mismatch")
	}
	for _elem_a in edges {
		a := _elem_a
		got: Sc
		sc_negate(&got, &a)
		want := _sc_ref_negate(a)
		_sc_expect(t, _sc_ref_eq(got, want), "sc_negate mismatch")
		x := a
		sc_negate(&x, &x)
		_sc_expect(t, _sc_ref_eq(x, want), "sc_negate alias mismatch")

		h: Sc
		sc_half(&h, &a)
		hh := a
		sc_half(&hh, &hh)
		_sc_expect(t, _sc_ref_eq(h, hh), "sc_half alias mismatch")
		sum, _ := _sc_ref_add(h, h)
		_sc_expect(t, _sc_ref_eq(sum, a), "sc_half value mismatch")

		for flag in ([]int{0, 1}) {
			c := a
			rc := sc_cond_negate(&c, flag)
			if flag == 0 {
				_sc_expect(t, rc == 1 && _sc_ref_eq(c, a), "sc_cond_negate flag0 mismatch")
			} else {
				_sc_expect(t, rc == -1 && _sc_ref_eq(c, want), "sc_cond_negate flag1 mismatch")
			}
		}

		_sc_expect(t, sc_is_zero(&a) == (a.d[0] == 0 && a.d[1] == 0 && a.d[2] == 0 && a.d[3] == 0), "sc_is_zero mismatch")
		_sc_expect(t, sc_is_one(&a) == (a.d[0] == 1 && a.d[1] == 0 && a.d[2] == 0 && a.d[3] == 0), "sc_is_one mismatch")
		_sc_expect(t, sc_is_even(&a) == ((a.d[0] & 1) == 0), "sc_is_even mismatch")
		_sc_expect(t, sc_is_high(&a) == _sc_ref_lt(SC_REF_HALF, a), "sc_is_high mismatch")
		for _elem_b in edges {
			b := _elem_b
			_sc_expect(t, sc_eq(&a, &b) == _sc_ref_eq(a, b), "sc_eq mismatch")
		}
	}
	for _ in 0 ..< 1000 {
		a := _sc_rng_sc(&rng)
		got: Sc
		sc_negate(&got, &a)
		_sc_expect(t, _sc_ref_eq(got, _sc_ref_negate(a)), "sc_negate random mismatch")
		h: Sc
		sc_half(&h, &a)
		sum, _ := _sc_ref_add(h, h)
		_sc_expect(t, _sc_ref_eq(sum, a), "sc_half random mismatch")
		f := int(_sc_rng_next(&rng) & 1)
		c := a
		rc := sc_cond_negate(&c, f)
		want := f == 1 ? _sc_ref_negate(a) : a
		_sc_expect(t, rc == (f == 0 ? 1 : -1) && _sc_ref_eq(c, want), "sc_cond_negate random mismatch")
	}
}

@(test)
test_scalar_cadd_bit_and_bits :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0xA1B2C3D4E5F60718)
	for bit in 0 ..< 256 {
		base := Sc{d = {_sc_rng_next(&rng), _sc_rng_next(&rng), 0, 0}}
		base = _sc_ref_reduce_once(base)
		one := Sc{d = {0, 0, 0, 0}}
		one.d[bit >> 6] = u64(1) << uint(bit & 63)
		want, _ := _sc_ref_add(base, one)
		x := base
		sc_cadd_bit(&x, uint(bit), 0)
		_sc_expect(t, _sc_ref_eq(x, base), "sc_cadd_bit flag0 mismatch")
		sc_cadd_bit(&x, uint(bit), 1)
		_sc_expect(t, _sc_ref_eq(x, want), "sc_cadd_bit flag1 mismatch")
	}
	for _ in 0 ..< 1000 {
		a := _sc_rng_sc(&rng)
		for bit in ([]uint{0, 1, 31, 32, 63, 64, 127, 128, 191, 200, 255}) {
			got := sc_get_bits_limb32(&a, bit, 1)
			_sc_expect(t, got == _sc_ref_get_bits(a, bit, 1), "sc_get_bits_limb32 1-bit mismatch")
			gotv := sc_get_bits_var(&a, bit, 1)
			_sc_expect(t, gotv == got, "sc_get_bits_var 1-bit mismatch")
		}
	}
	for base in ([]uint{0, 32, 64, 96, 128, 160, 192, 224}) {
		for off in 0 ..< 32 {
			offset := base + uint(off)
			maxc := 32 - uint(off)
			for c in 1 ..= int(maxc) {
				count := uint(c)
				a := _sc_rng_sc(&rng)
				want := _sc_ref_get_bits(a, offset, count)
				got := sc_get_bits_limb32(&a, offset, count)
				_sc_expect(t, got == want, "sc_get_bits_limb32 mismatch")
				gotv := sc_get_bits_var(&a, offset, count)
				_sc_expect(t, gotv == want, "sc_get_bits_var limb32 mismatch")
			}
		}
	}
	for _ in 0 ..< 2000 {
		a := _sc_rng_sc(&rng)
		offset := uint(_sc_rng_next(&rng) % 256)
		maxc := 256 - offset
		if maxc > 32 {
			maxc = 32
		}
		count := uint(_sc_rng_next(&rng)%u64(maxc)) + 1
		want := _sc_ref_get_bits(a, offset, count)
		got := sc_get_bits_var(&a, offset, count)
		_sc_expect(t, got == want, "sc_get_bits_var random mismatch")
	}
}

@(test)
test_scalar_cmov_clear_and_signed62 :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x55AA55AA12345678)
	edges := _sc_edge_reduced()
	for _elem_a in edges {
		a := _elem_a
		for _ in 0 ..< 2 {
			b := _sc_rng_sc(&rng)
			for flag in ([]int{0, 1}) {
				r := a
				sc_cmov(&r, &b, flag)
				want := flag == 1 ? b : a
				_sc_expect(t, _sc_ref_eq(r, want), "sc_cmov mismatch")
				ra := a
				sc_cmov(&ra, &ra, flag)
				_sc_expect(t, _sc_ref_eq(ra, a), "sc_cmov alias mismatch")
			}
		}
		s := Modinv64_Signed62{}
		sc_to_signed62(&s, &a)
		back: Sc
		sc_from_signed62(&back, &s)
		_sc_expect(t, _sc_ref_eq(back, a), "signed62 roundtrip mismatch")
		for i in 0 ..< 4 {
			_sc_expect(t, s.v[i] >= 0 && s.v[i] < i64(1 << 62), "signed62 low limb range")
		}
		_sc_expect(t, s.v[4] >= 0 && s.v[4] < 256, "signed62 top limb range")
		cl := a
		sc_clear(&cl)
		_sc_expect(t, cl.d[0] == 0 && cl.d[1] == 0 && cl.d[2] == 0 && cl.d[3] == 0, "sc_clear mismatch")
	}
}

@(test)
test_scalar_mul_100k :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0xDEADBEEFCAFEBABE)
	edges := _sc_edge_reduced()
	for _elem_a in edges {
		a := _elem_a
		for _elem_b in edges {
			b := _elem_b
			got: Sc
			sc_mul(&got, &a, &b)
			want := _sc_ref_mul(a, b)
			_sc_expect(t, _sc_ref_eq(got, want), "sc_mul edge mismatch")
		}
	}
	for _ in 0 ..< 100_000 {
		a := _sc_rng_sc(&rng)
		b := _sc_rng_sc(&rng)
		got: Sc
		sc_mul(&got, &a, &b)
		want := _sc_ref_mul(a, b)
		_sc_expect(t, _sc_ref_eq(got, want), "sc_mul random mismatch")
	}
	for _ in 0 ..< 1000 {
		a := _sc_rng_sc(&rng)
		b := _sc_rng_sc(&rng)
		want := _sc_ref_mul(a, b)
		x := a
		sc_mul(&x, &x, &b)
		_sc_expect(t, _sc_ref_eq(x, want), "sc_mul alias a mismatch")
		y := b
		sc_mul(&y, &a, &y)
		_sc_expect(t, _sc_ref_eq(y, want), "sc_mul alias b mismatch")
	}
}

@(test)
test_scalar_mul_shift_var :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x1122334455667788)
	edges := _sc_edge_reduced()
	shifts := []uint{256, 257, 300, 319, 320, 321, 383, 384, 385, 447, 448, 449, 511, 512}
	for shift in shifts {
		for _elem_a in edges {
			a := _elem_a
			for _elem_b in edges {
				b := _elem_b
				got: Sc
				sc_mul_shift_var(&got, &a, &b, shift)
				want := _sc_ref_mul_shift(a, b, shift)
				_sc_expect(t, _sc_ref_eq(got, want), "sc_mul_shift_var edge mismatch")
			}
		}
		for _ in 0 ..< 100 {
			a := _sc_rng_sc(&rng)
			b := _sc_rng_sc(&rng)
			got: Sc
			sc_mul_shift_var(&got, &a, &b, shift)
			want := _sc_ref_mul_shift(a, b, shift)
			_sc_expect(t, _sc_ref_eq(got, want), "sc_mul_shift_var random mismatch")
		}
	}
	for _ in 0 ..< 100 {
		a := _sc_rng_sc(&rng)
		b := _sc_rng_sc(&rng)
		want := _sc_ref_mul_shift(a, b, 384)
		x := a
		sc_mul_shift_var(&x, &x, &b, 384)
		_sc_expect(t, _sc_ref_eq(x, want), "sc_mul_shift_var alias a mismatch")
		y := b
		sc_mul_shift_var(&y, &a, &y, 384)
		_sc_expect(t, _sc_ref_eq(y, want), "sc_mul_shift_var alias b mismatch")
	}
}

@(test)
test_scalar_split :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x87654321FEDCBA98)
	edges := _sc_edge_reduced()
	for _elem_k in edges {
		k := _elem_k
		r1, r2: Sc
		sc_split_128(&r1, &r2, &k)
		_sc_expect(t, r1.d[0] == k.d[0] && r1.d[1] == k.d[1] && r1.d[2] == 0 && r1.d[3] == 0, "sc_split_128 r1 mismatch")
		_sc_expect(t, r2.d[0] == k.d[2] && r2.d[1] == k.d[3] && r2.d[2] == 0 && r2.d[3] == 0, "sc_split_128 r2 mismatch")
		ka := k
		ar1: Sc
		sc_split_128(&ar1, &ka, &ka)
		_sc_expect(t, ar1.d[0] == k.d[0] && ar1.d[1] == k.d[1] && ar1.d[2] == 0 && ar1.d[3] == 0, "sc_split_128 alias k r1 mismatch")
		_sc_expect(t, ka.d[0] == k.d[2] && ka.d[1] == k.d[3] && ka.d[2] == 0 && ka.d[3] == 0, "sc_split_128 alias k r2 mismatch")

		s1, s2: Sc
		sc_split_lambda(&s1, &s2, &k)
		prod := _sc_ref_mul(SC_REF_LAMBDA, s2)
		sum, _ := _sc_ref_add(prod, s1)
		_sc_expect(t, _sc_ref_eq(sum, k), "sc_split_lambda sum mismatch")
		_sc_expect(t, !_sc_ref_ge_n(s1) && !_sc_ref_ge_n(s2), "sc_split_lambda not reduced")
		neg1 := _sc_ref_negate(s1)
		neg2 := _sc_ref_negate(s2)
		_sc_expect(t, _sc_ref_lt(s1, SC_REF_BOUND1) || _sc_ref_lt(neg1, SC_REF_BOUND1), "sc_split_lambda r1 bound")
		_sc_expect(t, _sc_ref_lt(s2, SC_REF_BOUND2) || _sc_ref_lt(neg2, SC_REF_BOUND2), "sc_split_lambda r2 bound")
	}
	for _ in 0 ..< 1000 {
		k := _sc_rng_sc(&rng)
		s1, s2: Sc
		sc_split_lambda(&s1, &s2, &k)
		prod := _sc_ref_mul(SC_REF_LAMBDA, s2)
		sum, _ := _sc_ref_add(prod, s1)
		_sc_expect(t, _sc_ref_eq(sum, k), "sc_split_lambda random sum mismatch")
		_sc_expect(t, !_sc_ref_ge_n(s1) && !_sc_ref_ge_n(s2), "sc_split_lambda random not reduced")
		neg1 := _sc_ref_negate(s1)
		neg2 := _sc_ref_negate(s2)
		_sc_expect(t, _sc_ref_lt(s1, SC_REF_BOUND1) || _sc_ref_lt(neg1, SC_REF_BOUND1), "sc_split_lambda random r1 bound")
		_sc_expect(t, _sc_ref_lt(s2, SC_REF_BOUND2) || _sc_ref_lt(neg2, SC_REF_BOUND2), "sc_split_lambda random r2 bound")
	}
}

@(test)
test_scalar_inverse_constant_and_var :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0xC0FFEE123456789A)
	edges := _sc_edge_reduced()
	for _elem_a in edges {
		a := _elem_a
		i1, i2: Sc
		sc_inverse(&i1, &a)
		sc_inverse_var(&i2, &a)
		_sc_expect(t, _sc_ref_eq(i1, i2), "scalar inverse ct/var edge mismatch")
		if sc_is_zero(&a) {
			_sc_expect(t, sc_is_zero(&i1), "scalar inverse of zero not zero")
		} else {
			one := Sc{d = {1, 0, 0, 0}}
			prod := _sc_ref_mul(a, i1)
			_sc_expect(t, _sc_ref_eq(prod, one), "scalar inverse edge product mismatch")
		}
	}
	for _ in 0 ..< 10_000 {
		a := _sc_rng_sc(&rng)
		i1, i2: Sc
		sc_inverse(&i1, &a)
		sc_inverse_var(&i2, &a)
		_sc_expect(t, _sc_ref_eq(i1, i2), "scalar inverse ct/var mismatch")
		if sc_is_zero(&a) {
			_sc_expect(t, sc_is_zero(&i1), "scalar inverse of zero mismatch")
		} else {
			one := Sc{d = {1, 0, 0, 0}}
			prod := _sc_ref_mul(a, i1)
			_sc_expect(t, _sc_ref_eq(prod, one), "scalar inverse product mismatch")
		}
	}
	for _ in 0 ..< 100 {
		a := _sc_rng_sc(&rng)
		one := Sc{d = {1, 0, 0, 0}}
		x := a
		sc_inverse(&x, &x)
		_sc_expect(t, _sc_ref_eq(_sc_ref_mul(a, x), one), "scalar inverse alias mismatch")
	}
}
