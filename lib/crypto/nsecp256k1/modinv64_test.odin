package nsecp256k1

import "core:testing"

// Reference arithmetic for tests: base 2^32 schoolbook multiply and bitwise
// long-division reduction modulo n. Deliberately simple and unrelated to the
// limb-level carry code under test.

SC_REF_N :: [4]u64{
	0xBFD25E8CD0364141,
	0xBAAEDCE6AF48A03B,
	0xFFFFFFFFFFFFFFFE,
	0xFFFFFFFFFFFFFFFF,
}
SC_REF_NC :: [4]u64{
	0x402DA1732FC9BEBF,
	0x4551231950B75FC4,
	0x0000000000000001,
	0x0000000000000000,
}
SC_REF_HALF :: Sc{{0xDFE92F46681B20A0, 0x5D576E7357A4501D, 0xFFFFFFFFFFFFFFFF, 0x7FFFFFFFFFFFFFFF}}
SC_REF_LAMBDA :: Sc{{0xDF02967C1B23BD72, 0x122E22EA20816678, 0xA5261C028812645A, 0x5363AD4CC05C30E0}}
SC_REF_BOUND1 :: Sc{{0x2016D0B917E4DD77, 0xA2A8918CA85BAFE2, 0, 0}}
SC_REF_BOUND2 :: Sc{{0x2BE08846CEA267ED, 0x8A65287BD47179FB, 0, 0}}

Sc_Test_Rng :: struct {
	s: u64,
}

_sc_rng_make :: proc(seed: u64) -> Sc_Test_Rng {
	return Sc_Test_Rng{s = seed}
}

_sc_rng_next :: proc(r: ^Sc_Test_Rng) -> u64 {
	x := r.s
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.s = x
	return x * 0x2545F4914F6CDD1D
}

_sc_rng_bytes :: proc(r: ^Sc_Test_Rng) -> [32]u8 {
	b: [32]u8 = {}
	for i in 0 ..< 4 {
		v := _sc_rng_next(r)
		for j in 0 ..< 8 {
			b[i * 8 + j] = u8(v >> uint(56 - 8 * j))
		}
	}
	return b
}

_sc_expect :: proc(t: ^testing.T, ok: bool, msg := "check failed") {
	if !ok {
		testing.fail_now(t, msg)
	}
}

_sc_ref_eq :: proc(a, b: Sc) -> bool {
	return a.d[0] == b.d[0] && a.d[1] == b.d[1] && a.d[2] == b.d[2] && a.d[3] == b.d[3]
}

_sc_ref_from_be_bytes :: proc(b: [32]u8) -> Sc {
	res: Sc
	for i in 0 ..< 4 {
		v: u64 = 0
		for j in 0 ..< 8 {
			v = (v << 8) | u64(b[i * 8 + j])
		}
		res.d[3 - i] = v
	}
	return res
}

_sc_ref_to_be_bytes :: proc(a: Sc) -> [32]u8 {
	res: [32]u8 = {}
	for i in 0 ..< 4 {
		v := a.d[3 - i]
		for j in 0 ..< 8 {
			res[i * 8 + j] = u8(v >> uint(56 - 8 * j))
		}
	}
	return res
}

_sc_ref_ge_n :: proc(a: Sc) -> bool {
	n := SC_REF_N
	for i in 0 ..< 4 {
		k := 3 - i
		if a.d[k] != n[k] {
			return a.d[k] > n[k]
		}
	}
	return true
}

_sc_ref_lt :: proc(a, b: Sc) -> bool {
	for i in 0 ..< 4 {
		k := 3 - i
		if a.d[k] != b.d[k] {
			return a.d[k] < b.d[k]
		}
	}
	return false
}

_sc_ref_sub_raw :: proc(a, b: [4]u64) -> [4]u64 {
	res: [4]u64 = {}
	borrow: i128 = 0
	for k in 0 ..< 4 {
		d := i128(a[k]) - i128(b[k]) - borrow
		if d < 0 {
			res[k] = u64(d + (i128(1) << 64))
			borrow = 1
		} else {
			res[k] = u64(d)
			borrow = 0
		}
	}
	return res
}

_sc_ref_reduce_once :: proc(a: Sc) -> Sc {
	if _sc_ref_ge_n(a) {
		n := SC_REF_N
		return Sc{d = _sc_ref_sub_raw(a.d, n)}
	}
	return a
}

_sc_ref_negate :: proc(a: Sc) -> Sc {
	if a.d[0] == 0 && a.d[1] == 0 && a.d[2] == 0 && a.d[3] == 0 {
		return Sc{}
	}
	n := SC_REF_N
	return Sc{d = _sc_ref_sub_raw(n, a.d)}
}

