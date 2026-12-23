// secp256k1 field arithmetic modulo p = 2^256 - 2^32 - 977.
// 5x52 limb representation on 64-bit limbs; port of field.h, field_impl.h,
// field_5x52.h and field_5x52_impl.h (int128). fe_inv, fe_inv_var and
// fe_is_square_var live in a later task.
package nsecp256k1

import "base:intrinsics"
import "core:mem"

// Fe is a field element as five little-endian 52-bit limbs.
Fe :: struct {
	n: [5]u64,
}

// Fe_Storage is a normalized field element as four little-endian 64-bit limbs.
Fe_Storage :: struct {
	n: [4]u64,
}

@(private)
FE_M52 :: u64(0xFFFFFFFFFFFFF)
@(private)
FE_M48 :: u64(0x0FFFFFFFFFFFF)
@(private)
FE_P0 :: u64(0xFFFFEFFFFFC2F)
@(private)
FE_R :: u64(0x1000003D10)

// Clear a field element to prevent leaking sensitive information.
fe_clear :: #force_inline proc "contextless" (a: ^Fe) {
	mem.zero_explicit(a, size_of(Fe))
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_normalize :: proc "contextless" (r: ^Fe) #no_bounds_check {
	t0 := r.n[0]
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 := r.n[4]
	// Reduce t4 at the start so there will be at most a single carry from
	// the first pass.
	x := t4 >> 48
	t4 &= FE_M48
	// The first pass ensures the magnitude is 1, ...
	t0 += x * 0x1000003D1
	t1 += t0 >> 52
	t0 &= FE_M52
	t2 += t1 >> 52
	t1 &= FE_M52
	m := t1
	t3 += t2 >> 52
	t2 &= FE_M52
	m &= t2
	t4 += t3 >> 52
	t3 &= FE_M52
	m &= t3
	// ... except for a possible carry at bit 48 of t4 (bit 256 of the field element).
	// At most a single final reduction is needed; check if the value is >= p.
	x = (t4 >> 48) |
		(u64(t4 == FE_M48) & u64(m == FE_M52) & u64(t0 >= FE_P0))
	// Apply the final reduction (for constant-time behaviour, do it always).
	t0 += x * 0x1000003D1
	t1 += t0 >> 52
	t0 &= FE_M52
	t2 += t1 >> 52
	t1 &= FE_M52
	t3 += t2 >> 52
	t2 &= FE_M52
	t4 += t3 >> 52
	t3 &= FE_M52
	// Mask off the possible multiple of 2^256 from the final reduction.
	t4 &= FE_M48
	r.n[0] = t0
	r.n[1] = t1
	r.n[2] = t2
	r.n[3] = t3
	r.n[4] = t4
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_normalize_weak :: proc "contextless" (r: ^Fe) #no_bounds_check {
	t0 := r.n[0]
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 := r.n[4]
	// Reduce t4 at the start so there will be at most a single carry from
	// the first pass.
	x := t4 >> 48
	t4 &= FE_M48
	// The first pass ensures the magnitude is 1, ...
	t0 += x * 0x1000003D1
	t1 += t0 >> 52
	t0 &= FE_M52
	t2 += t1 >> 52
	t1 &= FE_M52
	t3 += t2 >> 52
	t2 &= FE_M52
	t4 += t3 >> 52
	t3 &= FE_M52
	r.n[0] = t0
	r.n[1] = t1
	r.n[2] = t2
	r.n[3] = t3
	r.n[4] = t4
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_normalize_var :: proc "contextless" (r: ^Fe) #no_bounds_check {
	t0 := r.n[0]
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 := r.n[4]
	x := t4 >> 48
	t4 &= FE_M48
	t0 += x * 0x1000003D1
	t1 += t0 >> 52
	t0 &= FE_M52
	t2 += t1 >> 52
	t1 &= FE_M52
	m := t1
	t3 += t2 >> 52
	t2 &= FE_M52
	m &= t2
	t4 += t3 >> 52
	t3 &= FE_M52
	m &= t3
	x = (t4 >> 48) |
		(u64(t4 == FE_M48) & u64(m == FE_M52) & u64(t0 >= FE_P0))
	if x != 0 {
		t0 += 0x1000003D1
		t1 += t0 >> 52
		t0 &= FE_M52
		t2 += t1 >> 52
		t1 &= FE_M52
		t3 += t2 >> 52
		t2 &= FE_M52
		t4 += t3 >> 52
		t3 &= FE_M52
		// Mask off the possible multiple of 2^256 from the final reduction.
		t4 &= FE_M48
	}
	r.n[0] = t0
	r.n[1] = t1
	r.n[2] = t2
	r.n[3] = t3
	r.n[4] = t4
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_normalizes_to_zero :: proc "contextless" (r: ^Fe) -> bool #no_bounds_check {
	t0 := r.n[0]
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 := r.n[4]
	// z0 tracks a possible raw value of 0, z1 tracks a possible raw value of p.
	x := t4 >> 48
	t4 &= FE_M48
	// The first pass ensures the magnitude is 1, ...
	t0 += x * 0x1000003D1
	t1 += t0 >> 52
	t0 &= FE_M52
	z0 := t0
	z1 := t0 ~ 0x1000003D0
	t2 += t1 >> 52
	t1 &= FE_M52
	z0 |= t1
	z1 &= t1
	t3 += t2 >> 52
	t2 &= FE_M52
	z0 |= t2
	z1 &= t2
	t4 += t3 >> 52
	t3 &= FE_M52
	z0 |= t3
	z1 &= t3
	z0 |= t4
	z1 &= t4 ~ 0xF000000000000
	return (u64(z0 == 0) | u64(z1 == FE_M52)) != 0
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_normalizes_to_zero_var :: proc "contextless" (r: ^Fe) -> bool #no_bounds_check {
	t0 := r.n[0]
	t4 := r.n[4]
	// Reduce t4 at the start so there will be at most a single carry from
	// the first pass.
	x := t4 >> 48
	// The first pass ensures the magnitude is 1, ...
	t0 += x * 0x1000003D1
	// z0 tracks a possible raw value of 0, z1 tracks a possible raw value of p.
	z0 := t0 & FE_M52
	z1 := z0 ~ 0x1000003D0
	// Fast return path should catch the majority of cases.
	if z0 != 0 && z1 != FE_M52 {
		return false
	}
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 &= FE_M48
	t1 += t0 >> 52
	t2 += t1 >> 52
	t1 &= FE_M52
	z0 |= t1
	z1 &= t1
	t3 += t2 >> 52
	t2 &= FE_M52
	z0 |= t2
	z1 &= t2
	t4 += t3 >> 52
	t3 &= FE_M52
	z0 |= t3
	z1 &= t3
	z0 |= t4
	z1 &= t4 ~ 0xF000000000000
	return (u64(z0 == 0) | u64(z1 == FE_M52)) != 0
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_set_int :: #force_inline proc "contextless" (r: ^Fe, a: int) #no_bounds_check {
	r.n[0] = u64(a)
	r.n[1] = 0
	r.n[2] = 0
	r.n[3] = 0
	r.n[4] = 0
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_add_int :: #force_inline proc "contextless" (r: ^Fe, a: int) #no_bounds_check {
	r.n[0] += u64(a)
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_is_zero :: #force_inline proc "contextless" (a: ^Fe) -> bool #no_bounds_check {
	return (a.n[0] | a.n[1] | a.n[2] | a.n[3] | a.n[4]) == 0
}

