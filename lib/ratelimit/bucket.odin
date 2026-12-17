// Integer-nanosecond lazy-refill token bucket with zero allocations.
package ratelimit

// Token_Bucket stores balance in token-nanoseconds: one token is
// emission_interval_ns units, and one elapsed nanosecond refills one unit.
Token_Bucket :: struct {
	rate:      Rate,
	tokens_ns: i64,
	last_ns:   i64,
}

// bucket_capacity_ns is the full-bucket balance in token-nanoseconds.
@(private = "package")
bucket_capacity_ns :: proc(rate: Rate) -> i64 {
	if !rate_valid(rate) {
		return 0
	}
	if rate.burst_offset_ns > max(i64) - rate.emission_interval_ns {
		return max(i64)
	}
	return rate.emission_interval_ns + rate.burst_offset_ns
}

// bucket_refill lazily credits elapsed time, clamping to capacity and ignoring
// backwards clock jumps so the high-water mark never rewinds.
@(private)
bucket_refill :: proc(b: ^Token_Bucket, now_ns: i64) {
	capacity := bucket_capacity_ns(b.rate)
	if b.tokens_ns > capacity {
		b.tokens_ns = capacity
	}
	if now_ns <= b.last_ns {
		return
	}
	elapsed := i128(now_ns) - i128(b.last_ns)
	room := i128(capacity) - i128(b.tokens_ns)
	if elapsed >= room {
		b.tokens_ns = capacity
	} else if elapsed > 0 {
		b.tokens_ns += i64(elapsed)
	}
	b.last_ns = now_ns
}

// bucket_init creates a full token bucket; the zero bucket denies all requests.
bucket_init :: proc(rate: Rate) -> Token_Bucket {
	capacity := bucket_capacity_ns(rate)
	return Token_Bucket{rate = rate, tokens_ns = capacity, last_ns = 0}
}

// bucket_reset refills the bucket to capacity.
bucket_reset :: proc(b: ^Token_Bucket) {
	if b == nil {
		return
	}
	b.tokens_ns = bucket_capacity_ns(b.rate)
	b.last_ns = 0
}

// bucket_available returns the whole tokens currently available at now_ns.
bucket_available :: proc(b: ^Token_Bucket, now_ns: i64) -> u64 {
	if b == nil || !rate_valid(b.rate) {
		return 0
	}
	bucket_refill(b, now_ns)
	interval := b.rate.emission_interval_ns
	whole := u64(b.tokens_ns / interval)
	capacity := rate_capacity(b.rate)
	if whole > capacity {
		return capacity
	}
	return whole
}

// bucket_allow_n admits n tokens at now_ns when the bucket balance suffices.
bucket_allow_n :: proc(b: ^Token_Bucket, n: u64, now_ns: i64) -> Decision {
	if b == nil || !rate_valid(b.rate) {
		return Decision{}
	}
	bucket_refill(b, now_ns)
	interval := i128(b.rate.emission_interval_ns)
	capacity_ns := i128(bucket_capacity_ns(b.rate))
	capacity := rate_capacity(b.rate)
	whole := u64(b.tokens_ns / b.rate.emission_interval_ns)
	if whole > capacity {
		whole = capacity
	}
	if n == 0 {
		reset := capacity_ns - i128(b.tokens_ns)
		if reset < 0 {
			reset = 0
		}
		return Decision{
			allowed        = true,
			remaining      = whole,
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}
	}
	cost := i128(n) * interval
	if cost > capacity_ns {
		reset := capacity_ns - i128(b.tokens_ns)
		if reset < 0 {
			reset = 0
		}
		return Decision{
			allowed        = false,
			remaining      = whole,
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}
	}
	reset := capacity_ns - i128(b.tokens_ns)
	if reset < 0 {
		reset = 0
	}
	if i128(b.tokens_ns) >= cost {
		b.tokens_ns -= i64(cost)
		remaining := u64(b.tokens_ns / b.rate.emission_interval_ns)
		if remaining > capacity {
			remaining = capacity
		}
		reset = capacity_ns - i128(b.tokens_ns)
		return Decision{
			allowed        = true,
			remaining      = remaining,
			retry_after_ns = 0,
			reset_after_ns = clamp_i64(reset),
		}
	}
	deficit := cost - i128(b.tokens_ns)
	return Decision{
		allowed        = false,
		remaining      = whole,
		retry_after_ns = clamp_i64(deficit),
		reset_after_ns = clamp_i64(reset),
	}
}

// bucket_allow admits a single token at now_ns.
bucket_allow :: proc(b: ^Token_Bucket, now_ns: i64) -> Decision {
	return bucket_allow_n(b, 1, now_ns)
}