_sc_ref_mul_512 :: proc(a, b: Sc) -> [8]u64 {
	ad: [8]u32
	bd: [8]u32
	for i in 0 ..< 4 {
		ad[2 * i] = u32(a.d[i])
		ad[2 * i + 1] = u32(a.d[i] >> 32)
		bd[2 * i] = u32(b.d[i])
		bd[2 * i + 1] = u32(b.d[i] >> 32)
	}
	prod: [16]u32 = {}
	for i in 0 ..< 8 {
		carry: u64 = 0
		for j in 0 ..< 8 {
			t := u64(ad[i]) * u64(bd[j]) + u64(prod[i + j]) + carry
			prod[i + j] = u32(t)
			carry = t >> 32
		}
		prod[i + 8] = u32(carry)
	}
	res: [8]u64 = {}
	for k in 0 ..< 8 {
		res[k] = u64(prod[2 * k]) | (u64(prod[2 * k + 1]) << 32)
	}
	return res
}

_sc_ref_mod_512 :: proc(p: [8]u64) -> Sc {
	rem: [4]u64 = {}
	n := SC_REF_N
	nc := SC_REF_NC
	for bi in 0 ..< 512 {
		bit := 511 - bi
		carry := (p[bit >> 6] >> uint(bit & 63)) & 1
		for k in 0 ..< 4 {
			next := rem[k] >> 63
			rem[k] = (rem[k] << 1) | carry
			carry = next
		}
		if carry != 0 {
			c: u64 = 0
			for k in 0 ..< 4 {
				s := u128(rem[k]) + u128(nc[k]) + u128(c)
				rem[k] = u64(s)
				c = u64(s >> 64)
			}
			assert(c == 0)
		} else if _sc_ref_ge_n(Sc{d = rem}) {
			rem = _sc_ref_sub_raw(rem, n)
		}
	}
	return Sc{d = rem}
}

_sc_ref_mul :: proc(a, b: Sc) -> Sc {
	return _sc_ref_mod_512(_sc_ref_mul_512(a, b))
}

_sc_ref_add :: proc(a, b: Sc) -> (sum: Sc, overflow: bool) {
	p: [8]u64 = {}
	c: u64 = 0
	for k in 0 ..< 4 {
		s := u128(a.d[k]) + u128(b.d[k]) + u128(c)
		p[k] = u64(s)
		c = u64(s >> 64)
	}
	p[4] = c
	low := Sc{d = {p[0], p[1], p[2], p[3]}}
	overflow = c != 0 || _sc_ref_ge_n(low)
	sum = _sc_ref_mod_512(p)
	return
}

_sc_ref_get_bits :: proc(a: Sc, offset, count: uint) -> u32 {
	res: u64 = 0
	for i in 0 ..< int(count) {
		bit := offset + uint(i)
		b := (a.d[bit >> 6] >> uint(bit & 63)) & 1
		res |= b << uint(i)
	}
	return u32(res)
}

_sc_ref_mul_shift :: proc(a, b: Sc, shift: uint) -> Sc {
	l := _sc_ref_mul_512(a, b)
	res: Sc = {}
	sl := shift & 63
	for i in 0 ..< 4 {
		idx := (shift >> 6) + uint(i)
		v: u64 = 0
		if idx < 8 {
			v = l[idx] >> uint(sl)
			if sl != 0 && idx + 1 < 8 {
				v |= l[idx + 1] << uint(64 - sl)
			}
		}
		res.d[i] = v
	}
	if shift > 0 && shift <= 512 {
		idx := (shift - 1) >> 6
		rb := (l[idx] >> uint((shift - 1) & 63)) & 1
		if rb != 0 {
			one := Sc{d = {1, 0, 0, 0}}
			res, _ = _sc_ref_add(res, one)
		}
	}
	return res
}

_sc_rng_sc :: proc(r: ^Sc_Test_Rng) -> Sc {
	return _sc_ref_reduce_once(_sc_ref_from_be_bytes(_sc_rng_bytes(r)))
}

_sc_edge_raws :: proc() -> [16][4]u64 {
	n: [4]u64 = SC_REF_N
	return [16][4]u64{
		{0, 0, 0, 0},
		{1, 0, 0, 0},
		{n[0] - 1, n[1], n[2], n[3]},
		{n[0], n[1], n[2], n[3]},
		{n[0] + 1, n[1], n[2], n[3]},
		{0xDFE92F46681B20A0, 0x5D576E7357A4501D, 0xFFFFFFFFFFFFFFFF, 0x7FFFFFFFFFFFFFFF},
		{0xDFE92F46681B20A1, 0x5D576E7357A4501D, 0xFFFFFFFFFFFFFFFF, 0x7FFFFFFFFFFFFFFF},
		{0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF},
		{0xFFFFFFFFFFFFFFFF, 0, 0, 0},
		{0, 0xFFFFFFFFFFFFFFFF, 0, 0},
		{0, 0, 0xFFFFFFFFFFFFFFFF, 0},
		{0, 0, 0, 0xFFFFFFFFFFFFFFFF},
		{0xFFFFFFFFFFFFFFFF, 0, 0xFFFFFFFFFFFFFFFF, 0},
		{0, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0},
		{0x8000000000000000, 0, 0, 0},
		{0, 0, 0, 0x8000000000000000},
	}
}