// Bounds: a is a fixed [5]u64 array; index 0 is constant.
fe_is_odd :: #force_inline proc "contextless" (a: ^Fe) -> bool #no_bounds_check {
	return (a.n[0] & 1) != 0
}

// Bounds: a and b are fixed [5]u64 arrays; index is bounded by the loop 4..0.
fe_cmp_var :: proc "contextless" (a: ^Fe, b: ^Fe) -> int {
	for i := 4; i >= 0; i -= 1 {
		if a.n[i] > b.n[i] {
			return 1
		}
		if a.n[i] < b.n[i] {
			return -1
		}
	}
	return 0
}

// Bounds: r is ^[32]u8 and a is ^Fe; r indices are constants 0..31 and
// a.n indices are constants 0..4.
fe_set_b32_mod :: proc "contextless" (r: ^Fe, a: ^[32]u8) #no_bounds_check {
	r.n[0] = u64(a[31]) |
		(u64(a[30]) << 8) |
		(u64(a[29]) << 16) |
		(u64(a[28]) << 24) |
		(u64(a[27]) << 32) |
		(u64(a[26]) << 40) |
		(u64(a[25] & 0xF) << 48)
	r.n[1] = u64((a[25] >> 4) & 0xF) |
		(u64(a[24]) << 4) |
		(u64(a[23]) << 12) |
		(u64(a[22]) << 20) |
		(u64(a[21]) << 28) |
		(u64(a[20]) << 36) |
		(u64(a[19]) << 44)
	r.n[2] = u64(a[18]) |
		(u64(a[17]) << 8) |
		(u64(a[16]) << 16) |
		(u64(a[15]) << 24) |
		(u64(a[14]) << 32) |
		(u64(a[13]) << 40) |
		(u64(a[12] & 0xF) << 48)
	r.n[3] = u64((a[12] >> 4) & 0xF) |
		(u64(a[11]) << 4) |
		(u64(a[10]) << 12) |
		(u64(a[9]) << 20) |
		(u64(a[8]) << 28) |
		(u64(a[7]) << 36) |
		(u64(a[6]) << 44)
	r.n[4] = u64(a[5]) |
		(u64(a[4]) << 8) |
		(u64(a[3]) << 16) |
		(u64(a[2]) << 24) |
		(u64(a[1]) << 32) |
		(u64(a[0]) << 40)
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_set_b32_limit :: proc "contextless" (r: ^Fe, a: ^[32]u8) -> bool #no_bounds_check {
	fe_set_b32_mod(r, a)
	ge_p := (u64(r.n[4] == FE_M48) &
		u64((r.n[3] & r.n[2] & r.n[1]) == FE_M52) &
		u64(r.n[0] >= FE_P0)) != 0
	return !ge_p
}

