// Fixed-base multiplication r = gn*G with scalar blinding and a signed-digit
// comb lookup. Port of ecmult_gen.h and ecmult_gen_impl.h (the caller supplies
// the blinding values; no hashing is done here).
package nsecp256k1

import "base:intrinsics"
import "core:mem"

// Build settings for the signed-digit comb.
NSECP_COMB_BLOCKS :: #config(NSECP_COMB_BLOCKS, 11)
NSECP_COMB_TEETH :: #config(NSECP_COMB_TEETH, 6)

ECMULT_GEN_COMB_RANGE :: 256
ECMULT_GEN_COMB_SPACING :: (ECMULT_GEN_COMB_RANGE + NSECP_COMB_BLOCKS * NSECP_COMB_TEETH - 1) / (NSECP_COMB_BLOCKS * NSECP_COMB_TEETH)
ECMULT_GEN_COMB_BITS :: NSECP_COMB_BLOCKS * NSECP_COMB_TEETH * ECMULT_GEN_COMB_SPACING
ECMULT_GEN_COMB_POINTS :: 1 << (NSECP_COMB_TEETH - 1)

#assert(NSECP_COMB_BLOCKS >= 1 && NSECP_COMB_BLOCKS <= 256, "NSECP_COMB_BLOCKS must be in [1, 256]")
#assert(NSECP_COMB_TEETH >= 1 && NSECP_COMB_TEETH <= 8, "NSECP_COMB_TEETH must be in [1, 8]")
#assert(ECMULT_GEN_COMB_BITS >= ECMULT_GEN_COMB_RANGE, "COMB_BLOCKS * COMB_TEETH * COMB_SPACING is too low")
#assert((NSECP_COMB_BLOCKS - 1) * NSECP_COMB_TEETH * ECMULT_GEN_COMB_SPACING < 256, "COMB_BLOCKS can be reduced")
#assert(NSECP_COMB_BLOCKS * (NSECP_COMB_TEETH - 1) * ECMULT_GEN_COMB_SPACING < 256, "COMB_TEETH can be reduced")

// Blinding context for fixed-base multiplications.
Ecmult_Gen_Context :: struct {
	scalar_offset: Sc,
	ge_offset:     Ge,
	proj_blind:    Fe,
}

// Signed-digit comb offset: (2^COMB_BITS - 1) / 2 mod n.
_ecmult_gen_scalar_diff :: proc "contextless" (diff: ^Sc) {
	neghalf: Sc = ---
	one := SC_ONE
	sc_half(&neghalf, &one)
	sc_negate(&neghalf, &neghalf)
	diff^ = one
	for _ in 0 ..< ECMULT_GEN_COMB_BITS - 1 {
		_ = sc_add(diff, diff, diff)
	}
	_ = sc_add(diff, diff, &neghalf)
	sc_clear(&neghalf)
}

// Initialize ctx to the unblinded state: scalar_offset = 1 + diff,
// ge_offset = -G, proj_blind = 1.
ecmult_gen_context_init :: proc "contextless" (ctx: ^Ecmult_Gen_Context) {
	diff: Sc = ---
	one := SC_ONE
	gen := GE_G
	fe_one := FE_ONE
	_ecmult_gen_scalar_diff(&diff)
	_ = sc_add(&ctx.scalar_offset, &one, &diff)
	ge_neg(&ctx.ge_offset, &gen)
	ctx.proj_blind = fe_one
	sc_clear(&diff)
}

// Rotate a 32-bit word right, matching secp256k1_rotr32.
_ecmult_gen_rotr32 :: #force_inline proc "contextless" (x: u32, by: uint) -> u32 {
	b := by & 31
	return (x >> b) | (x << ((32 - b) & 31))
}

