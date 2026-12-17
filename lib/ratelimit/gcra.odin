// GCRA (Generic Cell Rate Algorithm) with integer nanosecond arithmetic.
package ratelimit

import "core:sync"

// Rate holds GCRA parameters: one cell every emission_interval_ns, plus
// burst_offset_ns of burst tolerance (burst * emission_interval_ns).
Rate :: struct {
	emission_interval_ns: i64,
	burst_offset_ns:       i64,
}

// Decision is the outcome of a limiter call with HTTP-header friendly fields.
Decision :: struct {
	allowed:        bool,
	remaining:      u64,
	retry_after_ns: i64,
	reset_after_ns: i64,
}

// Gcra is a single-threaded GCRA limiter: 24 bytes, no atomics, no heap.
Gcra :: struct {
	rate:   Rate,
	tat_ns: i64,
}

// Atomic_Gcra is a lock-free GCRA limiter sharing only the 64-bit tat_ns word.
Atomic_Gcra :: struct {
	rate:   Rate,
	tat_ns: i64,
}

@(private = "package")
rate_valid :: proc(rate: Rate) -> bool {
	return rate.emission_interval_ns > 0 && rate.burst_offset_ns >= 0
}

@(private = "package")
rate_capacity :: proc(rate: Rate) -> u64 {
	if !rate_valid(rate) {
		return 0
	}
	return u64(rate.burst_offset_ns / rate.emission_interval_ns) + 1
}

@(private = "package")
clamp_i64 :: proc(v: i128) -> i64 {
	if v > i128(max(i64)) {
		return max(i64)
	}
	if v < i128(min(i64)) {
		return min(i64)
	}
	return i64(v)
}

// rate_per_period builds a Rate for count events per period_ns.
@(require_results)
rate_per_period :: proc(count: u64, period_ns: i64, burst: u64 = 0) -> (Rate, bool) {
	if count == 0 || period_ns <= 0 {
		return {}, false
	}
	if count > u64(period_ns) {
		return {}, false
	}
	interval := period_ns / i64(count)
	if interval <= 0 {
		return {}, false
	}
	max_burst := u64(max(i64) / interval)
	if burst > max_burst {
		return {}, false
	}
	offset := interval * i64(burst)
	if offset > max(i64) - interval {
		return {}, false
	}
	return Rate{emission_interval_ns = interval, burst_offset_ns = offset}, true
}

// rate_per_second builds a Rate for rps events per second.
@(require_results)
rate_per_second :: proc(rps: u64, burst: u64 = 0) -> (Rate, bool) {
	return rate_per_period(rps, 1_000_000_000, burst)
}

// rate_per_minute builds a Rate for rpm events per minute.
@(require_results)
rate_per_minute :: proc(rpm: u64, burst: u64 = 0) -> (Rate, bool) {
	return rate_per_period(rpm, 60_000_000_000, burst)
}

// gcra_available returns how many unit cells the state can still admit at now_ns.
@(private = "package")
gcra_available :: proc(rate: Rate, tat_ns: i64, now_ns: i64) -> u64 {
	if !rate_valid(rate) {
		return 0
	}
	interval := i128(rate.emission_interval_ns)
	offset := i128(rate.burst_offset_ns)
	base := i128(tat_ns)
	if i128(now_ns) > base {
		base = i128(now_ns)
	}
	q := (i128(now_ns) + interval + offset - base) / interval
	if q <= 0 {
		return 0
	}
	capacity := i128(rate_capacity(rate))
	if q > capacity {
		q = capacity
	}
	return u64(q)
}

@(private)
sat_add_interval :: #force_inline proc(base, interval: i64) -> i64 {
	if base > max(i64) - interval {
		return max(i64)
	}
	return base + interval
}

@(private)
sat_sub_nonneg :: #force_inline proc(a, b: i64) -> i64 {
	// Precondition: a >= b; result is clamped to [0, max(i64)].
	if b < 0 && a > max(i64) + b {
		return max(i64)
	}
	return a - b
}

