package nsecp256k1

import "base:intrinsics"

// Signed 62-bit limb integer: sum(v[i] * 2^(62*i), i=0..4).
Modinv64_Signed62 :: struct {
	v: [5]i64,
}

// Modulus in signed62 notation plus modulus^{-1} mod 2^62.
Modinv64_Modinfo :: struct {
	modulus:      Modinv64_Signed62,
	modulus_inv62: u64,
}

// Transition matrix [[u, v], [q, r]] scaled by 2^62.
Modinv64_Trans2x2 :: struct {
	u: i64,
	v: i64,
	q: i64,
	r: i64,
}

MODINV_M62 :: i64(0x3FFFFFFFFFFFFFFF)

// Take input in (-2*modulus, modulus), optionally negate (sign < 0), output in [0, modulus).
modinv64_normalize_62 :: proc "contextless" (r: ^Modinv64_Signed62, sign: i64, modinfo: ^Modinv64_Modinfo) #no_bounds_check {
	// Fixed indices 0..4 of r.v[5] and modinfo.modulus.v[5].
	r0 := r.v[0]
	r1 := r.v[1]
	r2 := r.v[2]
	r3 := r.v[3]
	r4 := r.v[4]
	lm0 := modinfo.modulus.v[0]
	lm1 := modinfo.modulus.v[1]
	lm2 := modinfo.modulus.v[2]
	lm3 := modinfo.modulus.v[3]
	lm4 := modinfo.modulus.v[4]

	cond_add := _sc_volatile_i64(r4 >> 63)
	r0 += lm0 & cond_add
	r1 += lm1 & cond_add
	r2 += lm2 & cond_add
	r3 += lm3 & cond_add
	r4 += lm4 & cond_add

	cond_negate := _sc_volatile_i64(sign >> 63)
	r0 = (r0 ~ cond_negate) - cond_negate
	r1 = (r1 ~ cond_negate) - cond_negate
	r2 = (r2 ~ cond_negate) - cond_negate
	r3 = (r3 ~ cond_negate) - cond_negate
	r4 = (r4 ~ cond_negate) - cond_negate

	// Propagate top bits back into (-2^62, 2^62) limbs.
	r1 += r0 >> 62
	r0 &= MODINV_M62
	r2 += r1 >> 62
	r1 &= MODINV_M62
	r3 += r2 >> 62
	r2 &= MODINV_M62
	r4 += r3 >> 62
	r3 &= MODINV_M62

	cond_add = _sc_volatile_i64(r4 >> 63)
	r0 += lm0 & cond_add
	r1 += lm1 & cond_add
	r2 += lm2 & cond_add
	r3 += lm3 & cond_add
	r4 += lm4 & cond_add

	r1 += r0 >> 62
	r0 &= MODINV_M62
	r2 += r1 >> 62
	r1 &= MODINV_M62
	r3 += r2 >> 62
	r2 &= MODINV_M62
	r4 += r3 >> 62
	r3 &= MODINV_M62

	r.v[0] = r0
	r.v[1] = r1
	r.v[2] = r2
	r.v[3] = r3
	r.v[4] = r4
}

// Compute transition matrix and zeta for 59 constant-time divsteps.
modinv64_divsteps_59 :: proc "contextless" (zeta_in: i64, f0, g0: u64, t: ^Modinv64_Trans2x2) -> i64 {
	// Matrix starts as 8*identity because the result is scaled by 2^62.
	u: u64 = 8
	v: u64 = 0
	q: u64 = 0
	r: u64 = 8
	f := f0
	g := g0
	zeta := zeta_in
	for _ in 3 ..< 62 {
		// Volatile reads keep the compiler from turning the masks into branches.
		mask1 := u64(_sc_volatile_i64(zeta >> 63))
		mask2 := u64(0) - u64(_sc_volatile_i64(i64(g & 1)))
		x := (f ~ mask1) - mask1
		y := (u ~ mask1) - mask1
		z := (v ~ mask1) - mask1
		g += x & mask2
		q += y & mask2
		r += z & mask2
		mask1 &= mask2
		zeta = i64((u64(zeta) ~ mask1) - 1)
		f += g & mask1
		u += q & mask1
		v += r & mask1
		g >>= 1
		u <<= 1
		v <<= 1
	}
	t.u = i64(u)
	t.v = i64(v)
	t.q = i64(q)
	t.r = i64(r)
	return zeta
}

