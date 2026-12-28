// Spawn case: start empty tasks one after another, then in groups, and sum the results.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import task "onaz:task/async"

FULL_N :: 1_000_000
QUICK_N :: 2_000
FULL_GROUP :: 1_000
QUICK_GROUP :: 100

// Config holds the parsed command line.
Config :: struct {
	threads: int,
	quick:   bool,
	n:       int,
	group:   int,
}

// value_at returns the one result of a spawned task.
@(private)
value_at :: proc(i: u64) -> u64 {
	return i + 1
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

// parse_config reads --threads, --quick, --n and --group; explicit values beat --quick.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{n = FULL_N, group = FULL_GROUP}
	seen_n := false
	seen_group := false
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
				fmt.eprintfln("spawn: bad --threads value")
				os.exit(2)
			}
			cfg.threads = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--n")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("spawn: bad --n value")
				os.exit(2)
			}
			cfg.n = v
			seen_n = true
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--group")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 1 {
				fmt.eprintfln("spawn: bad --group value")
				os.exit(2)
			}
			cfg.group = v
			seen_group = true
			i += used
			continue
		}
		fmt.eprintfln("spawn: unknown argument", arg)
		os.exit(2)
	}
	if cfg.quick {
		if !seen_n {
			cfg.n = QUICK_N
		}
		if !seen_group {
			cfg.group = QUICK_GROUP
		}
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	task.start(task.Options {workers = cfg.threads})
	checksum: u64 = 0
	for i in 0 ..< cfg.n {
		checksum += task.await(task.async(value_at, u64(i)))
	}
	handles := make([]task.Task(u64), cfg.group)
	defer delete(handles)
	done := 0
	for done < cfg.n {
		count := min(cfg.group, cfg.n - done)
		for j in 0 ..< count {
			handles[j] = task.async(value_at, u64(done + j))
		}
		for j in 0 ..< count {
			checksum += task.await(handles[j])
		}
		done += count
	}
	vmhwm_kib, os_threads := self_status()
	fmt.printfln(
		"result case=spawn checksum=%d threads=%d quick=%d n=%d group=%d vmhwm_kib=%d os_threads=%d",
		checksum,
		cfg.threads,
		1 if cfg.quick else 0,
		cfg.n,
		cfg.group,
		vmhwm_kib,
		os_threads,
	)
	task.stop()
}
