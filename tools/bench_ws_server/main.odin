#+build linux
package main

// Benchmarks for onaz:net/ws/server on Linux loopback. The load generator uses raw sockets
// on the main thread, and the server runs on its own thread, so the server CPU time is
// measured alone. Each line is one case; CASES lists them.
//
// Run all:  odin run tools/bench_ws_server -collection:onaz=lib -o:speed -lto:thin -min-link-libs
// Run one:  <program> echo:125:64:text (a fifth part sets the connections, 16 if absent) | deflate:125:shared | pub:1000:125 | mem:plain:rss
// A "peak:" prefix also prints the largest heap the server had, without the load generator.
// A "pace:4000:" prefix holds an echo case at 4000 messages a second, so that two builds
// are compared under the same load.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"

ECHO_CONNS :: 16
MEM_CONNS :: 10000
WARMUP_MS :: 300
MEASURE_MS :: 1500

CASES := []string{
	"echo:16:1:text", "echo:16:64:text", "echo:125:1:text", "echo:125:64:text",
	"echo:1024:1:text", "echo:1024:64:text", "echo:65536:1:text", "echo:65536:64:text",
	"echo:16:64:binary", "echo:1024:64:binary", "echo:65536:64:binary",
	"echo:1024:64:utf8", "echo:65536:64:utf8", "echo:125:64:text:1", "echo:1024:64:text:1",
	"deflate:125:dedicated", "deflate:125:shared", "deflate:65536:dedicated", "deflate:65536:shared",
	"pub:1000:125", "pub:10000:125",
	"mem:plain:rss", "mem:used:rss", "mem:sub:rss", "mem:sub_used:rss",
	"mem:deflate:rss", "mem:deflate_used:rss", "mem:deflate_shared_used:rss",
	"mem:plain:heap", "mem:used:heap", "mem:sub:heap", "mem:sub_used:heap",
	"mem:deflate:heap", "mem:deflate_used:heap", "mem:deflate_shared_used:heap",
}

@(require_results)
raise_limit :: proc(want: uint) -> bool {
	lim: linux.RLimit
	if linux.getrlimit(.NOFILE, &lim) != .NONE || lim.max < want {
		return false
	}
	if lim.cur < want {
		lim.cur = want
		return linux.setrlimit(.NOFILE, &lim) == .NONE
	}
	return true
}

// pin keeps the calling thread on one CPU so that runs are comparable.
pin :: proc(cpu: int) {
	set: linux.Cpu_Set
	set += {cpu}
	_, _ = linux.sched_setaffinity(0, size_of(set), &set)
}

run_case :: proc(name: string) -> bool {
	spec := name
	pace_rate = 0
	if strings.has_prefix(spec, "pace:") {
		rest := spec[len("pace:"):]
		colon := strings.index_byte(rest, ':')
		if colon < 0 {
			return false
		}
		rate, rok := strconv.parse_int(rest[:colon])
		if !rok || rate < 1 {
			return false
		}
		pace_rate = rate
		spec = rest[colon + 1:]
	}
	peak_heap = strings.has_prefix(spec, "peak:")
	if peak_heap {
		spec = spec[len("peak:"):]
	}
	parts, err := strings.split(spec, ":")
	if err != nil {
		return false
	}
	defer delete(parts)
	switch parts[0] {
	case "echo":
		if len(parts) != 4 && len(parts) != 5 {
			return false
		}
		size, sok := strconv.parse_int(parts[1])
		depth, dok := strconv.parse_int(parts[2])
		if !sok || !dok || size < 1 || depth < 1 {
			return false
		}
		conns := ECHO_CONNS
		if len(parts) == 5 {
			value, cok := strconv.parse_int(parts[4])
			if !cok || value < 1 || value > ECHO_CONNS {
				return false
			}
			conns = value
		}
		return run_echo(name, size, depth, parts[3], conns)
	case "deflate":
		if len(parts) != 3 {
			return false
		}
		size, sok := strconv.parse_int(parts[1])
		if !sok || size < 1 {
			return false
		}
		return run_deflate(name, size, parts[2] == "shared")
	case "pub":
		if len(parts) != 3 {
			return false
		}
		receivers, rok := strconv.parse_int(parts[1])
		size, sok := strconv.parse_int(parts[2])
		if !rok || !sok || receivers < 1 || size < 1 {
			return false
		}
		return run_publish(name, receivers, size)
	case "mem":
		if len(parts) != 3 {
			return false
		}
		return run_memory(name, parts[1], parts[2] == "heap")
	}
	return false
}

main :: proc() {
	if !raise_limit(2 * MEM_CONNS + 200) {
		fmt.println("warning: could not raise the NOFILE limit")
	}
	cases := CASES
	if len(os.args) > 1 {
		cases = os.args[1:]
	}
	failed := false
	for name in cases {
		if !run_case(name) {
			fmt.printfln("case=%s FAILED", name)
			failed = true
		}
	}
	if failed {
		os.exit(1)
	}
}