// Compute transition matrix and eta for 62 variable-time divsteps (eta = -delta).
modinv64_divsteps_62_var :: proc "contextless" (eta_in: i64, f0, g0: u64, t: ^Modinv64_Trans2x2) -> i64 {
	u: u64 = 1
	v: u64 = 0
	q: u64 = 0
	r: u64 = 1
	f := f0
	g := g0
	eta := eta_in
	i := 62
	for {
		// Sentinel bit limits the trailing-zero count to at most i.
		zeros := int(intrinsics.count_trailing_zeros(g | ((~u64(0)) << uint(i))))
		g >>= uint(zeros)
		u <<= uint(zeros)
		v <<= uint(zeros)
		eta -= i64(zeros)
		i -= zeros
		if i == 0 {
			break
		}
		limit: int
		m: u64
		w: u64
		if eta < 0 {
			eta = -eta
			tmp := f
			f = g
			g = u64(0) - tmp
			tmp = u
			u = q
			q = u64(0) - tmp
			tmp = v
			v = r
			r = u64(0) - tmp
			limit = i
			if int(eta) + 1 < limit {
				limit = int(eta) + 1
			}
			m = ((~u64(0)) >> uint(64 - limit)) & 63
			w = ((f * g) * (f * f - 2)) & m
		} else {
			limit = i
			if int(eta) + 1 < limit {
				limit = int(eta) + 1
			}
			m = ((~u64(0)) >> uint(64 - limit)) & 15
			w = f + (((f + 1) & 4) << 1)
			w = ((u64(0) - w) * g) & m
		}
		g += f * w
		q += u * w
		r += v * w
	}
	t.u = i64(u)
	t.v = i64(v)
	t.q = i64(q)
	t.r = i64(r)
	return eta
}

