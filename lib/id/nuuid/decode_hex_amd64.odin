#+build amd64
package nuuid

import "base:intrinsics"
import "core:simd"
import x86 "core:simd/x86"

when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
	// Only 128-bit register values are reinterpreted; no storage is aliased.
	// Each nibble selects one of 16 lanes without a memory load.
	@(private, require_results)
	@(enable_target_feature="ssse3")
	decode_hex16_ssse3 :: #force_inline proc "contextless" (c: simd.u8x16) -> (nibbles, invalid: simd.u8x16) {
		V :: simd.u8x16
		lo := c & V(0x0f)
		hi := simd.shr(c, V(4))
		hv := transmute(V)x86._mm_shuffle_epi8(transmute(x86.__m128i)HEX_HI_LUT, transmute(x86.__m128i)hi)
		lv := transmute(V)x86._mm_shuffle_epi8(transmute(x86.__m128i)HEX_LO_LUT, transmute(x86.__m128i)lo)
		bad := hv & lv
		invalid = simd.lanes_eq(bad, V(0))
		nibbles = lo + (hv & V(0x0f))
		return
	}

	@(private, require_results)
	@(enable_target_feature=HEX_SSSE3_FEATURE)
	decode_hex16 :: #force_inline proc "contextless" (c: simd.u8x16) -> (nibbles, invalid: simd.u8x16) {
		when intrinsics.has_target_feature("ssse3") {
			return decode_hex16_ssse3(c)
		} else {
			return decode_hex16_portable(c)
		}
	}
}
