package nsecp256k1

import "core:testing"

// Slow reference arithmetic for the group tests: 256-bit schoolbook field
// arithmetic and affine double-and-add on curve points. Deliberately unrelated
// to the limb-level field and group code under test.

@(private)
_test_edge_scalars :: proc() -> [14]Sc {
	return [14]Sc{
		SC_ZERO,
		SC_ONE,
		Sc{d = {2, 0, 0, 0}},
		Sc{d = {N_0 - 1, N_1, N_2, N_3}},
		Sc{d = {N_H_0, N_H_1, N_H_2, N_H_3}},
		Sc{d = {N_H_0 + 1, N_H_1, N_H_2, N_H_3}},
		SC_LAMBDA,
		Sc{d = {2, 1 << 63, 0, 0}},
		Sc{d = {0, 0, 1, 0}},
		Sc{d = {0, 0, 0, 0x8000000000000000}},
		Sc{d = {~u64(0), ~u64(0), 0, 0}},
		Sc{d = {~u64(0), ~u64(0), ~u64(0), 0x7FFFFFFFFFFFFFFF}},
		Sc{d = {0, 1 << 63, 0, 0}},
		Sc{d = {1, 0, 0, 0x7FFFFFFFFFFFFFFF}},
	}
}

@(private)
Ref_Fp :: [4]u64
@(private)
REF_P :: Ref_Fp{0xFFFFFFFEFFFFFC2F, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private)
REF_C :: u64(0x1000003D1)
@(private)
REF_PM2 :: Ref_Fp{0xFFFFFFFEFFFFFC2D, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private)
REF_ONE :: Ref_Fp{1, 0, 0, 0}
@(private)
REF_ZERO :: Ref_Fp{0, 0, 0, 0}

@(private)
Ref_Point :: struct {
	x, y:     Ref_Fp,
	infinity: bool,
}

@(private)
_ref_eq :: proc(a, b: Ref_Fp) -> bool {
	return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3]
}

@(private)
_ref_ge_p :: proc(x: Ref_Fp) -> bool {
	p := REF_P
	for i := 3; i >= 0; i -= 1 {
		if x[i] > p[i] {
			return true
		}
		if x[i] < p[i] {
			return false
		}
	}
	return true
}

@(private)
_ref_sub_p :: proc(x: Ref_Fp) -> Ref_Fp {
	p := REF_P
	res: Ref_Fp
	borrow: u128 = 0
	for i in 0 ..< 4 {
		d := u128(x[i]) - u128(p[i]) - borrow
		res[i] = u64(d)
		borrow = (d >> 64) & 1
	}
	return res
}

@(private)
_ref_add_wrap :: proc(a, b: Ref_Fp) -> Ref_Fp {
	res: Ref_Fp
	carry: u128 = 0
	for i in 0 ..< 4 {
		s := u128(a[i]) + u128(b[i]) + carry
		res[i] = u64(s)
		carry = s >> 64
	}
	return res
}

@(private)
_ref_add :: proc(a, b: Ref_Fp) -> Ref_Fp {
	res: Ref_Fp
	carry: u128 = 0
	for i in 0 ..< 4 {
		s := u128(a[i]) + u128(b[i]) + carry
		res[i] = u64(s)
		carry = s >> 64
	}
	if carry != 0 {
		// 2^256 == C (mod p).
		s := u128(res[0]) + u128(REF_C)
		res[0] = u64(s)
		c := s >> 64
		for i in 1 ..< 4 {
			s = u128(res[i]) + c
			res[i] = u64(s)
			c = s >> 64
		}
	}
	if _ref_ge_p(res) {
		res = _ref_sub_p(res)
	}
	return res
}

@(private)
_ref_sub :: proc(a, b: Ref_Fp) -> Ref_Fp {
	res: Ref_Fp
	borrow: u128 = 0
	for i in 0 ..< 4 {
		d := u128(a[i]) - u128(b[i]) - borrow
		res[i] = u64(d)
		borrow = (d >> 64) & 1
	}
	if borrow != 0 {
		res = _ref_add_wrap(res, REF_P)
	}
	return res
}

@(private)
_ref_mul :: proc(a, b: Ref_Fp) -> Ref_Fp {
	prod: [8]u64
	for i in 0 ..< 4 {
		carry: u128 = 0
		ai := u128(a[i])
		for j in 0 ..< 4 {
			t := ai*u128(b[j]) + u128(prod[i + j]) + carry
			prod[i + j] = u64(t)
			carry = t >> 64
		}
		k := i + 4
		c := u64(carry)
		for c != 0 {
			if k >= 8 {
				panic("reference multiply overflow")
			}
			t := u128(prod[k]) + u128(c)
			prod[k] = u64(t)
			c = u64(t >> 64)
			k += 1
		}
	}

	// Fold the high 256 bits using 2^256 == C (mod p).
	hc: [5]u64
	carry: u128 = 0
	for i in 0 ..< 4 {
		t := u128(prod[4 + i])*u128(REF_C) + carry
		hc[i] = u64(t)
		carry = t >> 64
	}
	hc[4] = u64(carry)
	t: [5]u64
	carry = 0
	for i in 0 ..< 4 {
		s := u128(prod[i]) + u128(hc[i]) + carry
		t[i] = u64(s)
		carry = s >> 64
	}
	t[4] = hc[4] + u64(carry)
	for t[4] != 0 {
		hi := u128(t[4])
		t[4] = 0
		s := hi*u128(REF_C) + u128(t[0])
		t[0] = u64(s)
		carry = s >> 64
		for i in 1 ..< 4 {
			s = u128(t[i]) + carry
			t[i] = u64(s)
			carry = s >> 64
		}
		t[4] = u64(carry)
	}
	res := Ref_Fp{t[0], t[1], t[2], t[3]}
	for _ref_ge_p(res) {
		res = _ref_sub_p(res)
	}
	return res
}