@(private)
write_be64 :: #force_inline proc "contextless" (p: ^[8]u8, x: u64) #no_bounds_check {
	// p is a fixed [8]u8 array; indices are constants 0..7.
	p[0] = u8(x >> 56)
	p[1] = u8(x >> 48)
	p[2] = u8(x >> 40)
	p[3] = u8(x >> 32)
	p[4] = u8(x >> 24)
	p[5] = u8(x >> 16)
	p[6] = u8(x >> 8)
	p[7] = u8(x)
}

// Bounds: r is ^[32]u8 and a is ^Fe; write_be64 uses 8-byte spans at
// offsets 0, 8, 16 and 24, all inside the 32-byte buffer.
fe_get_b32 :: proc "contextless" (r: ^[32]u8, a: ^Fe) #no_bounds_check {
	write_be64((^[8]u8)(&r[0]), (a.n[4] << 16) | (a.n[3] >> 36))
	write_be64((^[8]u8)(&r[8]), (a.n[3] << 28) | (a.n[2] >> 24))
	write_be64((^[8]u8)(&r[16]), (a.n[2] << 40) | (a.n[1] >> 12))
	write_be64((^[8]u8)(&r[24]), (a.n[1] << 52) | a.n[0])
}

// Bounds: r and a are fixed [5]u64 arrays; indices are constants 0..4.
fe_negate :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe, m: int) #no_bounds_check {
	factor := u64(m + 1)
	// For all legal m (0..31), `left >= right` holds for every limb.
	r.n[0] = FE_P0 * 2 * factor - a.n[0]
	r.n[1] = FE_M52 * 2 * factor - a.n[1]
	r.n[2] = FE_M52 * 2 * factor - a.n[2]
	r.n[3] = FE_M52 * 2 * factor - a.n[3]
	r.n[4] = FE_M48 * 2 * factor - a.n[4]
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_mul_int :: #force_inline proc "contextless" (r: ^Fe, a: int) #no_bounds_check {
	ua := u64(a)
	r.n[0] *= ua
	r.n[1] *= ua
	r.n[2] *= ua
	r.n[3] *= ua
	r.n[4] *= ua
}

// Bounds: r and a are fixed [5]u64 arrays; indices are constants 0..4.
fe_add :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe) #no_bounds_check {
	r.n[0] += a.n[0]
	r.n[1] += a.n[1]
	r.n[2] += a.n[2]
	r.n[3] += a.n[3]
	r.n[4] += a.n[4]
}

