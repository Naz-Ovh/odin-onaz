package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

SERVER_REPLY_TIMEOUT :: 5 * time.Second

// Server_Process is the parent's handle on one `--serve` child.
Server_Process :: struct {
	process: os.Process,
	input:   ^os.File,
	output:  ^os.File,
	port:    int,
}

// read_line reads one reply line from the child, giving up after SERVER_REPLY_TIMEOUT.
@(private, require_results)
read_line :: proc(f: ^os.File, buf: []u8) -> (string, bool) {
	used := 0
	start := time.tick_now()
	for used < len(buf) {
		has, err := os.pipe_has_data(f)
		if err != nil {
			return "", false
		}
		if !has {
			if time.tick_since(start) > SERVER_REPLY_TIMEOUT {
				return "", false
			}
			time.sleep(200 * time.Microsecond)
			continue
		}
		n, rerr := os.read(f, buf[used:])
		if n <= 0 || rerr != nil {
			return "", false
		}
		used += n
		if buf[used - 1] == '\n' {
			return string(buf[:used - 1]), true
		}
	}
	return "", false
}

// server_start launches `exe --serve name` and waits for its port.
@(require_results)
server_start :: proc(sp: ^Server_Process, exe, name: string) -> bool {
	sp^ = {}
	child_in, input, in_err := os.pipe()
	if in_err != nil {
		fmt.eprintln("pipe failed:", os.error_string(in_err))
		return false
	}
	output, child_out, out_err := os.pipe()
	if out_err != nil {
		fmt.eprintln("pipe failed:", os.error_string(out_err))
		close_file(child_in)
		close_file(input)
		return false
	}
	command := [?]string{exe, "--serve", name}
	process, err := os.process_start({command = command[:], stdin = child_in, stdout = child_out, stderr = os.stderr})
	close_file(child_in)
	close_file(child_out)
	if err != nil {
		fmt.eprintln("cannot start server", exe, os.error_string(err))
		close_file(input)
		close_file(output)
		return false
	}
	sp.process = process
	sp.input = input
	sp.output = output
	buf: [64]u8
	line, ok := read_line(output, buf[:])
	if ok && strings.has_prefix(line, "ready ") {
		sp.port, ok = strconv.parse_int(line[len("ready "):], 10)
	} else {
		ok = false
	}
	if !ok {
		fmt.eprintln("server did not report a port:", exe, name)
		_ = server_stop(sp)
	}
	return ok
}

// server_stats asks the child for its CPU time in ns and peak memory in KiB; -1 means unavailable.
@(require_results)
server_stats :: proc(sp: ^Server_Process) -> (cpu_ns: i64, peak_kib: int, ok: bool) {
	request := [1]u8{'s'}
	if _, err := os.write(sp.input, request[:]); err != nil {
		return -1, -1, false
	}
	buf: [64]u8
	line := read_line(sp.output, buf[:]) or_return
	space := strings.index_byte(line, ' ')
	if space < 0 {
		return -1, -1, false
	}
	cpu_ns = strconv.parse_i64(line[:space], 10) or_return
	peak_kib = strconv.parse_int(line[space + 1:], 10) or_return
	return cpu_ns, peak_kib, true
}

@(private)
close_file :: proc(f: ^os.File) {
	if err := os.close(f); err != nil {
		fmt.eprintln("close failed:", os.error_string(err))
	}
}

// server_stop closes stdin, waits for the child and kills it if it does not exit.
@(require_results)
server_stop :: proc(sp: ^Server_Process) -> bool {
	if sp.input == nil {
		return true
	}
	close_file(sp.input)
	sp.input = nil
	state, err := os.process_wait(sp.process, 3 * time.Second)
	clean := err == nil && state.exited && state.exit_code == 0
	if err != nil {
		if kill_err := os.process_kill(sp.process); kill_err != nil {
			fmt.eprintln("cannot kill server:", os.error_string(kill_err))
		}
		if _, wait_err := os.process_wait(sp.process); wait_err != nil {
			fmt.eprintln("cannot reap server:", os.error_string(wait_err))
		}
	}
	close_file(sp.output)
	if !clean {
		fmt.eprintln("server process did not exit cleanly")
	}
	return clean
}
