package main

import "core:fmt"
import "core:slice"

// Spread is the median and range of the repeated values of one metric.
Spread :: struct {
	median: f64,
	low:    f64,
	high:   f64,
}

// spread_of sorts values in place.
spread_of :: proc(values: []f64) -> Spread {
	if len(values) == 0 {
		return {}
	}
	slice.sort(values)
	mid := len(values) / 2
	median := values[mid]
	if len(values) % 2 == 0 {
		median = (values[mid - 1] + values[mid]) / 2
	}
	return {median, values[0], values[len(values) - 1]}
}

// Metric is one value that run and compare report.
Metric :: enum {
	Req_S,
	P50,
	P95,
	P99,
	Cpu,
}

metric_of :: proc(s: Sample, m: Metric) -> f64 {
	switch m {
	case .Req_S:
		return s.req_s
	case .P50:
		return s.p50_us
	case .P95:
		return s.p95_us
	case .P99:
		return s.p99_us
	case .Cpu:
		return s.cpu_us
	}
	return 0
}

samples_spread :: proc(samples: []Sample, m: Metric) -> Spread {
	values := make([]f64, len(samples))
	defer delete(values)
	for s, i in samples {
		values[i] = metric_of(s, m)
	}
	return spread_of(values)
}

print_run_header :: proc() {
	fmt.printfln("%-28s %3s %2s %4s %10s %7s %8s %8s %8s %9s %8s %8s %7s %5s %s",
		"Case", "Dep", "Lp", "Conn", "Req/s", "Range%", "P50 us", "P95 us", "P99 us", "Max us",
		"CPU us", "Peak KiB", "vs raw%", "Cli%", "Flags")
}

// print_run_row prints the medians of the runs; base_req_s is 0 without an equal raw case.
print_run_row :: proc(c: Case, depth: int, samples: []Sample, base_req_s: f64) {
	req := samples_spread(samples, .Req_S)
	cpu := samples_spread(samples, .Cpu)
	range_pct := 0.0
	if req.median > 0 {
		range_pct = (req.high - req.low) / req.median * 100
	}
	max_us := 0.0
	peak := -1
	wrong, missing, timeouts: u64
	busy := 0.0
	bound, saturated, failed := false, false, false
	for s in samples {
		max_us = max(max_us, s.max_us)
		peak = max(peak, s.peak_kib)
		wrong += s.wrong
		missing += s.missing
		timeouts += s.timeouts
		busy = max(busy, s.client_busy)
		bound ||= s.client_bound
		saturated ||= s.saturated
		failed ||= !s.ok
	}
	latency: [4]string
	buffers: [4][24]u8
	latency = {"-", "-", "-", "-"}
	if depth == 1 {
		values := [4]f64{
			samples_spread(samples, .P50).median,
			samples_spread(samples, .P95).median,
			samples_spread(samples, .P99).median,
			max_us,
		}
		for v, i in values {
			latency[i] = fmt.bprintf(buffers[i][:], "%.1f", v)
		}
	}
	cpu_buf, peak_buf, raw_buf: [24]u8
	cpu_text := cpu.median >= 0 ? fmt.bprintf(cpu_buf[:], "%.3f", cpu.median) : "n/a"
	peak_text := peak >= 0 ? fmt.bprintf(peak_buf[:], "%d", peak) : "n/a"
	raw_text := base_req_s > 0 ? fmt.bprintf(raw_buf[:], "%+.1f", (req.median - base_req_s) / base_req_s * 100) : "-"
	fmt.printf("%-28s %3d %2d %4d %10.0f %7.1f %8s %8s %8s %9s %8s %8s %7s %5.0f",
		c.name, depth, c.loops, connections_for(c), req.median, range_pct,
		latency[0], latency[1], latency[2], latency[3], cpu_text, peak_text, raw_text, busy * 100)
	if bound {
		fmt.print(" CLIENT-BOUND")
	}
	if saturated {
		fmt.print(" CPU-SATURATED")
	}
	if failed {
		fmt.printf(" FAILED wrong=%d missing=%d timeouts=%d", wrong, missing, timeouts)
	}
	fmt.println()
}

// print_change prints both medians, the change of the medians and the per-pair range.
print_change :: proc(label: string, this, other: []f64) {
	n := min(len(this), len(other))
	changes := make([]f64, n)
	defer delete(changes)
	count := 0
	for i in 0 ..< n {
		if this[i] >= 0 && other[i] > 0 {
			changes[count] = (this[i] - other[i]) / other[i] * 100
			count += 1
		}
	}
	if count == 0 {
		fmt.printfln("    %-12s n/a", label)
		return
	}
	range := spread_of(changes[:count])
	a := spread_of(this)
	b := spread_of(other)
	change := (a.median - b.median) / b.median * 100
	fmt.printfln("    %-12s this %12.3f  other %12.3f  change %+7.2f%%  range %+7.2f%% .. %+7.2f%%",
		label, a.median, b.median, change, range.low, range.high)
}