// Bounds: r, a and b are fixed [5]u64 arrays; indices are constants 0..4
// through fe_mul_inner.
fe_mul :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe, b: ^Fe) #no_bounds_check {
	fe_mul_inner(&r.n, &a.n, &b.n)
}

// Bounds: r and a are fixed [5]u64 arrays; indices are constants 0..4
// through fe_sqr_inner.
fe_sqr :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe) #no_bounds_check {
	fe_sqr_inner(&r.n, &a.n)
}

// Bounds: r and a are fixed [5]u64 arrays; indices are constants 0..4.
_fe_cmov_mask :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe, mask0: u64) #no_bounds_check {
	mask1 := ~mask0
	r.n[0] = (r.n[0] & mask0) | (a.n[0] & mask1)
	r.n[1] = (r.n[1] & mask0) | (a.n[1] & mask1)
	r.n[2] = (r.n[2] & mask0) | (a.n[2] & mask1)
	r.n[3] = (r.n[3] & mask0) | (a.n[3] & mask1)
	r.n[4] = (r.n[4] & mask0) | (a.n[4] & mask1)
}

// Bounds: r and a are fixed [5]u64 arrays; indices are constants 0..4.
fe_cmov :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe, flag: int) #no_bounds_check {
	vflag := flag
	mask0 := u64(intrinsics.volatile_load((^int)(&vflag))) + ~u64(0)
	_fe_cmov_mask(r, a, mask0)
}

// Conditionally copy two field elements sharing one secret flag read.
// Bounds: all elements are fixed [5]u64 arrays; indices are constants 0..4.
_fe_cmov2_mask :: #force_inline proc "contextless" (
	r0, a0, r1, a1: ^Fe,
	mask0: u64,
) #no_bounds_check {
	_fe_cmov_mask(r0, a0, mask0)
	_fe_cmov_mask(r1, a1, mask0)
}

// Bounds: r and a are fixed [4]u64 arrays; indices are constants 0..3.
_fe_storage_cmov_mask :: #force_inline proc "contextless" (
	r: ^Fe_Storage,
	a: ^Fe_Storage,
	mask0: u64,
) #no_bounds_check {
	mv := #simd[4]u64{mask0, mask0, mask0, mask0}
	mn := ~mv
	rv := intrinsics.unaligned_load((^#simd[4]u64)(&r.n[0]))
	av := intrinsics.unaligned_load((^#simd[4]u64)(&a.n[0]))
	intrinsics.unaligned_store((^#simd[4]u64)(&r.n[0]), (rv & mv) | (av & mn))
}

// Bounds: r and a are fixed [4]u64 arrays; indices are constants 0..3.
fe_storage_cmov :: #force_inline proc "contextless" (r: ^Fe_Storage, a: ^Fe_Storage, flag: int) #no_bounds_check {
	vflag := flag
	mask0 := u64(intrinsics.volatile_load((^int)(&vflag))) + ~u64(0)
	_fe_storage_cmov_mask(r, a, mask0)
}
// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_half :: proc "contextless" (r: ^Fe) #no_bounds_check {
	t0 := r.n[0]
	t1 := r.n[1]
	t2 := r.n[2]
	t3 := r.n[3]
	t4 := r.n[4]
	one := u64(1)
	mask := (u64(0) - (t0 & one)) >> 12
	t0 += FE_P0 & mask
	t1 += mask
	t2 += mask
	t3 += mask
	t4 += mask >> 4
	r.n[0] = (t0 >> 1) + ((t1 & one) << 51)
	r.n[1] = (t1 >> 1) + ((t2 & one) << 51)
	r.n[2] = (t2 >> 1) + ((t3 & one) << 51)
	r.n[3] = (t3 >> 1) + ((t4 & one) << 51)
	r.n[4] = t4 >> 1
}

// Bounds: r is a fixed [5]u64 array; indices are constants 0..4.
fe_get_bounds :: proc "contextless" (r: ^Fe, m: int) #no_bounds_check {
	factor := u64(m)
	r.n[0] = FE_M52 * 2 * factor
	r.n[1] = FE_M52 * 2 * factor
	r.n[2] = FE_M52 * 2 * factor
	r.n[3] = FE_M52 * 2 * factor
	r.n[4] = FE_M48 * 2 * factor
}

// Bounds: r and a are fixed [4]u64 arrays; indices are constants 0..3.
fe_to_storage :: #force_inline proc "contextless" (r: ^Fe_Storage, a: ^Fe) #no_bounds_check {
	r.n[0] = a.n[0] | (a.n[1] << 52)
	r.n[1] = (a.n[1] >> 12) | (a.n[2] << 40)
	r.n[2] = (a.n[2] >> 24) | (a.n[3] << 28)
	r.n[3] = (a.n[3] >> 36) | (a.n[4] << 16)
}

// Bounds: r is a fixed [5]u64 array and a is a fixed [4]u64 array; indices
// are constants.
fe_from_storage :: #force_inline proc "contextless" (r: ^Fe, a: ^Fe_Storage) #no_bounds_check {
	r.n[0] = a.n[0] & FE_M52
	r.n[1] = (a.n[0] >> 52) | ((a.n[1] << 12) & FE_M52)
	r.n[2] = (a.n[1] >> 40) | ((a.n[2] << 24) & FE_M52)
	r.n[3] = (a.n[2] >> 28) | ((a.n[3] << 36) & FE_M52)
	r.n[4] = a.n[3] >> 16
}

