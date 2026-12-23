// Group element types, constants and conversions for secp256k1.
// Port of the non-batch parts of group.h and group_impl.h.
package nsecp256k1

import "base:intrinsics"
import "core:mem"

// Affine curve point; infinity is represented by all-zero coordinates.
Ge :: struct {
	x, y:     Fe,
	infinity: bool,
}

// Jacobian curve point; affine (x/z^2, y/z^3).
Gej :: struct {
	x, y, z:  Fe,
	infinity: bool,
}

// Packed affine coordinates used by the precomputed tables (64 bytes).
Ge_Storage :: struct {
	x, y: Fe_Storage,
}

// Maximum coordinate magnitudes maintained by the group formulas.
GE_X_MAGNITUDE_MAX :: 4
GE_Y_MAGNITUDE_MAX :: 3
GEJ_X_MAGNITUDE_MAX :: 4
GEJ_Y_MAGNITUDE_MAX :: 4
GEJ_Z_MAGNITUDE_MAX :: 1

// Curve equation constant y^2 = x^3 + B.
GE_B :: 7

// Scalar constants shared by the multiplication engines.
SC_ZERO :: Sc{d = {0, 0, 0, 0}}
SC_ONE :: Sc{d = {1, 0, 0, 0}}

// Field element one.
FE_ONE :: Fe{n = {1, 0, 0, 0, 0}}

// Nontrivial cube root of unity beta in 5x52 limbs.
FE_BETA :: Fe{n = {
	0x96C28719501EE,
	0x7512F58995C13,
	0xC3434E99CF049,
	0x07106E64479EA,
	0x07AE96A2B657C,
}}

// Generator G in affine coordinates.
GE_G :: Ge{
	x = Fe{n = {
		0x2815B16F81798,
		0xDB2DCE28D959F,
		0xE870B07029BFC,
		0xBBAC55A06295C,
		0x079BE667EF9DC,
	}},
	y = Fe{n = {
		0x7D08FFB10D4B8,
		0x48A68554199C4,
		0xE1108A8FD17B4,
		0xC4655DA4FBFC0,
		0x0483ADA7726A3,
	}},
	infinity = false,
}

// Clear an affine point.
ge_clear :: proc "contextless" (r: ^Ge) {
	mem.zero_explicit(r, size_of(Ge))
}

// Clear a Jacobian point.
gej_clear :: proc "contextless" (r: ^Gej) {
	mem.zero_explicit(r, size_of(Gej))
}

// Set r to the point with affine coordinates x and y.
ge_set_xy :: proc "contextless" (r: ^Ge, x, y: ^Fe) {
	r.x = x^
	r.y = y^
	r.infinity = false
}

// Set r to infinity.
ge_set_infinity :: proc "contextless" (r: ^Ge) {
	r.infinity = true
	fe_set_int(&r.x, 0)
	fe_set_int(&r.y, 0)
}

// Set r to infinity.
gej_set_infinity :: proc "contextless" (r: ^Gej) {
	r.infinity = true
	fe_set_int(&r.x, 0)
	fe_set_int(&r.y, 0)
	fe_set_int(&r.z, 0)
}

// True iff a is the point at infinity.
ge_is_infinity :: #force_inline proc "contextless" (a: ^Ge) -> bool {
	return a.infinity
}

// True iff a is the point at infinity.
gej_is_infinity :: #force_inline proc "contextless" (a: ^Gej) -> bool {
	return a.infinity
}

// Set r from x and the requested parity of y; returns whether x is on the curve.
ge_set_xo_var :: proc "contextless" (r: ^Ge, x: ^Fe, odd: int) -> bool {
	x2, x3: Fe = ---, ---
	r.x = x^
	fe_sqr(&x2, x)
	fe_mul(&x3, x, &x2)
	r.infinity = false
	fe_add_int(&x3, GE_B)
	ret := fe_sqrt(&r.y, &x3)
	fe_normalize_var(&r.y)
	if fe_is_odd(&r.y) != (odd != 0) {
		fe_negate(&r.y, &r.y, 1)
	}
	return ret
}

// True iff a is a finite point on y^2 = x^3 + 7.
ge_is_valid_var :: proc "contextless" (a: ^Ge) -> bool {
	y2, x3: Fe = ---, ---
	if a.infinity {
		return false
	}
	fe_sqr(&y2, &a.y)
	fe_sqr(&x3, &a.x)
	fe_mul(&x3, &x3, &a.x)
	fe_add_int(&x3, GE_B)
	return fe_equal(&y2, &x3)
}

// Negate a in affine coordinates (mirror around the x axis).
ge_neg :: proc "contextless" (r, a: ^Ge) {
	r^ = a^
	fe_normalize_weak(&r.y)
	fe_negate(&r.y, &r.y, 1)
}

// Convert Jacobian a to affine r; modifies a (sets z to 1). Constant time.
ge_set_gej :: proc "contextless" (r: ^Ge, a: ^Gej) {
	z2, z3: Fe = ---, ---
	r.infinity = a.infinity
	fe_inv(&a.z, &a.z)
	fe_sqr(&z2, &a.z)
	fe_mul(&z3, &a.z, &z2)
	fe_mul(&a.x, &a.x, &z2)
	fe_mul(&a.y, &a.y, &z3)
	fe_set_int(&a.z, 1)
	r.x = a.x
	r.y = a.y
}

