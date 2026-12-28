// Stuck case: spinning tasks must not stop the others from finishing before the exit.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sync "core:sync"
import "core:time"
import task "onaz:task/async"

FULL_TASKS :: 1_000
QUICK_TASKS :: 100
FULL_TIMEOUT_MS :: 5_000
QUICK_TIMEOUT_MS :: 200
STUCK_TASKS :: 4

// Config holds the parsed command line.
Config :: struct {
	threads:    int,
	quick:      bool,
	tasks:      int,
	timeout_ms: int,
}

// Shared_Counters is shared by all tasks here; finished moves only by atomic procs with default ordering.
Shared_Counters :: struct {
	finished:   i32,
	tasks:      int,
	timeout_ms: int,
	quick:      bool,
	threads:    int,
}

// spin_forever loops for ever without stopping aside.
@(private)
spin_forever :: proc(shared: ^Shared_Counters) {
	_ = shared
	for {
	}
}

// finish_one counts one finished task.
@(private)
finish_one :: proc(shared: ^Shared_Counters) {
	_ = sync.atomic_add(&shared.finished, 1)
}

// print_result prints the one result line with the finished count read now.
@(private)
print_result :: proc(shared: ^Shared_Counters) -> int {
	finished := int(sync.atomic_load(&shared.finished))
	vmhwm_kib, os_threads := self_status()
	fmt.printfln(
		"result case=stuck checksum=%d threads=%d quick=%d tasks=%d stuck=%d timeout_ms=%d finished=%d vmhwm_kib=%d os_threads=%d",
		finished,
		shared.threads,
		1 if shared.quick else 0,
		shared.tasks,
		STUCK_TASKS,
		shared.timeout_ms,
		finished,
		vmhwm_kib,
		os_threads,
	)
	return finished
}

// watchdog sleeps on a thread task, then prints the count and exits the process.
@(private)
watchdog :: proc(shared: ^Shared_Counters) {
	task.sleep(time.Duration(shared.timeout_ms) * time.Millisecond)
	finished := print_result(shared)
	if finished == shared.tasks {
		os.exit(0)
	} else {
		os.exit(3)
	}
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

// parse_config reads --threads, --quick, --tasks and --timeout-ms; explicit values beat --quick.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{tasks = FULL_TASKS, timeout_ms = FULL_TIMEOUT_MS}
	seen_tasks := false
	seen_timeout := false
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
				fmt.eprintfln("stuck: bad --threads value")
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
				fmt.eprintfln("stuck: bad --tasks value")
				os.exit(2)
			}
			cfg.tasks = v
			seen_tasks = true
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--timeout-ms")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("stuck: bad --timeout-ms value")
				os.exit(2)
			}
			cfg.timeout_ms = v
			seen_timeout = true
			i += used
			continue
		}
		fmt.eprintfln("stuck: unknown argument", arg)
		os.exit(2)
	}
	if cfg.quick {
		if !seen_tasks {
			cfg.tasks = QUICK_TASKS
		}
		if !seen_timeout {
			cfg.timeout_ms = QUICK_TIMEOUT_MS
		}
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	task.start(task.Options {workers = cfg.threads})
	shared := Shared_Counters {
		tasks = cfg.tasks,
		timeout_ms = cfg.timeout_ms,
		quick = cfg.quick,
		threads = cfg.threads,
	}
	for _ in 0 ..< STUCK_TASKS {
		task.detach(task.async(spin_forever, &shared))
	}
	for _ in 0 ..< cfg.tasks {
		task.detach(task.async(finish_one, &shared))
	}
	task.detach(task.thread(watchdog, &shared))
	// Backstop: exits only if the watchdog thread task never runs.
	task.sleep(time.Duration(cfg.timeout_ms + 1_000) * time.Millisecond)
	_ = print_result(&shared)
	os.exit(3)
}
