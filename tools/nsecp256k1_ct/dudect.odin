package main

import "core:fmt"
import "core:math"
import "core:slice"

Rng :: struct {
	state: u64,
}

rng_make :: proc(seed: u64) -> Rng {
	state := seed
	if state == 0 {
		state = 0x9E3779B97F4A7C15
	}
	return Rng{state = state}
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.state = x
	return x * 0x2545F4914F6CDD1D
}

fill_random_bytes :: proc(r: ^Rng, buf: []u8) {
	offset := 0
	for offset < len(buf) {
		value := rng_next(r)
		j := 0
		for j < 8 && offset + j < len(buf) {
			buf[offset + j] = u8(value >> uint(j * 8))
			j += 1
		}
		offset += 8
	}
}

Bench_Stats :: struct {
	t:     f64,
	n0:    int,
	n1:    int,
	kept:  int,
	total: int,
	mean0: f64,
	mean1: f64,
}

compute_stats :: proc(times: []u64, classes: []u8) -> Bench_Stats {
	total := len(times)
	stats := Bench_Stats{total = total}
	if total == 0 {
		return stats
	}
	sorted := make([]u64, total, context.allocator)
	defer delete(sorted)
	copy(sorted, times)
	slice.sort(sorted)
	lo := sorted[(total * 5) / 100]
	hi := sorted[(total * 95) / 100]
	n0 := 0
	n1 := 0
	sum0 := 0.0
	sum1 := 0.0
	for i in 0 ..< total {
		value := times[i]
		if value < lo || value > hi {
			continue
		}
		if classes[i] == 0 {
			n0 += 1
			sum0 += f64(value)
		} else {
			n1 += 1
			sum1 += f64(value)
		}
	}
	stats.n0 = n0
	stats.n1 = n1
	stats.kept = n0 + n1
	if n0 == 0 || n1 == 0 {
		return stats
	}
	mean0 := sum0 / f64(n0)
	mean1 := sum1 / f64(n1)
	stats.mean0 = mean0
	stats.mean1 = mean1
	ss0 := 0.0
	ss1 := 0.0
	for i in 0 ..< total {
		value := times[i]
		if value < lo || value > hi {
			continue
		}
		if classes[i] == 0 {
			diff0 := f64(value) - mean0
			ss0 += diff0 * diff0
		} else {
			diff1 := f64(value) - mean1
			ss1 += diff1 * diff1
		}
	}
	var0 := 0.0
	var1 := 0.0
	if n0 > 1 {
		var0 = ss0 / f64(n0 - 1)
	}
	if n1 > 1 {
		var1 = ss1 / f64(n1 - 1)
	}
	mean_diff := mean0 - mean1
	denom := math.sqrt(var0 / f64(n0) + var1 / f64(n1))
	if denom > 0 {
		stats.t = mean_diff / denom
	} else if mean_diff != 0 {
		if mean_diff > 0 {
			stats.t = 1_000_000_000
		} else {
			stats.t = -1_000_000_000
		}
	}
	return stats
}

print_bench_values :: proc(stats: Bench_Stats) {
	fmt.printfln(
		"%.9f %d %d %d %d %.6f %.6f",
		stats.t,
		stats.n0,
		stats.n1,
		stats.kept,
		stats.total,
		stats.mean0,
		stats.mean1,
	)
}