fe_equal :: #force_inline proc "contextless" (a: ^Fe, b: ^Fe) -> bool {
	na: Fe = ---
	fe_negate(&na, a, 1)
	fe_add(&na, b)
	return fe_normalizes_to_zero(&na)
}

fe_sqrt :: proc "contextless" (r: ^Fe, a: ^Fe) -> bool {
	// p == 3 mod 4, so sqrt(a) is a^((p+1)/4). The exponent has 3 blocks
	// of ones of lengths {2, 22, 223}; build 2^n-1 with an addition chain:
	// 1, [2], 3, 6, 9, 11, [22], 44, 88, 176, 220, [223].
	x2, x3, x6, x9, x11, x22: Fe = ---, ---, ---, ---, ---, ---
	x44, x88, x176, x220, x223, t1: Fe = ---, ---, ---, ---, ---, ---
	fe_sqr(&x2, a)
	fe_mul(&x2, &x2, a)
	fe_sqr(&x3, &x2)
	fe_mul(&x3, &x3, a)
	x6 = x3
	for _ in 0 ..< 3 {
		fe_sqr(&x6, &x6)
	}
	fe_mul(&x6, &x6, &x3)
	x9 = x6
	for _ in 0 ..< 3 {
		fe_sqr(&x9, &x9)
	}
	fe_mul(&x9, &x9, &x3)
	x11 = x9
	for _ in 0 ..< 2 {
		fe_sqr(&x11, &x11)
	}
	fe_mul(&x11, &x11, &x2)
	x22 = x11
	for _ in 0 ..< 11 {
		fe_sqr(&x22, &x22)
	}
	fe_mul(&x22, &x22, &x11)
	x44 = x22
	for _ in 0 ..< 22 {
		fe_sqr(&x44, &x44)
	}
	fe_mul(&x44, &x44, &x22)
	x88 = x44
	for _ in 0 ..< 44 {
		fe_sqr(&x88, &x88)
	}
	fe_mul(&x88, &x88, &x44)
	x176 = x88
	for _ in 0 ..< 88 {
		fe_sqr(&x176, &x176)
	}
	fe_mul(&x176, &x176, &x88)
	x220 = x176
	for _ in 0 ..< 44 {
		fe_sqr(&x220, &x220)
	}
	fe_mul(&x220, &x220, &x44)
	x223 = x220
	for _ in 0 ..< 3 {
		fe_sqr(&x223, &x223)
	}
	fe_mul(&x223, &x223, &x3)
	// Assemble the final result with a sliding window over the blocks.
	t1 = x223
	for _ in 0 ..< 23 {
		fe_sqr(&t1, &t1)
	}
	fe_mul(&t1, &t1, &x22)
	for _ in 0 ..< 6 {
		fe_sqr(&t1, &t1)
	}
	fe_mul(&t1, &t1, &x2)
	fe_sqr(&t1, &t1)
	fe_sqr(r, &t1)
	// Check that a square root was actually calculated.
	fe_sqr(&t1, r)
	return fe_equal(&t1, a)
}
