// Tests for the 5x52 field arithmetic. Every result is checked against an
// independent 256-bit schoolbook reference implemented in this file.
package nsecp256k1

import "core:testing"
@(private = "file") Ref_U256 :: [4]u64
@(private = "file") REF_M52 :: u64(0xFFFFFFFFFFFFF)
@(private = "file") REF_M48 :: u64(0x0FFFFFFFFFFFF)
@(private = "file") REF_C :: u64(0x1000003D1)
@(private = "file") REF_P :: Ref_U256{0xFFFFFFFEFFFFFC2F, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private = "file") REF_P_MINUS_1 :: Ref_U256{0xFFFFFFFEFFFFFC2E, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private = "file") REF_P_PLUS_1 :: Ref_U256{0xFFFFFFFEFFFFFC30, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private = "file") REF_MAX_U256 :: Ref_U256{0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF}
@(private = "file") REF_ZERO :: Ref_U256{}
@(private = "file") REF_EXP_SQRT :: Ref_U256{0xFFFFFFFFBFFFFF0C, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0x3FFFFFFFFFFFFFFF}
@(private = "file") Rng :: struct {
	state: u64,
}
@(private = "file") rng_next :: proc(rng: ^Rng) -> u64 {
	rng.state += 0x9E3779B97F4A7C15
	z := rng.state
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}
@(private = "file") ref_add_shifted :: proc(acc: ^[8]u64, limb: u64, shift: int) {
	word := shift / 64
	bit := uint(shift % 64)
	lo := limb << bit
	hi: u64 = 0
	if bit != 0 {
		hi = limb >> (64 - bit)
	}
	s := u128(acc[word]) + u128(lo)
	acc[word] = u64(s)
	carry := s >> 64
	t := u128(acc[word + 1]) + u128(hi) + carry
	acc[word + 1] = u64(t)
	carry = t >> 64
	k := word + 2
	for carry != 0 {
		if k >= 8 {
			panic("reference shift overflow")
		}
		u := u128(acc[k]) + carry
		acc[k] = u64(u)
		carry = u >> 64
		k += 1
	}
}
@(private = "file") ref_ge_p :: proc(x: Ref_U256) -> bool {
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
@(private = "file") ref_sub_p_once :: proc(x: Ref_U256) -> Ref_U256 {
	p := REF_P
	res: Ref_U256
	borrow: u128 = 0
	for i in 0 ..< 4 {
		d := u128(x[i]) - u128(p[i]) - borrow
		res[i] = u64(d)
		borrow = (d >> 64) & 1
	}
	return res
}
@(private = "file") ref_reduce :: proc(wide: [8]u64) -> Ref_U256 {
	hi := Ref_U256{wide[4], wide[5], wide[6], wide[7]}
	r: [5]u64
	carry: u128 = 0
	for i in 0 ..< 4 {
		t := u128(hi[i]) * u128(REF_C) + carry
		r[i] = u64(t)
		carry = t >> 64
	}
	r[4] = u64(carry)
	carry = 0
	for i in 0 ..< 4 {
		t := u128(r[i]) + u128(wide[i]) + carry
		r[i] = u64(t)
		carry = t >> 64
	}
	r[4] += u64(carry)
	for r[4] != 0 {
		top := r[4]
		r[4] = 0
		t := u128(r[0]) + u128(top) * u128(REF_C)
		r[0] = u64(t)
		carry = t >> 64
		for i in 1 ..< 5 {
			t = u128(r[i]) + carry
			r[i] = u64(t)
			carry = t >> 64
		}
		if carry != 0 {
			panic("reference fold overflow")
		}
	}
	res := Ref_U256{r[0], r[1], r[2], r[3]}
	for ref_ge_p(res) {
		res = ref_sub_p_once(res)
	}
	return res
}
@(private = "file") ref_mul_wide :: proc(a: Ref_U256, b: Ref_U256) -> [8]u64 {
	p := [8]u64{}
	for i in 0 ..< 4 {
		carry: u128 = 0
		for j in 0 ..< 4 {
			t := u128(a[i]) * u128(b[j]) + u128(p[i + j]) + carry
			p[i + j] = u64(t)
			carry = t >> 64
		}
		p[i + 4] = u64(carry)
	}
	return p
}
@(private = "file") ref_mod_mul :: proc(a: Ref_U256, b: Ref_U256) -> Ref_U256 {
	return ref_reduce(ref_mul_wide(a, b))
}
@(private = "file") ref_mod_sqr :: proc(a: Ref_U256) -> Ref_U256 {
	return ref_mod_mul(a, a)
}
@(private = "file") ref_mod_add :: proc(a: Ref_U256, b: Ref_U256) -> Ref_U256 {
	wide := [8]u64{}
	carry: u128 = 0
	for i in 0 ..< 4 {
		t := u128(a[i]) + u128(b[i]) + carry
		wide[i] = u64(t)
		carry = t >> 64
	}
	wide[4] = u64(carry)
	return ref_reduce(wide)
}
@(private = "file") ref_mod_sub :: proc(a: Ref_U256, b: Ref_U256) -> Ref_U256 {
	p := REF_P
	res: Ref_U256
	borrow: u128 = 0
	for i in 0 ..< 4 {
		d := u128(a[i]) - u128(b[i]) - borrow
		res[i] = u64(d)
		borrow = (d >> 64) & 1
	}
	if borrow != 0 {
		carry: u128 = 0
		for i in 0 ..< 4 {
			t := u128(res[i]) + u128(p[i]) + carry
			res[i] = u64(t)
			carry = t >> 64
		}
	}
	return res
}
@(private = "file") ref_mod_neg :: proc(a: Ref_U256) -> Ref_U256 {
	zero := Ref_U256{}
	return ref_mod_sub(zero, a)
}
@(private = "file") ref_mod_half :: proc(a: Ref_U256) -> Ref_U256 {
	p := REF_P
	res: Ref_U256
	if (a[0] & 1) == 0 {
		for i := 3; i >= 0; i -= 1 {
			high: u64 = 0
			if i < 3 {
				high = (a[i + 1] & 1) << 63
			}
			res[i] = (a[i] >> 1) | high
		}
		return res
	}
	sum: [5]u64
	carry: u128 = 0
	for i in 0 ..< 4 {
		t := u128(a[i]) + u128(p[i]) + carry
		sum[i] = u64(t)
		carry = t >> 64
	}
	sum[4] = u64(carry)
	for i := 3; i >= 0; i -= 1 {
		res[i] = (sum[i] >> 1) | ((sum[i + 1] & 1) << 63)
	}
	return res
}
@(private = "file") ref_fe_from_u256 :: proc(v: Ref_U256) -> Fe {
	f: Fe
	f.n[0] = v[0] & REF_M52
	f.n[1] = ((v[0] >> 52) | (v[1] << 12)) & REF_M52
	f.n[2] = ((v[1] >> 40) | (v[2] << 24)) & REF_M52
	f.n[3] = ((v[2] >> 28) | (v[3] << 36)) & REF_M52
	f.n[4] = v[3] >> 16
	return f
}
@(private = "file") ref_mod_fe :: proc(a: Fe) -> Ref_U256 {
	acc := [8]u64{}
	shifts := [5]int{0, 52, 104, 156, 208}
	for i in 0 ..< 5 {
		ref_add_shifted(&acc, a.n[i], shifts[i])
	}
	return ref_reduce(acc)
}
@(private = "file") ref_from_bytes_be :: proc(b: [32]u8) -> Ref_U256 {
	v: Ref_U256
	for wi in 0 ..< 4 {
		w := u64(0)
		for bi in 0 ..< 8 {
			w = (w << 8) | u64(b[wi * 8 + bi])
		}
		v[3 - wi] = w
	}
	return v
}
@(private = "file") ref_to_bytes_be :: proc(v: Ref_U256) -> [32]u8 {
	out: [32]u8
	words := Ref_U256{v[3], v[2], v[1], v[0]}
	for wi in 0 ..< 4 {
		w := words[wi]
		for bi in 0 ..< 8 {
			out[wi * 8 + bi] = u8(w >> uint(56 - 8 * bi))
		}
	}
	return out
}
@(private = "file") ref_mod_pow :: proc(base: Ref_U256, exp: Ref_U256) -> Ref_U256 {
	acc := Ref_U256{1, 0, 0, 0}
	b := base
	for limb in 0 ..< 4 {
		e := exp[limb]
		for bit in 0 ..< 64 {
			if ((e >> uint(bit)) & 1) != 0 {
				acc = ref_mod_mul(acc, b)
			}
			b = ref_mod_sqr(b)
		}
	}
	return acc
}
@(private = "file") ref_random_mod_p :: proc(rng: ^Rng) -> Ref_U256 {
	bytes: [32]u8
	for i in 0 ..< 32 {
		bytes[i] = u8(rng_next(rng))
	}
	v := ref_from_bytes_be(bytes)
	if ref_ge_p(v) {
		v = ref_sub_p_once(v)
	}
	return v
}
@(private = "file") check_value :: proc(t: ^testing.T, got: Fe, want: Ref_U256, label: string) -> bool {
	got_val := ref_mod_fe(got)
	if got_val != want {
		testing.expectf(t, false, "%s: got %v want %v", label, got_val, want)
		return false
	}
	return true
}
@(private = "file") check_canonical :: proc(t: ^testing.T, got: Fe, want: Ref_U256, label: string) -> bool {
	want_fe := ref_fe_from_u256(want)
	if got.n != want_fe.n {
		testing.expectf(t, false, "%s: got limbs %v want %v", label, got.n, want_fe.n)
		return false
	}
	return true
}
@(private = "file") rand_fe_mag :: proc(rng: ^Rng, m: int) -> Fe {
	f: Fe
	if m == 0 {
		return f
	}
	lo_bound := 2 * u64(m) * REF_M52
	hi_bound := 2 * u64(m) * REF_M48
	for i in 0 ..< 4 {
		f.n[i] = rng_next(rng) % (lo_bound + 1)
	}
	f.n[4] = rng_next(rng) % (hi_bound + 1)
	return f
}
@(private = "file") rand_scaled_fe :: proc(rng: ^Rng) -> Fe {
	bytes: [32]u8
	for i in 0 ..< 32 {
		bytes[i] = u8(rng_next(rng))
	}
	f: Fe
	fe_set_b32_mod(&f, &bytes)
	k := 1 + int(rng_next(rng) % 8)
	fe_mul_int(&f, k)
	return f
}
@(private = "file") magnitude1_ok :: proc(f: Fe) -> bool {
	return f.n[0] <= 2 * REF_M52 && f.n[1] <= 2 * REF_M52 && f.n[2] <= 2 * REF_M52 && f.n[3] <= 2 * REF_M52 && f.n[4] <= 2 * REF_M48
}

@(private = "file") make_edges :: proc(edges: ^[11]Fe) {
	edges[0] = Fe{}
	edges[1] = Fe{{1, 0, 0, 0, 0}}
	edges[2] = ref_fe_from_u256(REF_P_MINUS_1)
	edges[3] = ref_fe_from_u256(REF_P)
	edges[4] = ref_fe_from_u256(REF_P_PLUS_1)
	edges[5] = ref_fe_from_u256(REF_MAX_U256)
	edges[6] = Fe{{REF_M52, REF_M52, REF_M52, REF_M52, REF_M52}}
	fe_get_bounds(&edges[7], 1)
	fe_get_bounds(&edges[8], 8)
	edges[9] = Fe{{REF_M52, REF_M52, REF_M52, REF_M52, REF_M48}}
	edges[10] = ref_fe_from_u256(Ref_U256{2, 0, 0, 0})
}

@(test) test_reference_sanity :: proc(t: ^testing.T) {
	max := REF_MAX_U256
	one := Ref_U256{1, 0, 0, 0}
	testing.expect(t, ref_mod_mul(REF_P_MINUS_1, REF_P_MINUS_1) == one)
	testing.expect(t, ref_mod_mul(REF_P, REF_P) == REF_ZERO)
	testing.expect(t, ref_mod_add(REF_P_MINUS_1, one) == REF_ZERO)
	testing.expect(t, ref_mod_half(one) == Ref_U256{0xFFFFFFFF7FFFFE18, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0x7FFFFFFFFFFFFFFF})
	testing.expect(t, ref_mod_mul(REF_MAX_U256, REF_MAX_U256) == Ref_U256{0x7A0000E8900, 1, 0, 0})
	testing.expect(t, ref_reduce(ref_mul_wide(REF_MAX_U256, REF_MAX_U256)) == ref_mod_mul(REF_MAX_U256, REF_MAX_U256))
	testing.expect(t, ref_mod_sub(REF_ZERO, one) == REF_P_MINUS_1)
	testing.expect(t, ref_fe_from_u256(max).n == ref_fe_from_u256(REF_MAX_U256).n)
}

@(test) test_edges_and_conversions :: proc(t: ^testing.T) {
	edges: [11]Fe
	make_edges(&edges)
	// set_int / add_int / mul_int / add / clear
	f: Fe
	fe_set_int(&f, 0)
	testing.expect(t, fe_is_zero(&f))
	testing.expect(t, !fe_is_odd(&f))
	fe_set_int(&f, 0x7FFF)
	testing.expect(t, !fe_is_zero(&f))
	testing.expect(t, fe_is_odd(&f))
	testing.expect(t, check_value(t, f, Ref_U256{0x7FFF, 0, 0, 0}, "set_int"))
	fe_set_int(&f, 5)
	fe_add_int(&f, 7)
	testing.expect(t, check_value(t, f, Ref_U256{12, 0, 0, 0}, "add_int"))
	fe_mul_int(&f, 3)
	testing.expect(t, check_value(t, f, Ref_U256{36, 0, 0, 0}, "mul_int"))
	g := Fe{{7, 0, 0, 0, 0}}
	fe_add(&f, &g)
	testing.expect(t, check_value(t, f, Ref_U256{43, 0, 0, 0}, "add"))
	// clear wipes every limb
	fill := Fe{{1, 2, 3, 4, 5}}
	fe_clear(&fill)
	testing.expect(t, fill.n == Fe{}.n)
	// negate; m is at least the input magnitude for each edge.
	edge_m := [11]int{1, 1, 1, 1, 1, 1, 16, 1, 8, 1, 1}
	for ei in 0 ..< len(edges) {
		e := edges[ei]
		want := ref_mod_fe(e)
		neg: Fe
		fe_negate(&neg, &e, edge_m[ei])
		if !check_value(t, neg, ref_mod_neg(want), "negate") {
			return
		}
	}
	// get_bounds limits
	for m in (0 ..= 32) {
		gb: Fe
		fe_get_bounds(&gb, m)
		factor := u64(m)
		expect := Fe{{REF_M52 * 2 * factor, REF_M52 * 2 * factor, REF_M52 * 2 * factor, REF_M52 * 2 * factor, REF_M48 * 2 * factor}}
		if gb.n != expect.n {
			testing.expectf(t, false, "get_bounds m=%d: got %v want %v", m, gb.n, expect.n)
			return
		}
		if !check_value(t, gb, ref_mod_fe(expect), "get_bounds") {
			return
		}
	}
	// half in place, including unnormalized inputs
	for ei in 0 ..< len(edges) {
		e := edges[ei]
		want := ref_mod_half(ref_mod_fe(e))
		h := e
		fe_half(&h)
		if !check_value(t, h, want, "half edge") {
			return
		}
	}
	rng := Rng{state = 0x1234_5678_9ABC_DEF0}
	for i in 0 ..< 2000 {
		m := int(rng_next(&rng) % 32)
		x := rand_fe_mag(&rng, m)
		want := ref_mod_half(ref_mod_fe(x))
		fe_half(&x)
		if !check_value(t, x, want, "half random") {
			testing.expectf(t, false, "half random case %d m=%d", i, m)
			return
		}
	}
	// to_storage / from_storage / storage_cmov
	for ei in 0 ..< len(edges) {
		e := edges[ei]
		norm := e
		fe_normalize(&norm)
		v := ref_mod_fe(norm)
		storage: Fe_Storage
		fe_to_storage(&storage, &norm)
		if storage.n != v {
			testing.expectf(t, false, "to_storage: got %v want %v", storage.n, v)
			return
		}
		back: Fe
		fe_from_storage(&back, &storage)
		if back.n != ref_fe_from_u256(v).n {
			testing.expectf(t, false, "from_storage: got %v want %v", back.n, ref_fe_from_u256(v).n)
			return
		}
	}
	for _ in 0 ..< 1000 {
		v := ref_random_mod_p(&rng)
		storage := Fe_Storage{v}
		back: Fe
		fe_from_storage(&back, &storage)
		if !check_canonical(t, back, v, "from_storage random") {
			return
		}
		rt: Fe_Storage
		fe_to_storage(&rt, &back)
		testing.expect(t, rt.n == v)
	}
	// cmov and storage_cmov
	for flag in 0 ..= 1 {
		r := Fe{{1, 2, 3, 4, 5}}
		a := Fe{{10, 20, 30, 40, 50}}
		want := Fe{{1, 2, 3, 4, 5}}
		if flag == 1 {
			want = a
		}
		fe_cmov(&r, &a, flag)
		testing.expect(t, r.n == want.n)
		sr := Fe_Storage{{1, 2, 3, 4}}
		sa := Fe_Storage{{10, 20, 30, 40}}
		swant := Fe_Storage{{1, 2, 3, 4}}
		if flag == 1 {
			swant = sa
		}
		fe_storage_cmov(&sr, &sa, flag)
		testing.expect(t, sr.n == swant.n)
	}
	// b32 conversions and limit check
	raw_edges := [6]Ref_U256{
		{},
		{1, 0, 0, 0},
		REF_P_MINUS_1,
		REF_P,
		REF_P_PLUS_1,
		REF_MAX_U256,
	}
	for v in raw_edges {
		bytes := ref_to_bytes_be(v)
		parsed: Fe
		fe_set_b32_mod(&parsed, &bytes)
		want_val := ref_reduce([8]u64{v[0], v[1], v[2], v[3], 0, 0, 0, 0})
		if !check_value(t, parsed, want_val, "set_b32_mod edge") {
			return
		}
		fe_normalize(&parsed)
		if !check_canonical(t, parsed, want_val, "set_b32_mod normalized") {
			return
		}
		out: [32]u8
		fe_get_b32(&out, &parsed)
		testing.expect(t, out == ref_to_bytes_be(want_val))
		limited: Fe
		ok := fe_set_b32_limit(&limited, &bytes)
		want_ok := !ref_ge_p(v)
		if ok != want_ok {
			testing.expectf(t, false, "set_b32_limit: got %v want %v", ok, want_ok)
			return
		}
		if ok && !check_canonical(t, limited, v, "set_b32_limit") {
			return
		}
	}
	for i in 0 ..< 1000 {
		bytes: [32]u8
		for j in 0 ..< 32 {
			bytes[j] = u8(rng_next(&rng))
		}
		v := ref_from_bytes_be(bytes)
		limited: Fe
		ok := fe_set_b32_limit(&limited, &bytes)
		if ok != !ref_ge_p(v) {
			testing.expectf(t, false, "set_b32_limit random %d mismatch", i)
			return
		}
		if ok && !check_canonical(t, limited, v, "set_b32_limit random") {
			return
		}
		parsed: Fe
		fe_set_b32_mod(&parsed, &bytes)
		fe_normalize(&parsed)
		want := ref_reduce([8]u64{v[0], v[1], v[2], v[3], 0, 0, 0, 0})
		if !check_canonical(t, parsed, want, "set_b32_mod random") {
			return
		}
		out: [32]u8
		fe_get_b32(&out, &parsed)
		if out != ref_to_bytes_be(want) {
			testing.expectf(t, false, "get_b32 random %d mismatch", i)
			return
		}
	}
}

@(test) test_normalize_and_predicates :: proc(t: ^testing.T) {
	edges: [11]Fe
	make_edges(&edges)
	rng := Rng{state = 0xDEADBEEFCAFEBABE}
	for ei in 0 ..< len(edges) {
		e := edges[ei]
		want := ref_mod_fe(e)
		nf := e
		fe_normalize(&nf)
		if !check_canonical(t, nf, want, "normalize edge") {
			return
		}
		vf := e
		fe_normalize_var(&vf)
		if !check_canonical(t, vf, want, "normalize_var edge") {
			return
		}
		wf := e
		fe_normalize_weak(&wf)
		if !check_value(t, wf, want, "normalize_weak edge") {
			return
		}
		fe_normalize(&wf)
		if !check_canonical(t, wf, want, "normalize_weak then normalize") {
			return
		}
		expect_zero := want == REF_ZERO
		if fe_normalizes_to_zero(&e) != expect_zero {
			testing.expectf(t, false, "normalizes_to_zero edge mismatch")
			return
		}
		if fe_normalizes_to_zero_var(&e) != expect_zero {
			testing.expectf(t, false, "normalizes_to_zero_var edge mismatch")
			return
		}
		nb := e
		fe_normalize(&nb)
		if fe_is_zero(&nb) != expect_zero {
			testing.expectf(t, false, "is_zero edge mismatch")
			return
		}
		if fe_is_odd(&nb) != ((want[0] & 1) != 0) {
			testing.expectf(t, false, "is_odd edge mismatch")
			return
		}
	}
	for i in 0 ..< 5000 {
		m := int(rng_next(&rng) % 33)
		x := rand_fe_mag(&rng, m)
		want := ref_mod_fe(x)
		nf := x
		fe_normalize(&nf)
		if !check_canonical(t, nf, want, "normalize random") {
			testing.expectf(t, false, "normalize random case %d m=%d", i, m)
			return
		}
		vf := x
		fe_normalize_var(&vf)
		if !check_canonical(t, vf, want, "normalize_var random") {
			testing.expectf(t, false, "normalize_var random case %d m=%d", i, m)
			return
		}
		wf := x
		fe_normalize_weak(&wf)
		if !check_value(t, wf, want, "normalize_weak random") || !magnitude1_ok(wf) {
			testing.expectf(t, false, "normalize_weak random case %d m=%d", i, m)
			return
		}
		fe_normalize(&wf)
		if !check_canonical(t, wf, want, "normalize_weak normalize random") {
			return
		}
		expect_zero := want == REF_ZERO
		if fe_normalizes_to_zero(&x) != expect_zero || fe_normalizes_to_zero_var(&x) != expect_zero {
			testing.expectf(t, false, "normalizes_to_zero random case %d m=%d", i, m)
			return
		}
	}
	// equal, cmp_var, is_zero and is_odd on normalized values
	for ei in 0 ..< len(edges) {
		e := edges[ei]
		a := e
		fe_normalize(&a)
		b := e
		fe_normalize(&b)
		testing.expect(t, fe_equal(&a, &b))
	}
	eq_a := ref_fe_from_u256(REF_ZERO)
	eq_b := ref_fe_from_u256(REF_P)
	testing.expect(t, fe_equal(&eq_a, &eq_b))
	testing.expect(t, !fe_equal(&edges[1], &edges[2]))
	testing.expect(t, fe_equal(&edges[1], &edges[1]))
	gt := Fe{{2, 0, 0, 0, 0}}
	lt := Fe{{1, 0, 0, 0, 0}}
	testing.expect_value(t, fe_cmp_var(&gt, &lt), 1)
	testing.expect_value(t, fe_cmp_var(&lt, &gt), -1)
	testing.expect_value(t, fe_cmp_var(&lt, &lt), 0)
	for _ in 0 ..< 2000 {
		va := ref_random_mod_p(&rng)
		vb := ref_random_mod_p(&rng)
		fa := ref_fe_from_u256(va)
		fb := ref_fe_from_u256(vb)
		got := fe_cmp_var(&fa, &fb)
		want := 0
		if va != vb {
			for i := 3; i >= 0; i -= 1 {
				if va[i] > vb[i] {
					want = 1
					break
				}
				if va[i] < vb[i] {
					want = -1
					break
				}
			}
		}
		if got != want {
			testing.expectf(t, false, "cmp_var random mismatch: got %d want %d", got, want)
			return
		}
	}
}

@(test) test_mul_sqr_edges :: proc(t: ^testing.T) {
	edges: [11]Fe
	make_edges(&edges)
	for i in 0 ..< len(edges) {
		a := edges[i]
		ra := ref_mod_fe(a)
		sq_want := ref_mod_sqr(ra)
		sq: Fe
		fe_sqr(&sq, &a)
		if !check_value(t, sq, sq_want, "sqr edge") || !magnitude1_ok(sq) {
			testing.expectf(t, false, "sqr edge i=%d", i)
			return
		}
		sa := a
		fe_sqr(&sa, &sa)
		if sa.n != sq.n {
			testing.expectf(t, false, "sqr alias edge i=%d", i)
			return
		}
		for j in 0 ..< len(edges) {
			b := edges[j]
			rb := ref_mod_fe(b)
			mul_want := ref_mod_mul(ra, rb)
			out: Fe
			fe_mul(&out, &a, &b)
			if !check_value(t, out, mul_want, "mul edge") || !magnitude1_ok(out) {
				testing.expectf(t, false, "mul edge i=%d j=%d", i, j)
				return
			}
			ma := a
			fe_mul(&ma, &ma, &b)
			if ma.n != out.n {
				testing.expectf(t, false, "mul alias edge i=%d j=%d", i, j)
				return
			}
		}
	}
	// mul_int on a magnitude-8 input with a=1 stays valid and unchanged.
	x := edges[8]
	fe_mul_int(&x, 1)
	if x.n != edges[8].n {
		testing.expectf(t, false, "mul_int by 1 changed representation")
	}
}

@(test) test_random_mul_sqr :: proc(t: ^testing.T) {
	rng := Rng{state = 0x0123456789ABCDEF ~ u64(t.seed)}
	for iter in 0 ..< 100_000 {
		a: Fe
		b: Fe
		if (rng_next(&rng) & 1) == 0 {
			a = rand_scaled_fe(&rng)
		} else {
			m := 1 + int(rng_next(&rng) % 8)
			a = rand_fe_mag(&rng, m)
		}
		if (rng_next(&rng) & 1) == 0 {
			b = rand_scaled_fe(&rng)
		} else {
			m := 1 + int(rng_next(&rng) % 8)
			b = rand_fe_mag(&rng, m)
		}
		ra := ref_mod_fe(a)
		rb := ref_mod_fe(b)
		mul_want := ref_mod_mul(ra, rb)
		sqr_want := ref_mod_sqr(ra)
		out: Fe
		fe_mul(&out, &a, &b)
		if ref_mod_fe(out) != mul_want || !magnitude1_ok(out) {
			testing.expectf(t, false, "random mul mismatch at iter %d", iter)
			return
		}
		ma := a
		fe_mul(&ma, &ma, &b)
		if ma.n != out.n {
			testing.expectf(t, false, "random mul alias mismatch at iter %d", iter)
			return
		}
		sq: Fe
		fe_sqr(&sq, &a)
		if ref_mod_fe(sq) != sqr_want || !magnitude1_ok(sq) {
			testing.expectf(t, false, "random sqr mismatch at iter %d", iter)
			return
		}
		sa := a
		fe_sqr(&sa, &sa)
		if sa.n != sq.n {
			testing.expectf(t, false, "random sqr alias mismatch at iter %d", iter)
			return
		}
	}
}
@(private = "file") check_sqrt_case :: proc(t: ^testing.T, a_val: Ref_U256, label: string) -> bool {
	a_fe := ref_fe_from_u256(a_val)
	want_root := ref_mod_pow(a_val, REF_EXP_SQRT)
	want_square := ref_mod_sqr(want_root) == a_val
	root: Fe
	got := fe_sqrt(&root, &a_fe)
	if got != want_square {
		testing.expectf(t, false, "%s: fe_sqrt returned %v want %v", label, got, want_square)
		return false
	}
	if !check_value(t, root, want_root, label) {
		return false
	}
	return true
}

@(test) test_sqrt_squares_and_nonsquares :: proc(t: ^testing.T) {
	if !check_sqrt_case(t, REF_ZERO, "sqrt zero") {
		return
	}
	if !check_sqrt_case(t, Ref_U256{1, 0, 0, 0}, "sqrt one") {
		return
	}
	if !check_sqrt_case(t, REF_P_MINUS_1, "sqrt minus one") {
		return
	}
	rng := Rng{state = 0xCAFEBABE12345678}
	for i in 0 ..< 256 {
		x := ref_random_mod_p(&rng)
		a_val := ref_mod_sqr(x)
		if !check_sqrt_case(t, a_val, "sqrt square") {
			testing.expectf(t, false, "sqrt square case %d", i)
			return
		}
	}
	for i in 0 ..< 256 {
		x := ref_random_mod_p(&rng)
		if x == REF_ZERO {
			x = Ref_U256{1, 0, 0, 0}
		}
		// -x^2 is a non-square because -1 is a non-square for p == 3 mod 4.
		a_val := ref_mod_neg(ref_mod_sqr(x))
		if !check_sqrt_case(t, a_val, "sqrt nonsquare") {
			testing.expectf(t, false, "sqrt nonsquare case %d", i)
			return
		}
	}
}