// Core fixed-base multiplication with blinding; constant time in gn.
// Bounds: recoded has ceil(COMB_BITS/32) words; bit_pos <= COMB_BITS-1 so its
// word index stays in 0..<COMB_RECODED_WORDS; block/index are fixed loop ranges.
_ecmult_gen_gej :: proc "contextless" (ctx: ^Ecmult_Gen_Context, r: ^Gej, gn: ^Sc) #no_bounds_check {
	COMB_RECODED_WORDS :: (ECMULT_GEN_COMB_BITS + 31) >> 5
	d: Sc = ---
	recoded: [COMB_RECODED_WORDS]u32 = {}
	adds: Ge_Storage = {}
	add: Ge = ---
	neg: Fe = ---

	// d = gn + scalar_offset, converted to 32-bit words with zero padding.
	_ = sc_add(&d, &ctx.scalar_offset, gn)
	for i in 0 ..< min(8, COMB_RECODED_WORDS) {
		recoded[i] = sc_get_bits_limb32(&d, uint(32 * i), 32)
	}
	sc_clear(&d)

	first := true
	for comb_off := ECMULT_GEN_COMB_SPACING - 1; comb_off >= 0; comb_off -= 1 {
		bit_pos := comb_off
		for block in 0 ..< NSECP_COMB_BLOCKS {
			// Gather COMB_TEETH selected bits into bits with the volatile-mask
			// trick from C so the compiler cannot narrow their value range.
			bits: u32 = 0
			for tooth in 0 ..< NSECP_COMB_TEETH {
				bitdata := _ecmult_gen_rotr32(recoded[bit_pos >> 5], uint(bit_pos & 0x1f))
				vmask := ~(u32(1) << uint(tooth))
				bits &= intrinsics.volatile_load(&vmask)
				bits ~= bitdata << uint(tooth)
				bit_pos += ECMULT_GEN_COMB_SPACING
			}
			// Top bit flips the look-up into its negative.
			sign := (bits >> uint(NSECP_COMB_TEETH - 1)) & 1
			abs_bits := (bits ~ (u32(0) - sign)) & u32(ECMULT_GEN_COMB_POINTS - 1)

			// Full table scan with cmov: no secret memory index.
			for index in 0 ..< ECMULT_GEN_COMB_POINTS {
				flag := _ct_eq_u32(u32(index), abs_bits)
				ge_storage_cmov(&adds, &ECMULT_GEN_PREC_TABLE[block][index], flag)
			}
			ge_from_storage(&add, &adds)
			fe_negate(&neg, &add.y, 1)
			fe_cmov(&add.y, &neg, int(sign))

			if first {
				gej_set_ge(r, &add)
				// Give the entry a random Z coordinate to blind intermediate results.
				gej_rescale(r, &ctx.proj_blind)
				first = false
			} else {
				gej_add_ge(r, r, &add)
			}
		}
		if comb_off > 0 {
			gej_double(r, r)
		}
	}

	// Correct for the scalar offset added at the start.
	gej_add_ge(r, r, &ctx.ge_offset)

	fe_clear(&neg)
	ge_clear(&add)
	mem.zero_explicit(&adds, size_of(Ge_Storage))
	mem.zero_explicit(&recoded, size_of(recoded))
}

// Compute r = gn*G in constant time in gn.
ecmult_gen :: proc "contextless" (ctx: ^Ecmult_Gen_Context, r: ^Gej, gn: ^Sc) {
	_ecmult_gen_gej(ctx, r, gn)
}

// Set a blinded context from caller-supplied blind scalar and projective factor.
// blind must be nonzero after the C zero-guard, proj is guarded to one when zero.
ecmult_gen_blind :: proc "contextless" (ctx: ^Ecmult_Gen_Context, blind: ^Sc, proj: ^Fe) {
	b: Sc = ---
	f: Fe = ---
	diff: Sc = ---
	tmp_ctx: Ecmult_Gen_Context = ---
	tmp_gej: Gej = ---

	b = blind^
	// The blinding value cannot be zero: ge_offset must not be infinity.
	one := SC_ONE
	fe_one := FE_ONE
	sc_cmov(&b, &one, int(sc_is_zero(&b)))
	// Compute ge_offset = b*G with a fresh unblinded context (constant-time point conversion).
	ecmult_gen_context_init(&tmp_ctx)
	ecmult_gen(&tmp_ctx, &tmp_gej, &b)
	ge_set_gej(&ctx.ge_offset, &tmp_gej)
	gej_clear(&tmp_gej)
	// Projective blinding factor cannot be zero.
	f = proj^
	fe_cmov(&f, &fe_one, int(fe_normalizes_to_zero(&f)))
	ctx.proj_blind = f

	// scalar_offset = diff - b.
	_ecmult_gen_scalar_diff(&diff)
	sc_negate(&b, &b)
	_ = sc_add(&ctx.scalar_offset, &b, &diff)

	sc_clear(&b)
	fe_clear(&f)
	sc_clear(&diff)
	mem.zero_explicit(&tmp_ctx, size_of(Ecmult_Gen_Context))
}