// Compute (t / 2^62) * [d, e] mod modulus; limbs stay in (-2^62, 2^62).
modinv64_update_de_62 :: proc "contextless" (d, e: ^Modinv64_Signed62, t: ^Modinv64_Trans2x2, modinfo: ^Modinv64_Modinfo) #no_bounds_check {
	// Fixed indices 0..4 of d.v, e.v and modulus.v.
	d0 := d.v[0]
	d1 := d.v[1]
	d2 := d.v[2]
	d3 := d.v[3]
	d4 := d.v[4]
	e0 := e.v[0]
	e1 := e.v[1]
	e2 := e.v[2]
	e3 := e.v[3]
	e4 := e.v[4]
	u := t.u
	v := t.v
	q := t.q
	r := t.r

	sd := d4 >> 63
	se := e4 >> 63
	md := (u & sd) + (v & se)
	me := (q & sd) + (r & se)

	cd := i128(u) * i128(d0) + i128(v) * i128(e0)
	ce := i128(q) * i128(d0) + i128(r) * i128(e0)
	md = i64(u64(md) - ((modinfo.modulus_inv62 * u64(cd) + u64(md)) & SC_M62))
	me = i64(u64(me) - ((modinfo.modulus_inv62 * u64(ce) + u64(me)) & SC_M62))
	cd += i128(modinfo.modulus.v[0]) * i128(md)
	ce += i128(modinfo.modulus.v[0]) * i128(me)
	cd >>= 62
	ce >>= 62

	cd += i128(u) * i128(d1) + i128(v) * i128(e1)
	ce += i128(q) * i128(d1) + i128(r) * i128(e1)
	if modinfo.modulus.v[1] != 0 {
		cd += i128(modinfo.modulus.v[1]) * i128(md)
		ce += i128(modinfo.modulus.v[1]) * i128(me)
	}
	d.v[0] = i64(u64(cd) & SC_M62)
	cd >>= 62
	e.v[0] = i64(u64(ce) & SC_M62)
	ce >>= 62

	cd += i128(u) * i128(d2) + i128(v) * i128(e2)
	ce += i128(q) * i128(d2) + i128(r) * i128(e2)
	if modinfo.modulus.v[2] != 0 {
		cd += i128(modinfo.modulus.v[2]) * i128(md)
		ce += i128(modinfo.modulus.v[2]) * i128(me)
	}
	d.v[1] = i64(u64(cd) & SC_M62)
	cd >>= 62
	e.v[1] = i64(u64(ce) & SC_M62)
	ce >>= 62

	cd += i128(u) * i128(d3) + i128(v) * i128(e3)
	ce += i128(q) * i128(d3) + i128(r) * i128(e3)
	if modinfo.modulus.v[3] != 0 {
		cd += i128(modinfo.modulus.v[3]) * i128(md)
		ce += i128(modinfo.modulus.v[3]) * i128(me)
	}
	d.v[2] = i64(u64(cd) & SC_M62)
	cd >>= 62
	e.v[2] = i64(u64(ce) & SC_M62)
	ce >>= 62

	cd += i128(u) * i128(d4) + i128(v) * i128(e4)
	ce += i128(q) * i128(d4) + i128(r) * i128(e4)
	cd += i128(modinfo.modulus.v[4]) * i128(md)
	ce += i128(modinfo.modulus.v[4]) * i128(me)
	d.v[3] = i64(u64(cd) & SC_M62)
	cd >>= 62
	e.v[3] = i64(u64(ce) & SC_M62)
	ce >>= 62

	d.v[4] = i64(cd)
	e.v[4] = i64(ce)
}

// Compute (t / 2^62) * [f, g] for fixed 5-limb f and g.
modinv64_update_fg_62 :: proc "contextless" (f, g: ^Modinv64_Signed62, t: ^Modinv64_Trans2x2) #no_bounds_check {
	// Fixed indices 0..4 of f.v and g.v.
	f0 := f.v[0]
	f1 := f.v[1]
	f2 := f.v[2]
	f3 := f.v[3]
	f4 := f.v[4]
	g0 := g.v[0]
	g1 := g.v[1]
	g2 := g.v[2]
	g3 := g.v[3]
	g4 := g.v[4]
	u := t.u
	v := t.v
	q := t.q
	r := t.r

	cf := i128(u) * i128(f0) + i128(v) * i128(g0)
	cg := i128(q) * i128(f0) + i128(r) * i128(g0)
	cf >>= 62
	cg >>= 62

	cf += i128(u) * i128(f1) + i128(v) * i128(g1)
	cg += i128(q) * i128(f1) + i128(r) * i128(g1)
	f.v[0] = i64(u64(cf) & SC_M62)
	cf >>= 62
	g.v[0] = i64(u64(cg) & SC_M62)
	cg >>= 62

	cf += i128(u) * i128(f2) + i128(v) * i128(g2)
	cg += i128(q) * i128(f2) + i128(r) * i128(g2)
	f.v[1] = i64(u64(cf) & SC_M62)
	cf >>= 62
	g.v[1] = i64(u64(cg) & SC_M62)
	cg >>= 62

	cf += i128(u) * i128(f3) + i128(v) * i128(g3)
	cg += i128(q) * i128(f3) + i128(r) * i128(g3)
	f.v[2] = i64(u64(cf) & SC_M62)
	cf >>= 62
	g.v[2] = i64(u64(cg) & SC_M62)
	cg >>= 62

	cf += i128(u) * i128(f4) + i128(v) * i128(g4)
	cg += i128(q) * i128(f4) + i128(r) * i128(g4)
	f.v[3] = i64(u64(cf) & SC_M62)
	cf >>= 62
	g.v[3] = i64(u64(cg) & SC_M62)
	cg >>= 62

	f.v[4] = i64(cf)
	g.v[4] = i64(cg)
}

