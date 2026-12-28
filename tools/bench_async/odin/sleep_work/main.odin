// Sleep-work case: format a text on the stack, then sleep.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import task "onaz:task/async"

FULL_TASKS :: 100_000
QUICK_TASKS :: 2_000
FULL_SLEEP_MS :: 1_000
QUICK_SLEEP_MS :: 10

// Config holds the parsed command line.
Config :: struct {
	threads:  int,
	quick:    bool,
	tasks:    int,
	sleep_ms: int,
}

// format_sum formats one text in a stack buffer and sums its bytes.
@(private)
format_sum :: proc(id: int) -> u64 {
	buf: [64]u8
	text := fmt.bprintf(buf[:], "user-%d score=%.3f", id, f64(id) * 0.5 + 0.25)
	sum: u64 = 0
	for i in 0 ..< len(text) {
		sum += u64(text[i])
	}
	return sum
}

// sleeping_work formats before it sleeps, then returns the byte sum.
@(private)
sleeping_work :: proc(id: int, sleep_ms: int) -> u64 {
	sum := format_sum(id)
	task.sleep(time.Duration(sleep_ms) * time.Millisecond)
	return sum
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

// parse_config reads --threads, --quick, --tasks and --sleep-ms; explicit values beat --quick.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{tasks = FULL_TASKS, sleep_ms = FULL_SLEEP_MS}
	seen_tasks := false
	seen_sleep := false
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
				fmt.eprintfln("sleep_work: bad --threads value")
				os.exit(2)
			}
			cfg.threads = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--tasks")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("sleep_work: bad --tasks value")
				os.exit(2)
			}
			cfg.tasks = v
			seen_tasks = true
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--sleep-ms")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("sleep_work: bad --sleep-ms value")
				os.exit(2)
			}
			cfg.sleep_ms = v
			seen_sleep = true
			i += used
			continue
		}
		fmt.eprintfln("sleep_work: unknown argument", arg)
		os.exit(2)
	}
	if cfg.quick {
		if !seen_tasks {
			cfg.tasks = QUICK_TASKS
		}
		if !seen_sleep {
			cfg.sleep_ms = QUICK_SLEEP_MS
		}
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	task.start(task.Options {workers = cfg.threads})
	handles := make([]task.Task(u64), cfg.tasks)
	defer delete(handles)
	for i in 0 ..< cfg.tasks {
		handles[i] = task.async(sleeping_work, i, cfg.sleep_ms)
	}
	checksum: u64 = 0
	for h in handles {
		checksum += task.await(h)
	}
	vmhwm_kib, os_threads := self_status()
	fmt.printfln(
		"result case=sleep_work checksum=%d threads=%d quick=%d tasks=%d sleep_ms=%d vmhwm_kib=%d os_threads=%d",
		checksum,
		cfg.threads,
		1 if cfg.quick else 0,
		cfg.tasks,
		cfg.sleep_ms,
		vmhwm_kib,
		os_threads,
	)
	task.stop()
}