_sc_edge_reduced :: proc() -> [16]Sc {
	raws := _sc_edge_raws()
	res: [16]Sc
	for i in 0 ..< len(raws) {
		res[i] = _sc_ref_reduce_once(Sc{d = raws[i]})
	}
	return res
}

_sc_modinv64_eq :: proc(a, b: Modinv64_Signed62) -> bool {
	for i in 0 ..< 5 {
		if a.v[i] != b.v[i] {
			return false
		}
	}
	return true
}

_sc_expect_modinv64_range :: proc(t: ^testing.T, s: Modinv64_Signed62) {
	for i in 0 ..< 5 {
		_sc_expect(t, s.v[i] >= 0 && s.v[i] <= i64(0x3FFFFFFFFFFFFFFF), "modinv64 limb out of range")
	}
}

@(test)
test_modinv64_scalar_modulus :: proc(t: ^testing.T) {
	rng := _sc_rng_make(0x6A09E667F3BCC908)
	mi := SC_MODINFO
	one := Sc{d = {1, 0, 0, 0}}
	edges := _sc_edge_reduced()

	for _elem_a in edges {
		a := _elem_a
		s1: Modinv64_Signed62
		sc_to_signed62(&s1, &a)
		s2 := s1
		modinv64(&s1, &mi)
		modinv64_var(&s2, &mi)
		_sc_expect(t, _sc_modinv64_eq(s1, s2), "modinv64 ct/var edge mismatch")
		_sc_expect_modinv64_range(t, s1)
		_sc_expect_modinv64_range(t, s2)
		out: Sc
		sc_from_signed62(&out, &s1)
		if sc_is_zero(&a) {
			_sc_expect(t, sc_is_zero(&out), "modinv64 zero input not zero")
		} else {
			_sc_expect(t, _sc_ref_eq(_sc_ref_mul(a, out), one), "modinv64 edge inverse mismatch")
		}
	}

	for _ in 0 ..< 10_000 {
		a := _sc_rng_sc(&rng)
		s1: Modinv64_Signed62
		sc_to_signed62(&s1, &a)
		s2 := s1
		modinv64(&s1, &mi)
		modinv64_var(&s2, &mi)
		_sc_expect(t, _sc_modinv64_eq(s1, s2), "modinv64 ct/var mismatch")
		_sc_expect_modinv64_range(t, s1)
		_sc_expect_modinv64_range(t, s2)
		out: Sc
		sc_from_signed62(&out, &s1)
		if sc_is_zero(&a) {
			_sc_expect(t, sc_is_zero(&out), "modinv64 random zero input not zero")
		} else {
			_sc_expect(t, _sc_ref_eq(_sc_ref_mul(a, out), one), "modinv64 random inverse mismatch")
		}
	}
}

@(test)
test_modinv64_small_modulus :: proc(t: ^testing.T) {
	m := u64(101)
	inv: u64 = 1
	for _ in 0 ..< 6 {
		inv = inv * (u64(2) - m * inv)
	}
	mi := Modinv64_Modinfo{
		modulus = Modinv64_Signed62{v = {i64(m), 0, 0, 0, 0}},
		modulus_inv62 = inv & 0x3FFFFFFFFFFFFFFF,
	}
	for x in 0 ..< int(m) {
		s1 := Modinv64_Signed62{v = {i64(x), 0, 0, 0, 0}}
		s2 := s1
		modinv64(&s1, &mi)
		modinv64_var(&s2, &mi)
		_sc_expect(t, _sc_modinv64_eq(s1, s2), "modinv64 small modulus ct/var mismatch")
		_sc_expect_modinv64_range(t, s1)
		if x == 0 {
			_sc_expect(t, s1.v[0] == 0 && s1.v[1] == 0 && s1.v[2] == 0 && s1.v[3] == 0 && s1.v[4] == 0, "modinv64 small zero input")
		} else {
			y: u64 = 1
			for y < m {
				if (u64(x) * y) % m == 1 {
					break
				}
				y += 1
			}
			_sc_expect(t, s1.v[0] == i64(y) && s1.v[1] == 0 && s1.v[2] == 0 && s1.v[3] == 0 && s1.v[4] == 0, "modinv64 small modulus inverse mismatch")
		}
	}
}
