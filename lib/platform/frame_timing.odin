// OS-agnostic presentation-time prediction and QPC conversion
// helpers shared by the Linux and Windows platform backends.
package platform

// DEFAULT_REFRESH_NS is the 60 Hz fallback period when the
// display refresh interval is unknown or VRR reports zero.
DEFAULT_REFRESH_NS :: u64(16_666_667)

NS_PER_SEC :: u64(1_000_000_000)

// Present_Stats records the latest compositor presentation
// feedback for one window in monotonic nanoseconds.
Present_Stats :: struct {
	last_present_ns: u64,
	refresh_ns:      u64,
	present_seq:     u64,
	present_flags:   u32,
	discarded_count: u64,
	has_present:     bool,
}

// sat_add_u64 adds two u64 values without wrapping past max(u64).
@(private, require_results)
sat_add_u64 :: proc "contextless" (a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

// predict_present_ns predicts the next vblank presentation time in
// monotonic nanoseconds, snapping to last_present_ns + k*refresh_ns
// when both are known. Falls back to now_ns + refresh_ns (or
// DEFAULT_REFRESH_NS) on cold start or VRR (refresh_ns == 0).
@(require_results)
predict_present_ns :: proc "contextless" (now_ns, last_present_ns, refresh_ns, draw_budget_ns: u64) -> u64 {
	if last_present_ns == 0 || refresh_ns == 0 {
		period := refresh_ns if refresh_ns > 0 else DEFAULT_REFRESH_NS
		return sat_add_u64(now_ns, period)
	}
	target := sat_add_u64(now_ns, draw_budget_ns)
	if target <= last_present_ns {
		return sat_add_u64(last_present_ns, refresh_ns)
	}
	delta := target - last_present_ns
	steps := delta / refresh_ns
	if delta % refresh_ns != 0 {
		steps += 1
	}
	max_steps := (max(u64) - last_present_ns) / refresh_ns
	if steps > max_steps {
		return max(u64)
	}
	return last_present_ns + steps * refresh_ns
}

// mul_div_ns_exact computes (rem * NS_PER_SEC) / freq for
// 0 <= rem < freq without intermediate overflow even when
// freq > max(u64) / NS_PER_SEC.
@(private, require_results)
mul_div_ns_exact :: proc "contextless" (rem, freq: u64) -> u64 {
	acc: u64 = 0
	cur: u64 = 0
	// NS_PER_SEC < 2^30, so iterate bits 29 down to 0.
	for bit := 29; bit >= 0; bit -= 1 {
		carry: u64 = 1 if cur >= freq - cur else 0
		if carry == 1 {
			cur -= freq - cur
		} else {
			cur += cur
		}
		acc = (acc << 1) + carry
		if (NS_PER_SEC >> u32(bit)) & 1 != 0 {
			if cur >= freq - rem {
				cur -= freq - rem
				acc += 1
			} else {
				cur += rem
			}
		}
	}
	return acc
}

// qpc_to_ns converts QueryPerformanceCounter ticks at frequency
// freq (ticks/sec) to monotonic nanoseconds without overflow.
@(require_results)
qpc_to_ns :: proc "contextless" (ticks, freq: i64) -> u64 {
	if ticks <= 0 || freq <= 0 {
		return 0
	}
	t := u64(ticks)
	f := u64(freq)
	secs := t / f
	rem := t % f
	if secs > max(u64) / NS_PER_SEC {
		return max(u64)
	}
	sec_ns := secs * NS_PER_SEC
	rem_ns: u64
	if rem <= max(u64) / NS_PER_SEC {
		rem_ns = (rem * NS_PER_SEC) / f
	} else {
		rem_ns = mul_div_ns_exact(rem, f)
	}
	return sat_add_u64(sec_ns, rem_ns)
}
