// Compute case: heavy thread parts run while a light task records its sleep lateness.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import sync "core:sync"
import "core:time"
import task "onaz:task/async"

FULL_PARTS :: 64
QUICK_PARTS :: 8
FULL_ITERS :: 20_000_000
QUICK_ITERS :: 200_000
MAX_SAMPLES :: 100_000

// Config holds the parsed command line.
Config :: struct {
	threads: int,
	quick:   bool,
	parts:   int,
	iters:   int,
}

// Sleeper_Probe is shared by main and the sleeper task; done moves only by atomic procs with default ordering.
Sleeper_Probe :: struct {
	done:    i32,
	samples: []i64,
	count:   int,
}

// heavy_part runs one dependent xorshift chain and returns its end value. No compiler turns it into a formula.
@(private)
heavy_part :: proc(seed: u64, iters: int) -> u64 {
	x := seed
	for _ in 0 ..< iters {
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
	}
	return x
}

// sleeper_value sleeps 1 ms at a time until done is set and records each lateness in ns.
@(private)
sleeper_value :: proc(probe: ^Sleeper_Probe) -> int {
	for sync.atomic_load(&probe.done) == 0 && probe.count < len(probe.samples) {
		started := time.tick_now()
		task.sleep(time.Millisecond)
		late_ns := time.duration_nanoseconds(time.tick_since(started) - time.Millisecond)
		if late_ns < 0 {
			late_ns = 0
		}
		probe.samples[probe.count] = late_ns
		probe.count += 1
	}
	return probe.count
}

// percentile returns one percentile of sorted samples; 0 samples give 0.
@(private)
percentile :: proc(sorted: []i64, pct: int) -> i64 {
	if len(sorted) == 0 {
		return 0
	}
	return sorted[(pct * (len(sorted) - 1)) / 100]
}

// status_int reads one integer field from /proc/self/status text, or -1.
@(private)
status_int :: proc(text: string, prefix: string) -> int {
	at := strings.index(text, prefix)
	if at < 0 {
		return -1
	}
	rest := text[at + len(prefix):]
	j := 0
	for j < len(rest) && (rest[j] == ' ' || rest[j] == '\t') {
		j += 1
	}
	value := 0
	digits := 0
	for j < len(rest) && rest[j] >= '0' && rest[j] <= '9' {
		value = value * 10 + int(rest[j] - '0')
		j += 1
		digits += 1
	}
	if digits == 0 {
		return -1
	}
	return value
}

// self_status returns this process peak RSS and live thread count, or -1 values.
@(private)
self_status :: proc() -> (vmhwm_kib: int, os_threads: int) {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file_from_path("/proc/self/status", context.allocator)
		if err != nil {
			return -1, -1
		}
		defer delete(data, context.allocator)
		text := string(data)
		return status_int(text, "VmHWM:"), status_int(text, "Threads:")
	} else {
		return -1, -1
	}
}

// flag_value returns the value after a --name=value or --name value argument.
@(private)
flag_value :: proc(args: []string, i: int, name: string) -> (value: string, used: int, ok: bool) {
	arg := args[i]
	if strings.has_prefix(arg, name) && len(arg) > len(name) && arg[len(name)] == '=' {
		return arg[len(name) + 1:], 1, true
	}
	if arg == name && i + 1 < len(args) {
		return args[i + 1], 2, true
	}
	return "", 0, false
}

// parse_config reads --threads, --quick, --parts and --iters; explicit values beat --quick.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{parts = FULL_PARTS, iters = FULL_ITERS}
	seen_parts := false
	seen_iters := false
	i := 1
	for i < len(os.args) {
		arg := os.args[i]
		if arg == "--quick" {
			cfg.quick = true
			i += 1
			continue
		}
		value, used, is_flag := flag_value(os.args, i, "--threads")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok {
				fmt.eprintfln("compute: bad --threads value")
				os.exit(2)
			}
			cfg.threads = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--parts")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("compute: bad --parts value")
				os.exit(2)
			}
			cfg.parts = v
			seen_parts = true
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--iters")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("compute: bad --iters value")
				os.exit(2)
			}
			cfg.iters = v
			seen_iters = true
			i += used
			continue
		}
		fmt.eprintfln("compute: unknown argument", arg)
		os.exit(2)
	}
	if cfg.quick {
		if !seen_parts {
			cfg.parts = QUICK_PARTS
		}
		if !seen_iters {
			cfg.iters = QUICK_ITERS
		}
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	task.start(task.Options {workers = cfg.threads})
	probe := Sleeper_Probe{samples = make([]i64, MAX_SAMPLES)}
	defer delete(probe.samples)
	sleeper := task.async(sleeper_value, &probe)
	handles := make([]task.Task(u64), cfg.parts)
	defer delete(handles)
	for i in 0 ..< cfg.parts {
		seed := (u64(i + 1) * u64(0x9E3779B97F4A7C15)) ~ u64(0xA0761D6478BD642F)
		handles[i] = task.thread(heavy_part, seed, cfg.iters)
	}
	checksum: u64 = 0
	for h in handles {
		checksum += task.await(h)
	}
	sync.atomic_store(&probe.done, 1)
	samples_count := task.await(sleeper)
	samples := probe.samples[:samples_count]
	slice.sort(samples)
	p50_ns := percentile(samples, 50)
	p99_ns := percentile(samples, 99)
	max_ns := samples[len(samples) - 1] if len(samples) > 0 else i64(0)
	vmhwm_kib, os_threads := self_status()
	fmt.printfln(
		"result case=compute checksum=%d threads=%d quick=%d parts=%d iters=%d samples=%d p50_ns=%d p99_ns=%d max_ns=%d vmhwm_kib=%d os_threads=%d",
		checksum,
		cfg.threads,
		1 if cfg.quick else 0,
		cfg.parts,
		cfg.iters,
		samples_count,
		p50_ns,
		p99_ns,
		max_ns,
		vmhwm_kib,
		os_threads,
	)
	task.stop()
}