@(private)
_ref_inv :: proc(a: Ref_Fp) -> Ref_Fp {
	if _ref_eq(a, REF_ZERO) {
		return REF_ZERO
	}
	res := REF_ONE
	base := a
	exp := REF_PM2
	for i in 0 ..< 256 {
		if ((exp[i >> 6] >> uint(i & 63)) & 1) != 0 {
			res = _ref_mul(res, base)
		}
		base = _ref_mul(base, base)
	}
	return res
}

@(private)
_ref_from_fe :: proc(a: ^Fe) -> Ref_Fp {
	an := a^
	fe_normalize(&an)
	return Ref_Fp{
		an.n[0] | (an.n[1] << 52),
		(an.n[1] >> 12) | (an.n[2] << 40),
		(an.n[2] >> 24) | (an.n[3] << 28),
		(an.n[3] >> 36) | (an.n[4] << 16),
	}
}

@(private)
_ref_from_ge :: proc(a: ^Ge) -> Ref_Point {
	if a.infinity {
		return Ref_Point{infinity = true}
	}
	return Ref_Point{x = _ref_from_fe(&a.x), y = _ref_from_fe(&a.y)}
}

@(private)
_ref_from_gej :: proc(a: ^Gej) -> Ref_Point {
	if a.infinity {
		return Ref_Point{infinity = true}
	}
	x := _ref_from_fe(&a.x)
	y := _ref_from_fe(&a.y)
	z := _ref_from_fe(&a.z)
	zi := _ref_inv(z)
	zi2 := _ref_mul(zi, zi)
	zi3 := _ref_mul(zi2, zi)
	return Ref_Point{x = _ref_mul(x, zi2), y = _ref_mul(y, zi3)}
}

@(private)
_ref_point_double :: proc(p: Ref_Point) -> Ref_Point {
	if p.infinity || _ref_eq(p.y, REF_ZERO) {
		return Ref_Point{infinity = true}
	}
	x2 := _ref_mul(p.x, p.x)
	num := _ref_add(_ref_add(x2, x2), x2)
	den := _ref_add(p.y, p.y)
	lam := _ref_mul(num, _ref_inv(den))
	x3 := _ref_sub(_ref_sub(_ref_mul(lam, lam), p.x), p.x)
	y3 := _ref_sub(_ref_mul(lam, _ref_sub(p.x, x3)), p.y)
	return Ref_Point{x = x3, y = y3}
}

@(private)
_ref_point_add :: proc(p, q: Ref_Point) -> Ref_Point {
	if p.infinity {
		return q
	}
	if q.infinity {
		return p
	}
	if _ref_eq(p.x, q.x) {
		if _ref_eq(p.y, q.y) {
			return _ref_point_double(p)
		}
		return Ref_Point{infinity = true}
	}
	dx := _ref_sub(q.x, p.x)
	dy := _ref_sub(q.y, p.y)
	lam := _ref_mul(dy, _ref_inv(dx))
	x3 := _ref_sub(_ref_sub(_ref_mul(lam, lam), p.x), q.x)
	y3 := _ref_sub(_ref_mul(lam, _ref_sub(p.x, x3)), p.y)
	return Ref_Point{x = x3, y = y3}
}

@(private)
_ref_point_neg :: proc(p: Ref_Point) -> Ref_Point {
	if p.infinity {
		return p
	}
	return Ref_Point{x = p.x, y = _ref_sub(REF_ZERO, p.y)}
}

@(private)
_ref_scalar_mul :: proc(base: Ref_Point, k: Sc) -> Ref_Point {
	acc := Ref_Point{infinity = true}
	for bit := 255; bit >= 0; bit -= 1 {
		acc = _ref_point_double(acc)
		if ((k.d[bit >> 6] >> uint(bit & 63)) & 1) != 0 {
			acc = _ref_point_add(acc, base)
		}
	}
	return acc
}

@(private)
_ref_point_eq :: proc(a, b: Ref_Point) -> bool {
	if a.infinity != b.infinity {
		return false
	}
	if a.infinity {
		return true
	}
	return _ref_eq(a.x, b.x) && _ref_eq(a.y, b.y)
}

@(private)
_ref_expect_gej :: proc(t: ^testing.T, got: ^Gej, want: Ref_Point, msg: string) {
	gotr := _ref_from_gej(got)
	if !_ref_point_eq(gotr, want) {
		testing.fail_now(t, msg)
	}
}

@(private)
_ref_expect_ge :: proc(t: ^testing.T, got: ^Ge, want: Ref_Point, msg: string) {
	gotr := _ref_from_ge(got)
	if !_ref_point_eq(gotr, want) {
		testing.fail_now(t, msg)
	}
}

@(private)
_ref_expect_inf :: proc(t: ^testing.T, got: ^Gej, msg: string) {
	if !testing.expect(t, gej_is_infinity(got), msg) {
		testing.fail_now(t, msg)
	}
	_ref_expect_gej(t, got, Ref_Point{infinity = true}, msg)
}

@(private)
_test_scalar_mul_ladder :: proc(base: ^Ge, k: Sc) -> Gej {
	acc: Gej
	gej_set_infinity(&acc)
	for bit := 255; bit >= 0; bit -= 1 {
		gej_double_var(&acc, &acc, nil)
		if ((k.d[bit >> 6] >> uint(bit & 63)) & 1) != 0 {
			gej_add_ge(&acc, &acc, base)
		}
	}
	return acc
}

@(private)
_test_small_fe :: proc(v: int) -> Fe {
	f: Fe
	fe_set_int(&f, v)
	return f
}
