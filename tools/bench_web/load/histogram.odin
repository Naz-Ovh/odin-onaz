package main

import "base:intrinsics"

// Latencies go into a fixed log-linear histogram: 64 buckets per power of two,
// so a reported percentile is within 0.8% of the recorded value.
HIST_SUB_BITS :: 6
HIST_SUB :: 1 << HIST_SUB_BITS
HIST_MAX_EXP :: 40
HIST_BUCKETS :: (HIST_MAX_EXP - HIST_SUB_BITS + 2) * HIST_SUB

Histogram :: struct {
	counts: [HIST_BUCKETS]u64,
	total:  u64,
	max_ns: u64,
}

// hist_index maps a duration in nanoseconds to its bucket.
@(private)
hist_index :: #force_inline proc(ns: u64) -> int {
	if ns < HIST_SUB {
		return int(ns)
	}
	exp := 63 - int(intrinsics.count_leading_zeros(ns))
	if exp > HIST_MAX_EXP {
		return HIST_BUCKETS - 1
	}
	shift := uint(exp - HIST_SUB_BITS)
	return (exp - HIST_SUB_BITS + 1) * HIST_SUB + int((ns >> shift) & (HIST_SUB - 1))
}

// hist_record adds one duration in nanoseconds.
hist_record :: #force_inline proc(h: ^Histogram, ns: u64) {
	h.counts[hist_index(ns)] += 1
	h.total += 1
	h.max_ns = max(h.max_ns, ns)
}

// hist_merge adds the samples of src into dst.
hist_merge :: proc(dst, src: ^Histogram) {
	for n, i in src.counts {
		dst.counts[i] += n
	}
	dst.total += src.total
	dst.max_ns = max(dst.max_ns, src.max_ns)
}

// hist_percentile returns the middle of the bucket that holds the given percentile.
hist_percentile :: proc(h: ^Histogram, percent: int) -> f64 {
	if h.total == 0 {
		return 0
	}
	rank := (h.total * u64(percent) + 99) / 100
	seen: u64
	for n, i in h.counts {
		seen += n
		if seen >= rank {
			if i < HIST_SUB {
				return f64(i)
			}
			shift := uint(i / HIST_SUB - 1)
			low := u64(HIST_SUB + i % HIST_SUB) << shift
			return f64(low) + f64(u64(1) << shift) / 2
		}
	}
	return f64(h.max_ns)
}
