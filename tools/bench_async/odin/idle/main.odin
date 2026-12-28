// Idle case: start the runtime, sleep, then stop it.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import task "onaz:task/async"

FULL_TIMEOUT_MS :: 5_000
QUICK_TIMEOUT_MS :: 200

// Config holds the parsed command line.
Config :: struct {
	threads:    int,
	quick:      bool,
	timeout_ms: int,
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

// parse_config reads --threads, --quick and --timeout-ms; explicit values beat --quick.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{timeout_ms = FULL_TIMEOUT_MS}
	seen := false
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
				fmt.eprintfln("idle: bad --threads value")
				os.exit(2)
			}
			cfg.threads = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--timeout-ms")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("idle: bad --timeout-ms value")
				os.exit(2)
			}
			cfg.timeout_ms = v
			seen = true
			i += used
			continue
		}
		fmt.eprintfln("idle: unknown argument", arg)
		os.exit(2)
	}
	if cfg.quick && !seen {
		cfg.timeout_ms = QUICK_TIMEOUT_MS
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	task.start(task.Options {workers = cfg.threads})
	task.sleep(time.Duration(cfg.timeout_ms) * time.Millisecond)
	vmhwm_kib, os_threads := self_status()
	fmt.printfln(
		"result case=idle checksum=%d threads=%d quick=%d timeout_ms=%d vmhwm_kib=%d os_threads=%d",
		cfg.timeout_ms,
		cfg.threads,
		1 if cfg.quick else 0,
		cfg.timeout_ms,
		vmhwm_kib,
		os_threads,
	)
	task.stop()
}