// Convert Jacobian a to affine r in variable time; modifies a.
ge_set_gej_var :: proc "contextless" (r: ^Ge, a: ^Gej) {
	z2, z3: Fe = ---, ---
	if gej_is_infinity(a) {
		ge_set_infinity(r)
		return
	}
	r.infinity = false
	fe_inv_var(&a.z, &a.z)
	fe_sqr(&z2, &a.z)
	fe_mul(&z3, &a.z, &z2)
	fe_mul(&a.x, &a.x, &z2)
	fe_mul(&a.y, &a.y, &z3)
	fe_set_int(&a.z, 1)
	ge_set_xy(r, &a.x, &a.y)
}

// Set r to (a.x * zi^2, a.y * zi^3), the affine view scaled by inverse zi.
ge_set_gej_zinv :: proc "contextless" (r: ^Ge, a: ^Gej, zi: ^Fe) {
	zi2, zi3: Fe = ---, ---
	fe_sqr(&zi2, zi)
	fe_mul(&zi3, &zi2, zi)
	fe_mul(&r.x, &a.x, &zi2)
	fe_mul(&r.y, &a.y, &zi3)
	r.infinity = a.infinity
}

// Scale affine a by inverse zi in place/out of place.
ge_set_ge_zinv :: proc "contextless" (r, a: ^Ge, zi: ^Fe) {
	zi2, zi3: Fe
	fe_sqr(&zi2, zi)
	fe_mul(&zi3, &zi2, zi)
	fe_mul(&r.x, &a.x, &zi2)
	fe_mul(&r.y, &a.y, &zi3)
	r.infinity = a.infinity
}

// Bring len points to the global z denominator described by z ratios zr.
ge_table_set_globalz :: proc "contextless" (len: int, a: []Ge, zr: []Fe) #no_bounds_check {
	// Caller guarantees len(a) >= len and len(zr) >= len; indices stay in
	// 0..len-1 through the descending loop.
	if len > 0 {
		i := len - 1
		fe_normalize_weak(&a[i].y)
		zs := zr[i]
		for i > 0 {
			if i != len - 1 {
				fe_mul(&zs, &zs, &zr[i])
			}
			i -= 1
			ge_set_ge_zinv(&a[i], &a[i], &zs)
		}
	}
}

// Set r equal to a in Jacobian coordinates with z = 1.
gej_set_ge :: proc "contextless" (r: ^Gej, a: ^Ge) {
	r.infinity = a.infinity
	r.x = a.x
	r.y = a.y
	fe_set_int(&r.z, 1)
}

// Negate a in Jacobian coordinates.
gej_neg :: proc "contextless" (r, a: ^Gej) {
	r^ = a^
	fe_normalize_weak(&r.y)
	fe_negate(&r.y, &r.y, 1)
}

// Compare the x coordinate of affine x with Jacobian a.
gej_eq_x_var :: proc "contextless" (x: ^Fe, a: ^Gej) -> bool {
	r: Fe = ---
	fe_sqr(&r, &a.z)
	fe_mul(&r, &r, x)
	return fe_equal(&r, &a.x)
}

// Convert affine a to storage.
ge_to_storage :: proc "contextless" (r: ^Ge_Storage, a: ^Ge) {
	x := a.x
	y := a.y
	fe_normalize(&x)
	fe_normalize(&y)
	fe_to_storage(&r.x, &x)
	fe_to_storage(&r.y, &y)
}

// Convert storage a to affine r.
ge_from_storage :: proc "contextless" (r: ^Ge, a: ^Ge_Storage) {
	fe_from_storage(&r.x, &a.x)
	fe_from_storage(&r.y, &a.y)
	r.infinity = false
}

// Conditionally copy Jacobian a into r in constant time.
gej_cmov :: #force_inline proc "contextless" (r, a: ^Gej, flag: int) {
	vflag := _sc_volatile_int(flag)
	fe_cmov(&r.x, &a.x, flag)
	fe_cmov(&r.y, &a.y, flag)
	fe_cmov(&r.z, &a.z, flag)
	ri := int(r.infinity)
	ai := int(a.infinity)
	r.infinity = ((ri & (1 - vflag)) | (ai & vflag)) != 0
}

// Conditionally copy storage a into r in constant time.
ge_storage_cmov :: #force_inline proc "contextless" (r, a: ^Ge_Storage, flag: int) {
	vflag := flag
	mask0 := u64(intrinsics.volatile_load((^int)(&vflag))) + ~u64(0)
	_fe_storage_cmov_mask(&r.x, &a.x, mask0)
	_fe_storage_cmov_mask(&r.y, &a.y, mask0)
}

// Multiply affine a by the curve endomorphism lambda: x -> beta*x, y unchanged.
ge_mul_lambda :: proc "contextless" (r, a: ^Ge) {
	beta := FE_BETA
	r^ = a^
	fe_mul(&r.x, &r.x, &beta)
}

// Branchless 1 iff a == b over u32; used to feed fe_cmov flags.
_ct_eq_u32 :: #force_inline proc "contextless" (a, b: u32) -> int {
	return int(_sc_is_zero_u64(u64(a ~ b)))
}

// Rescale Jacobian point r by nonzero field element s.
gej_rescale :: proc "contextless" (r: ^Gej, s: ^Fe) {
	zz: Fe
	fe_sqr(&zz, s)
	fe_mul(&r.x, &r.x, &zz)
	fe_mul(&r.y, &r.y, &zz)
	fe_mul(&r.y, &r.y, s)
	fe_mul(&r.z, &r.z, s)
}