// Compute (t / 2^62) * [f, g] over len limbs (1 <= len <= 5).
modinv64_update_fg_62_var :: proc "contextless" (len: int, f, g: ^Modinv64_Signed62, t: ^Modinv64_Trans2x2) #no_bounds_check {
	// len is in 1..5, so all indices 0..len-1 stay inside v[5].
	u := t.u
	v := t.v
	q := t.q
	r := t.r
	fi := f.v[0]
	gi := g.v[0]
	cf := i128(u) * i128(fi) + i128(v) * i128(gi)
	cg := i128(q) * i128(fi) + i128(r) * i128(gi)
	cf >>= 62
	cg >>= 62
	for i in 1 ..< len {
		fi = f.v[i]
		gi = g.v[i]
		cf += i128(u) * i128(fi) + i128(v) * i128(gi)
		cg += i128(q) * i128(fi) + i128(r) * i128(gi)
		f.v[i - 1] = i64(u64(cf) & SC_M62)
		cf >>= 62
		g.v[i - 1] = i64(u64(cg) & SC_M62)
		cg >>= 62
	}
	f.v[len - 1] = i64(cf)
	g.v[len - 1] = i64(cg)
}

// Compute the inverse of x modulo modinfo.modulus in constant time (not in modulus).
modinv64 :: proc "contextless" (x: ^Modinv64_Signed62, modinfo: ^Modinv64_Modinfo) {
	d := Modinv64_Signed62{}
	e := Modinv64_Signed62{v = {1, 0, 0, 0, 0}}
	f := modinfo.modulus
	g := x^
	zeta: i64 = -1
	for _ in 0 ..< 10 {
		t: Modinv64_Trans2x2 = ---
		zeta = modinv64_divsteps_59(zeta, u64(f.v[0]), u64(g.v[0]), &t)
		modinv64_update_de_62(&d, &e, &t, modinfo)
		modinv64_update_fg_62(&f, &g, &t)
	}
	modinv64_normalize_62(&d, f.v[4], modinfo)
	x^ = d
}

// Compute the inverse of x modulo modinfo.modulus in variable time.
modinv64_var :: proc "contextless" (x: ^Modinv64_Signed62, modinfo: ^Modinv64_Modinfo) #no_bounds_check {
	// Limb indices stay in 0..len-1 with len in 1..5.
	d := Modinv64_Signed62{}
	e := Modinv64_Signed62{v = {1, 0, 0, 0, 0}}
	f := modinfo.modulus
	g := x^
	len := 5
	eta: i64 = -1
	for {
		t: Modinv64_Trans2x2 = ---
		eta = modinv64_divsteps_62_var(eta, u64(f.v[0]), u64(g.v[0]), &t)
		modinv64_update_de_62(&d, &e, &t, modinfo)
		modinv64_update_fg_62_var(len, &f, &g, &t)
		if g.v[0] == 0 {
			cond: i64 = 0
			for j in 1 ..< len {
				cond |= g.v[j]
			}
			if cond == 0 {
				break
			}
		}
		fn := f.v[len - 1]
		gn := g.v[len - 1]
		cond := (i64(len) - 2) >> 63
		cond |= fn ~ (fn >> 63)
		cond |= gn ~ (gn >> 63)
		if cond == 0 {
			f.v[len - 2] = i64(u64(f.v[len - 2]) | (u64(fn) << 62))
			g.v[len - 2] = i64(u64(g.v[len - 2]) | (u64(gn) << 62))
			len -= 1
		}
	}
	modinv64_normalize_62(&d, f.v[len - 1], modinfo)
	x^ = d
}