// gcra_eval_unit is the single-cell fast path using only i64 arithmetic.
@(private = "package")
gcra_eval_unit :: #force_inline proc(rate: Rate, tat_ns: i64, now_ns: i64) -> (Decision, i64) {
	interval := rate.emission_interval_ns
	offset := rate.burst_offset_ns
	if tat_ns <= now_ns {
		rem := u64(offset / interval)
		new_tat := sat_add_interval(now_ns, interval)
		return Decision{
			allowed        = true,
			remaining      = rem,
			retry_after_ns = 0,
			reset_after_ns = sat_sub_nonneg(new_tat, now_ns),
		}, new_tat
	}
	diff_overflow := now_ns < 0 && tat_ns > max(i64) + now_ns
	if diff_overflow {
		reset := sat_sub_nonneg(tat_ns, now_ns)
		return Decision{
			allowed        = false,
			remaining      = gcra_available(rate, tat_ns, now_ns),
			retry_after_ns = max(i64),
			reset_after_ns = reset,
		}, tat_ns
	}
	diff := tat_ns - now_ns
	if diff > offset {
		return Decision{
			allowed        = false,
			remaining      = gcra_available(rate, tat_ns, now_ns),
			retry_after_ns = diff - offset,
			reset_after_ns = diff,
		}, tat_ns
	}
	rem := u64((offset - diff) / interval)
	new_tat := sat_add_interval(tat_ns, interval)
	return Decision{
		allowed        = true,
		remaining      = rem,
		retry_after_ns = 0,
		reset_after_ns = sat_sub_nonneg(new_tat, now_ns),
	}, new_tat
}

// gcra_eval_general handles n == 0 and weighted n > 1 requests without mutation.
@(private = "package")
gcra_eval_general :: proc(rate: Rate, tat_ns: i64, n: u64, now_ns: i64) -> (decision: Decision, new_tat_ns: i64) {
	interval := i128(rate.emission_interval_ns)
	offset := i128(rate.burst_offset_ns)
	limit := i128(now_ns) + interval + offset
	base := i128(tat_ns)
	if i128(now_ns) > base {
		base = i128(now_ns)
	}
	if n == 0 {
		reset := base - i128(now_ns)
		if reset < 0 {
			reset = 0
		}
		return Decision{
			allowed        = true,
			remaining      = gcra_available(rate, tat_ns, now_ns),
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}, tat_ns
	}
	cost := i128(n) * interval
	// Exact capacity check without division: n cells fit iff n * interval <= interval + offset.
	if cost > interval + offset {
		reset := i128(tat_ns) - i128(now_ns)
		if reset < 0 {
			reset = 0
		}
		return Decision{
			allowed        = false,
			remaining      = gcra_available(rate, tat_ns, now_ns),
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}, tat_ns
	}
	candidate := base + cost
	if limit >= candidate {
		// Since base >= now and cost >= interval, numerator <= offset <= max(i64).
		num := limit - candidate
		rem: u64 = 0
		if num > 0 {
			rem = u64(i64(num) / rate.emission_interval_ns)
		}
		reset := candidate - i128(now_ns)
		if reset < 0 {
			reset = 0
		}
		return Decision{
			allowed        = true,
			remaining      = rem,
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}, clamp_i64(candidate)
	}
	retry := base + cost - limit
	if retry < 1 {
		retry = 1
	}
	reset := i128(tat_ns) - i128(now_ns)
	if reset < 0 {
		reset = 0
	}
	return Decision{
		allowed        = false,
		remaining      = gcra_available(rate, tat_ns, now_ns),
		retry_after_ns = clamp_i64(retry),
		reset_after_ns = clamp_i64(reset),
	}, tat_ns
}

// gcra_eval evaluates a request of n cells against the current tat without mutation.
@(private = "package")
gcra_eval :: #force_inline proc(rate: Rate, tat_ns: i64, n: u64, now_ns: i64) -> (Decision, i64) {
	if !rate_valid(rate) {
		return Decision{}, tat_ns
	}
	if n == 1 {
		return gcra_eval_unit(rate, tat_ns, now_ns)
	}
	return gcra_eval_general(rate, tat_ns, n, now_ns)
}

