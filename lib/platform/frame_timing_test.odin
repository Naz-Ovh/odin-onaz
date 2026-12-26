package platform

import "core:testing"

@(test)
test_predict_present_refresh_rates :: proc(t: ^testing.T) {
	rates := [4]u64{16_666_667, 8_333_333, 6_944_444, 4_166_667} // 60, 120, 144, 240 Hz
	base := u64(1_000_000_000)
	for r in rates {
		// Just after last present -> snaps to next vblank.
		testing.expect_value(t, predict_present_ns(base + 1_000, base, r, 0), base + r)
		// Exact vblank boundary -> lands on that vblank.
		testing.expect_value(t, predict_present_ns(base + r, base, r, 0), base + r)
		// Draw budget pushes past upcoming vblank -> snaps to following vblank.
		testing.expect_value(t, predict_present_ns(base + 2_000_000, base, r, r), base + 2 * r)
		// Dropped frames (2.5 periods elapsed) -> snaps to 3rd vblank.
		testing.expect_value(t, predict_present_ns(base + 2 * r + r / 2, base, r, 0), base + 3 * r)
	}
}

@(test)
test_predict_present_fallbacks_and_bounds :: proc(t: ^testing.T) {
	now := u64(5_000_000_000)
	// Cold start: no previous present.
	testing.expect_value(t, predict_present_ns(now, 0, 8_333_333, 0), now + 8_333_333)
	// VRR / unknown refresh interval falls back to 60 Hz default.
	testing.expect_value(t, predict_present_ns(now, 4_000_000_000, 0, 0), now + DEFAULT_REFRESH_NS)
	testing.expect_value(t, predict_present_ns(now, 0, 0, 0), now + DEFAULT_REFRESH_NS)
	// Clock <= last present must never underflow.
	testing.expect_value(t, predict_present_ns(100, 1_000, 16_666_667, 0), 1_000 + 16_666_667)
	testing.expect_value(t, predict_present_ns(1_000, 1_000, 16_666_667, 0), 1_000 + 16_666_667)
	// Huge stale gap must not overflow intermediate math.
	r := u64(16_666_667)
	last := u64(1_000)
	huge := last + 1_000_000_000 * r + 5
	testing.expect_value(t, predict_present_ns(huge, last, r, 0), last + 1_000_000_001 * r)
	// Saturation near max(u64).
	testing.expect_value(t, predict_present_ns(max(u64) - 10, last, r, 0), max(u64))
	testing.expect_value(t, predict_present_ns(max(u64) - 10, 0, r, 0), max(u64))
}

@(test)
test_qpc_to_ns_conversion_and_overflow :: proc(t: ^testing.T) {
	// Invalid inputs guard to 0.
	testing.expect_value(t, qpc_to_ns(0, 10_000_000), u64(0))
	testing.expect_value(t, qpc_to_ns(-5, 10_000_000), u64(0))
	testing.expect_value(t, qpc_to_ns(100, 0), u64(0))
	testing.expect_value(t, qpc_to_ns(100, -1), u64(0))
	// Standard 10 MHz QPC (100 ns per tick).
	testing.expect_value(t, qpc_to_ns(10_000_000, 10_000_000), u64(1_000_000_000))
	testing.expect_value(t, qpc_to_ns(166_667, 10_000_000), u64(16_666_700))
	// Large ticks that would overflow naive ticks * 1e9.
	testing.expect_value(t, qpc_to_ns(3_600_000_000_000, 10_000_000), u64(360_000_000_000_000))
	// Huge frequency triggering exact 64-bit remainder fallback (> 18.4 GHz).
	big_freq := i64(1_000_000_000_000_000)
	testing.expect_value(t, qpc_to_ns(big_freq / 2, big_freq), u64(500_000_000))
	testing.expect_value(t, qpc_to_ns(big_freq + big_freq / 4, big_freq), u64(1_250_000_000))
	// Saturation past max(u64) ns (~584 years).
	testing.expect_value(t, qpc_to_ns(max(i64), 1), max(u64))
}
