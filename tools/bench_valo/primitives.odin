// Layer 0 primitive throughput rows.
package main

import "core:fmt"
import "core:time"
import v "onaz:valo"

@(private)
mk_samples :: proc(a, b, c, d: string) -> []string {
	out := make([]string, 4)
	out[0] = fmt.aprintf("%s", a)
	out[1] = fmt.aprintf("%s", b)
	out[2] = fmt.aprintf("%s", c)
	out[3] = fmt.aprintf("%s", d)
	return out
}

@(private)
avg_len :: proc(samples: []string) -> int {
	total := 0
	for s in samples {
		total += len(s)
	}
	return total / len(samples) if len(samples) > 0 else 0
}

@(private)
bench_is_email :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_email(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_email", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_uuid :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_uuid(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_uuid", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_url :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_url(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_url", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_ipv4 :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_ipv4(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_ipv4", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_date_iso :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_date_iso(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_date_iso", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_rfc3339 :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_rfc3339(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_rfc3339", iters, avg_len(samples), elapsed)
}

@(private)
bench_is_semver :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		if v.is_semver(samples[i & 3]) {
			acc += 1
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("is_semver", iters, avg_len(samples), elapsed)
}

@(private)
bench_trim :: proc(samples: []string, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		out := v.trim(samples[i & 3])
		acc += u64(len(out))
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("trim", iters, avg_len(samples), elapsed)
}

@(private)
bench_to_lower_into :: proc(samples: []string, iters: int) {
	acc: u64
	buf: [64]u8
	t0 := time.tick_now()
	for i in 0 ..< iters {
		out, ok := v.to_lower_into(samples[i & 3], buf[:])
		if ok {
			acc += u64(len(out))
		}
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("to_lower_into", iters, avg_len(samples), elapsed)
}

run_primitive_bench :: proc(iters: int) {
	fmt.printfln("=== Layer 0 primitives (%d iters) ===", iters)
	bench_is_email(mk_samples(
		"ada@example.com",
		"grace.hopper@navy.mil",
		"a.b+c@sub.example.org",
		"x@y.io",
	), iters)
	bench_is_uuid(mk_samples(
		"550e8400-e29b-41d4-a716-446655440000",
		"00000000-0000-0000-0000-000000000000",
		"deadBEEF-dead-BEEF-dead-BEEFdeadBEEF",
		"123e4567-e89b-12d3-a456-426614174000",
	), iters)
	bench_is_url(mk_samples(
		"https://example.com/path?x=1#frag",
		"http://localhost:8080/",
		"https://cdn.example.org/a/b/c",
		"https://[::1]:443/health",
	), iters)
	bench_is_ipv4(mk_samples("192.168.1.1", "127.0.0.1", "10.0.0.255", "255.255.255.255"), iters)
	bench_is_date_iso(mk_samples("2024-02-29", "1970-01-01", "2023-12-31", "9999-12-31"), iters)
	bench_is_rfc3339(mk_samples(
		"2024-02-29T12:34:56Z",
		"2024-02-29T23:59:59.123+02:00",
		"1970-01-01T00:00:00-05:00",
		"2023-12-31T08:15:00Z",
	), iters)
	bench_is_semver(mk_samples("1.2.3", "1.0.0-alpha.1+build.5", "2.3.4-rc.1", "10.20.30"), iters)
	bench_trim(mk_samples("  hello  ", "\t padded text \n", " clean ", "  a  "), iters)
	bench_to_lower_into(mk_samples("HELLO WORLD", "MixedCase", "ABCDEF", "ODIN-LANG"), iters)
}