// gcra_init creates a fresh limiter from rate; the zero Gcra denies all requests.
gcra_init :: proc(rate: Rate) -> Gcra {
	return Gcra{rate = rate, tat_ns = 0}
}

// gcra_reset clears limiter state so the next call starts from a full burst.
gcra_reset :: proc(lim: ^Gcra) {
	if lim == nil {
		return
	}
	lim.tat_ns = 0
}

// gcra_peek evaluates a single-cell request without changing state.
gcra_peek :: proc(lim: ^Gcra, now_ns: i64) -> Decision {
	if lim == nil {
		return Decision{}
	}
	dec, _ := gcra_eval(lim.rate, lim.tat_ns, 1, now_ns)
	return dec
}

// gcra_allow_n admits n cells at now_ns when the burst and rate permit it.
gcra_allow_n :: proc(lim: ^Gcra, n: u64, now_ns: i64) -> Decision {
	if lim == nil {
		return Decision{}
	}
	dec, new_tat := gcra_eval(lim.rate, lim.tat_ns, n, now_ns)
	if dec.allowed {
		lim.tat_ns = new_tat
	}
	return dec
}

// gcra_allow admits a single cell at now_ns.
gcra_allow :: proc(lim: ^Gcra, now_ns: i64) -> Decision {
	if lim == nil {
		return Decision{}
	}
	dec, new_tat := gcra_eval(lim.rate, lim.tat_ns, 1, now_ns)
	if dec.allowed {
		lim.tat_ns = new_tat
	}
	return dec
}

// atomic_gcra_init creates a fresh lock-free GCRA limiter.
atomic_gcra_init :: proc(rate: Rate) -> Atomic_Gcra {
	return Atomic_Gcra{rate = rate, tat_ns = 0}
}

// atomic_gcra_reset clears tat_ns; caller must exclude concurrent allows.
atomic_gcra_reset :: proc(lim: ^Atomic_Gcra) {
	if lim == nil {
		return
	}
	// Ordering: Relaxed is sufficient because reset is a lone word store;
	// callers synchronise externally before concurrent allows resume.
	sync.atomic_store_explicit(&lim.tat_ns, 0, .Relaxed)
}

// atomic_gcra_peek reads tat_ns without mutating the limiter.
atomic_gcra_peek :: proc(lim: ^Atomic_Gcra, now_ns: i64) -> Decision {
	if lim == nil {
		return Decision{}
	}
	// Ordering: Relaxed suffices for a single-word snapshot; peek publishes
	// nothing and tolerates a concurrent allow between load and decision.
	tat := sync.atomic_load_explicit(&lim.tat_ns, .Relaxed)
	dec, _ := gcra_eval(lim.rate, tat, 1, now_ns)
	return dec
}

// atomic_gcra_allow_n lock-free admits up to n cells using a CAS loop on tat_ns.
atomic_gcra_allow_n :: proc(lim: ^Atomic_Gcra, n: u64, now_ns: i64) -> Decision {
	if lim == nil {
		return Decision{}
	}
	// Ordering: Relaxed is correct because tat_ns is the only shared word;
	// the CAS serialises all writers on that scalar and no other memory is
	// published or consumed through it. A losing CAS retries from the value
	// observed, so every admitted cell advances the same monotonic schedule.
	old := sync.atomic_load_explicit(&lim.tat_ns, .Relaxed)
	for {
		dec, new_tat := gcra_eval(lim.rate, old, n, now_ns)
		if !dec.allowed {
			return dec
		}
		// Ordering: Relaxed success/failure as argued above: single scalar
		// CAS, monotonic tat_ns, no dependent shared memory to acquire/release.
		prev, ok := sync.atomic_compare_exchange_weak_explicit(&lim.tat_ns, old, new_tat, .Relaxed, .Relaxed)
		if ok {
			return dec
		}
		old = prev
	}
}

// atomic_gcra_allow lock-free admits a single cell at now_ns.
atomic_gcra_allow :: proc(lim: ^Atomic_Gcra, now_ns: i64) -> Decision {
	return atomic_gcra_allow_n(lim, 1, now_ns)
}
